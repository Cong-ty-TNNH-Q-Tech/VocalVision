/// Nguồn khung hình: camera trên điện thoại, ảnh phát lại trên máy tính.
///
/// Tách thành interface vì Windows desktop **không** có plugin `camera`: muốn
/// verify end-to-end trên PC (không cần Android SDK) thì pipeline ăn ảnh mẫu,
/// còn khi có điện thoại thì ăn CameraX. Logic phía sau (tensor -> YOLO ->
/// AlertEngine -> TTS) dùng chung một đường, không phân nhánh trong thuật toán.
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'preprocess.dart';

/// Một nguồn khung hình đang chạy.
abstract class FrameSource {
  /// Mô tả ngắn để UI và nhật ký hiển thị.
  String get label;

  /// `true` khi khung hình đến từ thế giới thật (camera).
  ///
  /// Bất biến an toàn: nguồn *diễn* (ảnh mẫu quay vòng) không được phép phát ra
  /// lời cảnh báo vật cản như thật. Người khiếm thị không có cách nào phân biệt
  /// "app đang nhìn đường" với "app đang chiếu lại tấm ảnh chiếc xe buýt từ 15
  /// phút trước", mà tin nhầm là nguy hiểm thì cái giá rất đắt.
  bool get isLive;

  /// Phát khung về `onFrame`; gọi `start` nhiều lần là lỗi dùng.
  Future<void> start(void Function(RawFrame frame) onFrame);

  /// Dừng nhận khung nhưng giữ phiên để có thể `start` lại.
  Future<void> stop();

  Future<void> dispose();
}

/// Giải mã một ảnh (JPEG/PNG) thành `RawFrame` RGBA.
///
/// Chạy trên luồng giao diện vì `dart:ui` không dùng được trong isolate phụ.
/// Chỉ dành cho chế độ phát lại (phát triển/kiểm tra trên PC), không phải
/// đường camera thật.
Future<RawFrame> decodeImageToFrame(Uint8List bytes, {int? tMs}) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final image = frame.image;
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  codec.dispose();
  if (data == null) throw StateError('giải mã ảnh thất bại');
  return RawFrame(
    pixels: data.buffer.asUint8List(),
    width: image.width,
    height: image.height,
    format: FrameFormat.rgba8888,
    tMs: tMs ?? DateTime.now().millisecondsSinceEpoch,
  );
}

/// Phát lại một loạt ảnh, quay vòng. Dùng trên desktop và trong test.
class ReplayFrameSource implements FrameSource {
  ReplayFrameSource(this.assetKeys, {this.interval = const Duration(milliseconds: 400)});

  /// Ảnh đóng gói trong app (khai báo ở pubspec).
  final List<String> assetKeys;
  final Duration interval;

  final List<Uint8List> _blobs = [];
  bool _running = false;
  bool _stopRequested = false;
  int _cursor = 0;
  Timer? _timer;

  @override
  String get label => 'phát lại ${assetKeys.length} ảnh';

  @override
  bool get isLive => false;

  @override
  Future<void> start(void Function(RawFrame frame) onFrame) async {
    if (_running) return;
    _stopRequested = false;
    if (_blobs.isEmpty) {
      for (final key in assetKeys) {
        try {
          final data = await rootBundle.load(key);
          _blobs.add(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
        } catch (e) {
          throw StateError('thiếu ảnh mẫu $key ($e)');
        }
      }
      if (_blobs.isEmpty) throw StateError('danh sách ảnh phát lại rỗng');
    }
    // Đọc asset mất cả giây. Nếu người dùng bấm Dừng trong lúc đó thì lệnh dừng
    // này *chưa có timer để cancel*; tạo timer sau mới kiểm tra thì timer sẽ chạy
    // cô độc mãi mãi trên một object không còn ai tham chiếu.
    if (_stopRequested) {
      _stopRequested = false;
      throw StateError('đã hủy lệnh mở nguồn phát lại');
    }
    _running = true;
    var busy = false;
    _timer = Timer.periodic(interval, (_) async {
      if (!_running || busy) return;
      busy = true;
      try {
        final blob = _blobs[_cursor % _blobs.length];
        _cursor++;
        onFrame(await decodeImageToFrame(blob));
      } catch (e) {
        debugPrint('ReplayFrameSource: $e');
      } finally {
        busy = false;
      }
    });
  }

  @override
  Future<void> stop() async {
    _running = false;
    _stopRequested = true;
    _timer?.cancel();
    _timer = null;
  }

  @override
  Future<void> dispose() => stop();
}

/// Camera sau của điện thoại, lấy luồng YUV420 3 plane chuẩn của CameraX rồi
/// đan thành NV21 theo hướng cầm máy.
///
/// LƯU Ý QUAN TRỌNG: KHÔNG truyền `imageFormatGroup: ImageFormatGroup.nv21` vào
/// `CameraController`! Trong `camera_android_camerax`, khi cấu hình
/// `OUTPUT_IMAGE_FORMAT_NV21`, CameraX trả về một `ImageProxy` chỉ có **1 plane**
/// nhưng plugin vẫn gọi `ImageProxyUtils.planesToNV21(planes)` bên phía Java
/// (hàm này kiểm tra `if (planes.size() < 3) throw IllegalArgumentException`)
/// làm văng app (FATAL EXCEPTION trên main thread) ngay khi vào màn hình canh
/// đường! Để mặc định `ImageFormatGroup.yuv420`, CameraX luôn trả đủ 3 plane
/// Y, U, V an toàn trên mọi máy thật và máy ảo Android, sau đó `nv21Frame`
/// bên dưới đan thành đệm NV21 chuẩn cho bước tiền xử lý YOLO.
class CameraFrameSource implements FrameSource {
  CameraFrameSource({this.preset = ResolutionPreset.medium, this.targetFps = 15});

  final ResolutionPreset preset;
  final int targetFps;

  CameraController? _controller;
  bool _running = false;

  /// Cờ "người dùng đã bấm Dừng trong lúc start() còn đang await".
  ///
  /// Không có nó thì một `stopGuard()` tới đúng lúc `initialize()` còn chờ dialog
  /// xin quyền camera sẽ đóng *một object chưa tồn tại*: `stop()` thấy
  /// `_controller == null` nên return ngay, rồi `start()` tỉnh dậy, gán
  /// `_controller`, mở `startImageStream` trên một nguồn mà controller đã quên ->
  /// camera sáng mãi, nóng máy, tốn pin, và lần mở sau bị CameraX báo "camera in
  /// use". Cửa sổ rủi ro ở đây tính bằng chục giây, không phải milli giây.
  bool _stopRequested = false;

  int _rotation = 0;
  String _label = 'camera';

  @override
  String get label => _label;

  @override
  bool get isLive => true;

  /// Dọn sạch rồi báo "lệnh mở đã bị hủy" nếu người dùng bấm Dừng giữa chừng.
  /// Ném lỗi để `startGuard` đi đúng một đường xử lý thất bại duy nhất.
  Future<void> _abortIfCancelled(CameraController? controller) async {
    if (!_stopRequested) return;
    _stopRequested = false;
    _controller = null;
    _running = false;
    try {
      await controller?.dispose();
    } catch (e) {
      debugPrint('hủy mở camera: $e');
    }
    throw StateError('đã hủy lệnh mở camera (người dùng bấm Dừng)');
  }

  /// Mở camera rồi phát khung. Ném `StateError` có mô tả để UI đọc ra lời,
  /// người dùng không nhìn thấy thông báo on-screen thì phải được nghe.
  ///
  /// Không xin quyền bằng tay: CameraX đã tự làm ngay trong `initialize()`
  /// (`camera_android_camerax`: `CameraPermissionsManager.requestPermissions` ->
  /// `ActivityCompat.requestPermissions`), thiếu quyền thì trả `CameraException`
  /// mã `CameraAccessDenied`. Bỏ hẳn `permission_handler` vì mỗi module native
  /// thêm vào là thêm một kiểu hỏng lúc build APK (bản 14.1.1 không biên dịch
  /// được với Kotlin 2.2), mà app cũng không cần quyền nào khác ngoài CAMERA.
  @override
  Future<void> start(void Function(RawFrame frame) onFrame) async {
    if (_running) return;
    _stopRequested = false;
    final cameras = await availableCameras();
    await _abortIfCancelled(null);
    if (cameras.isEmpty) throw StateError('máy không có camera nào');
    final back = cameras.firstWhere(
      (c) => c.lensDirection == CameraLensDirection.back,
      orElse: () => cameras.first,
    );
    final controller = CameraController(
      back,
      preset,
      enableAudio: false,
      fps: targetFps,
      imageFormatGroup: ImageFormatGroup.yuv420,
    );
    // initialize() là chỗ CameraX hỏi quyền, nên lỗi quyền nổi lên ở đây.
    try {
      await controller.initialize();
    } on CameraException catch (e) {
      await controller.dispose();
      throw StateError(switch (e.code) {
        'CameraAccessDenied' =>
          'chưa được cấp quyền camera - bật quyền Camera cho app trong Cài đặt rồi thử lại',
        'CameraPermissionsRequestOngoing' =>
          'đang có một lần xin quyền chưa xong, chờ chút rồi bấm lại',
        _ => 'mở camera thất bại (${e.code}: ${e.description ?? 'không rõ lý do'})',
      });
    }
    _controller = controller;
    await _abortIfCancelled(controller);
    // App khóa chiều dọc: ảnh phải xoay thêm đúng sensorOrientation để đứng.
    _rotation = ((back.sensorOrientation / 90).round() * 90) % 360;
    _label = 'camera ${back.name} ${controller.value.previewSize ?? ''}'.trim();

    await controller.startImageStream((CameraImage image) {
      if (!_running) return;
      try {
        final frame = nv21Frame(image, rotation: _rotation);
        if (frame != null) onFrame(frame);
      } catch (e) {
        debugPrint('nv21Frame error: $e');
      }
    });
    await _abortIfCancelled(controller);
    _running = true;
  }

  @override
  Future<void> stop() async {
    _running = false;
    _stopRequested = true;
    final controller = _controller;
    if (controller == null) return;
    try {
      await controller.stopImageStream();
    } catch (_) {
      // stream có thể đã đóng trước đó (app bị nền hóa)
    }
  }

  @override
  Future<void> dispose() async {
    await stop();
    _stopRequested = true; // chặn start() mở lại sau khi đã dispose
    final controller = _controller;
    _controller = null;
    await controller?.dispose();
  }
}

/// Đệm NV21 kế tiếp: Y rồi VU xen kẽ. Hai thành phần đầu của một điểm ảnh màu
/// thuộc hai ô chẵn, nên width/height phải chẵn - CameraX luôn trả như vậy.
/// Có kiểm tra biên (`pixelStride` và `rowStride` của YUV_420_888) để không bao
/// giờ ném `RangeError` kể cả khi driver camera cắt bỏ byte padding cuối hàng.
RawFrame? nv21Frame(CameraImage image, {int rotation = 0, int? tMs}) {
  final width = image.width & ~1;
  final height = image.height & ~1;
  if (width <= 0 || height <= 0) return null;
  final yBytes = width * height;
  final cBytes = (width >> 1) * (height >> 1) * 2;
  final out = Uint8List(yBytes + cBytes);
  final planes = image.planes;
  if (planes.isEmpty) return null;

  // thân NV21: một plane duy nhất
  if (planes.length == 1) {
    final src = planes.first.bytes;
    final row = planes.first.bytesPerRow <= 0 ? width : planes.first.bytesPerRow;
    if (row == width && src.length >= out.length) {
      out.setRange(0, out.length, src);
    } else {
      for (var y = 0; y < height; y++) {
        final srcStart = y * row;
        if (srcStart >= src.length) break;
        final copyLen = (srcStart + width <= src.length) ? width : (src.length - srcStart);
        if (copyLen > 0) {
          out.setRange(y * width, y * width + copyLen, src, srcStart);
        }
      }
      final chromaRows = height >> 1;
      final chromaBase = row * height;
      for (var y = 0; y < chromaRows; y++) {
        final srcStart = chromaBase + y * row;
        if (srcStart >= src.length) break;
        final copyLen = (srcStart + width <= src.length) ? width : (src.length - srcStart);
        if (copyLen > 0) {
          final at = yBytes + y * width;
          out.setRange(at, at + copyLen, src, srcStart);
        }
      }
    }
  } else if (planes.length >= 3) {
    // YUV_420_888 ba plane -> đan VU thành NV21 (hỗ trợ cả pixelStride = 1 và 2)
    final y = planes[0], u = planes[1], v = planes[2];
    final yBuf = y.bytes;
    final uBuf = u.bytes;
    final vBuf = v.bytes;
    final rowY = y.bytesPerRow <= 0 ? width : y.bytesPerRow;
    for (var i = 0; i < height; i++) {
      final srcStart = i * rowY;
      if (srcStart >= yBuf.length) break;
      final copyLen = (srcStart + width <= yBuf.length) ? width : (yBuf.length - srcStart);
      if (copyLen > 0) {
        out.setRange(i * width, i * width + copyLen, yBuf, srcStart);
      }
    }
    final halfW = width >> 1;
    final halfH = height >> 1;
    final rowU = u.bytesPerRow <= 0 ? halfW : u.bytesPerRow;
    final rowV = v.bytesPerRow <= 0 ? halfW : v.bytesPerRow;
    final pixU = (u.bytesPerPixel ?? 1) <= 0 ? 1 : (u.bytesPerPixel ?? 1);
    final pixV = (v.bytesPerPixel ?? 1) <= 0 ? 1 : (v.bytesPerPixel ?? 1);
    var at = yBytes;
    for (var i = 0; i < halfH; i++) {
      final baseU = i * rowU;
      final baseV = i * rowV;
      for (var j = 0; j < halfW; j++) {
        final idxV = baseV + j * pixV;
        final idxU = baseU + j * pixU;
        out[at++] = idxV < vBuf.length ? vBuf[idxV] : 128;
        out[at++] = idxU < uBuf.length ? uBuf[idxU] : 128;
      }
    }
  } else {
    return null;
  }

  return RawFrame(
    pixels: out,
    width: width,
    height: height,
    format: FrameFormat.nv21,
    rotation: rotation,
    tMs: tMs ?? DateTime.now().millisecondsSinceEpoch,
  );
}
