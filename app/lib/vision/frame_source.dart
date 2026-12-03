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
  /// isBusy: kiểm tra consumer có đang bận xử lý khung trước hay không,
  /// giúp bỏ qua sớm việc chuyển đổi YUV->NV21 và triệt tiêu 100% rác bộ nhớ GC.
  Future<void> start(void Function(RawFrame frame) onFrame, {bool Function()? isBusy});

  /// Dừng nhận khung nhưng giữ phiên để có thể `start` lại.
  Future<void> stop();

  Future<void> dispose();

  /// Controller camera thật nếu nguồn hình ảnh là camera thiết bị.
  CameraController? get cameraController => null;

  /// Thiết bị có thể đổi chiều camera (sau <-> trước) được hay không.
  bool get canSwitchCamera => false;

  /// Đổi giữa camera sau và camera trước nếu thiết bị có nhiều camera.
  Future<bool> switchCamera() async => false;

  /// Thiết bị hiện tại có hỗ trợ đèn Flash trợ sáng (torch) không.
  bool get supportsTorch => false;

  /// Đèn Flash trợ sáng có đang bật không.
  bool get isTorchOn => false;

  /// Bật/tắt đèn Flash trợ sáng liên tục (`FlashMode.torch` / `FlashMode.off`).
  Future<bool> setTorch(bool enabled) async => false;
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

/// Nguồn giả lập nhẹ trên Flutter Web để xem giao diện Radar và tương tác Demo giả lập.
class WebPreviewFrameSource implements FrameSource {
  bool _torchOn = false;

  @override
  String get label => 'Xem giao diện Web';

  @override
  bool get isLive => false;

  @override
  CameraController? get cameraController => null;

  @override
  bool get canSwitchCamera => false;

  @override
  Future<bool> switchCamera() async => false;

  @override
  bool get supportsTorch => true;

  @override
  bool get isTorchOn => _torchOn;

  @override
  Future<bool> setTorch(bool enabled) async {
    _torchOn = enabled;
    return true;
  }

  @override
  Future<void> start(void Function(RawFrame frame) onFrame, {bool Function()? isBusy}) async {}

  @override
  Future<void> stop() async {
    _torchOn = false;
  }

  @override
  Future<void> dispose() async {
    _torchOn = false;
  }
}

/// Phát lại một loạt ảnh, quay vòng. Dùng trên desktop và trong test.
class ReplayFrameSource implements FrameSource {
  @override
  CameraController? get cameraController => null;

  @override
  bool get canSwitchCamera => false;

  @override
  Future<bool> switchCamera() async => false;

  @override
  bool get supportsTorch => false;

  @override
  bool get isTorchOn => false;

  @override
  Future<bool> setTorch(bool enabled) async => false;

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
  Future<void> start(void Function(RawFrame frame) onFrame, {bool Function()? isBusy}) async {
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
      if (!_running || busy || (isBusy != null && isBusy())) return;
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
/// LƯU Ý QUAN TRỌNG:
/// 1. KHÔNG truyền `imageFormatGroup: ImageFormatGroup.nv21` vào
/// `CameraController`! Trong `camera_android_camerax`, khi cấu hình
/// `OUTPUT_IMAGE_FORMAT_NV21`, CameraX trả về một `ImageProxy` chỉ có **1 plane**
/// nhưng plugin vẫn gọi `ImageProxyUtils.planesToNV21(planes)` bên phía Java
/// (hàm này kiểm tra `if (planes.size() < 3) throw IllegalArgumentException`)
/// làm văng app (FATAL EXCEPTION trên main thread) ngay khi vào màn hình canh
/// đường! Để mặc định `ImageFormatGroup.yuv420`, CameraX luôn trả đủ 3 plane
/// Y, U, V an toàn trên mọi máy thật và máy ảo Android, sau đó `nv21Frame`
/// bên dưới đan thành đệm NV21 chuẩn cho bước tiền xử lý YOLO.
///
/// 2. KHÔNG truyền `fps: 15` (để null mặc định)! Truyền `fps: 15` sẽ ép CameraX đặt
/// `CONTROL_AE_TARGET_FPS_RANGE = [15, 15]`. Trên hầu hết máy Android thật, dải cố
/// định [15, 15] không nằm trong `CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES` của phần cứng,
/// làm Camera2 HAL ném `IllegalArgumentException` trên main thread khiến app bị văng
/// ngay lập tức khi mở camera. Để null để CameraX tự chọn dải tối ưu của phần cứng.
class CameraFrameSource implements FrameSource {
  CameraFrameSource({
    this.preset = ResolutionPreset.medium,
    this.targetFps,
    CameraLensDirection initialLensDirection = CameraLensDirection.back,
  }) : _currentLens = initialLensDirection;

  final ResolutionPreset preset;
  final int? targetFps;

  CameraController? _controller;
  CameraDescription? _currentDesc;
  CameraLensDirection _currentLens;
  List<CameraDescription> _cachedCameras = const [];
  void Function(RawFrame frame)? _onFrameCallback;
  bool Function()? _isBusyCallback;
  bool _switching = false;
  bool _running = false;
  bool _starting = false;
  bool _disposed = false;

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
  Uint8List? _cachedNv21Buffer;
  bool _torchOn = false;

  @override
  String get label => _label;

  @override
  CameraController? get cameraController => _controller;

  @override
  bool get isLive => true;

  @override
  bool get canSwitchCamera => _cachedCameras.length > 1 || _cachedCameras.isEmpty;

  @override
  bool get supportsTorch =>
      _currentLens == CameraLensDirection.back &&
      _controller?.value.isInitialized == true;

  @override
  bool get isTorchOn => _torchOn;

  @override
  Future<bool> setTorch(bool enabled) async {
    final c = _controller;
    if (c == null || !supportsTorch) {
      _torchOn = false;
      return false;
    }
    try {
      await c.setFlashMode(enabled ? FlashMode.torch : FlashMode.off);
      _torchOn = enabled;
      return true;
    } catch (e) {
      debugPrint('CameraFrameSource.setTorch($enabled) error: $e');
      if (!enabled) _torchOn = false;
      return false;
    }
  }

  CameraLensDirection get currentLens => _currentLens;

  /// Dọn sạch rồi báo "lệnh mở đã bị hủy" nếu người dùng bấm Dừng giữa chừng.
  /// Ném lỗi để `startGuard` đi đúng một đường xử lý thất bại duy nhất.
  Future<void> _abortIfCancelled(CameraController? controller) async {
    if (!_stopRequested) return;
    _stopRequested = false;
    _controller = null;
    _running = false;
    try {
      if (controller?.value.isStreamingImages == true) {
        await controller?.stopImageStream();
      }
    } catch (e) {
      debugPrint('hủy mở camera stopImageStream: $e');
    }
    try {
      await controller?.dispose();
    } catch (e) {
      debugPrint('hủy mở camera: $e');
    }
    throw StateError('đã hủy lệnh mở camera (người dùng bấm Dừng)');
  }

  /// Mở camera rồi phát khung. Bắt toàn bộ lỗi (CameraException, PlatformException,
  /// Exception, Error) sạch sẽ không bao giờ để ném uncaught exception làm văng app.
  @override
  Future<void> start(void Function(RawFrame frame) onFrame, {bool Function()? isBusy}) async {
    if (_disposed) {
      throw StateError('CameraFrameSource đã bị dispose, không thể mở lại');
    }
    if (_running || _starting) return;
    _starting = true;
    try {
      _stopRequested = false;
      _onFrameCallback = onFrame;
      _isBusyCallback = isBusy;

      final old = _controller;
      _controller = null;
      if (old != null) {
        try {
          if (old.value.isStreamingImages) {
            await old.stopImageStream();
          }
        } catch (_) {}
        try {
          await old.dispose();
        } catch (_) {}
      }

    List<CameraDescription> cameras = const [];
    try {
      cameras = await availableCameras();
      _cachedCameras = cameras;
    } on CameraException catch (e) {
      throw StateError(
        'lỗi tìm camera (${e.code}: ${e.description ?? 'không rõ lý do'})',
      );
    } on PlatformException catch (e) {
      throw StateError(
        'lỗi hệ thống camera (${e.code}: ${e.message ?? 'không rõ lý do'})',
      );
    } catch (e) {
      throw StateError('không thể truy cập danh sách camera: $e');
    }

    await _abortIfCancelled(null);
    if (cameras.isEmpty) throw StateError('máy không có camera nào');
    final selected = cameras.firstWhere(
      (c) => c.lensDirection == _currentLens,
      orElse: () => cameras.first,
    );
    _currentDesc = selected;
    _currentLens = selected.lensDirection;

    CameraController? controller;
    try {
      controller = CameraController(
        selected,
        preset,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );

      // initialize() là chỗ CameraX hỏi quyền, cấu hình preview và capture session
      await controller.initialize();
      await _abortIfCancelled(controller);

      _controller = controller;
      // App khóa chiều dọc: ảnh phải xoay thêm đúng sensorOrientation để đứng.
      _rotation = ((selected.sensorOrientation / 90).round() * 90) % 360;
      final ps = controller.value.previewSize;
      final sizeStr = ps != null ? '${ps.width.toInt()}x${ps.height.toInt()}' : '';
      final dirName = selected.lensDirection == CameraLensDirection.back
          ? 'Camera sau'
          : (selected.lensDirection == CameraLensDirection.front ? 'Camera trước' : 'Camera');
      _label = '$dirName $sizeStr'.trim();

      await controller.startImageStream((CameraImage image) {
        if (!_running) return;
        if (isBusy != null && isBusy()) return;
        try {
          final frame = nv21Frame(
            image,
            rotation: _rotation,
            outBuffer: _cachedNv21Buffer,
          );
          if (frame != null) {
            _cachedNv21Buffer = frame.pixels;
            onFrame(frame);
          }
        } catch (e) {
          debugPrint('nv21Frame stream error: $e');
        }
      });
      await _abortIfCancelled(controller);
      _running = true;
    } on CameraException catch (e) {
      _controller = null;
      _running = false;
      try {
        await controller?.dispose();
      } catch (_) {}
      throw StateError(switch (e.code) {
        'CameraAccessDenied' =>
          'chưa được cấp quyền camera - bật quyền Camera cho app trong Cài đặt rồi thử lại',
        'CameraPermissionsRequestOngoing' =>
          'đang có một lần xin quyền chưa xong, chờ chút rồi bấm lại',
        _ => 'mở camera thất bại (${e.code}: ${e.description ?? 'không rõ lý do'})',
      });
    } on PlatformException catch (e) {
      _controller = null;
      _running = false;
      try {
        await controller?.dispose();
      } catch (_) {}
      throw StateError(
        'lỗi hệ thống khi mở camera (${e.code}: ${e.message ?? 'không rõ lý do'})',
      );
    } catch (e) {
      _controller = null;
      _running = false;
      try {
        await controller?.dispose();
      } catch (_) {}
      if (e is StateError && e.message.contains('đã hủy lệnh mở camera')) {
        rethrow;
      }
      throw StateError('không thể khởi tạo camera: $e');
    }
  } finally {
      _starting = false;
    }
  }

  @override
  Future<bool> switchCamera() async {
    if (_switching || !_running || _stopRequested) return false;
    _switching = true;
    try {
      var cameras = _cachedCameras;
      if (cameras.isEmpty) {
        try {
          cameras = await availableCameras();
          _cachedCameras = cameras;
        } catch (_) {}
      }
      if (cameras.length <= 1) return false;

      final targetDirection = _currentLens == CameraLensDirection.back
          ? CameraLensDirection.front
          : CameraLensDirection.back;

      final nextDesc = cameras.firstWhere(
        (c) => c.lensDirection == targetDirection,
        orElse: () => cameras.firstWhere(
          (c) => c != _currentDesc,
          orElse: () => cameras.first,
        ),
      );

      if (nextDesc == _currentDesc) {
        return false;
      }

      final oldController = _controller;
      _controller = null;
      _torchOn = false;
      if (oldController != null) {
        try {
          await oldController.setFlashMode(FlashMode.off);
        } catch (_) {}
        try {
          if (oldController.value.isStreamingImages) {
            await oldController.stopImageStream();
          }
        } catch (e) {
          debugPrint('CameraFrameSource switch stopImageStream error: $e');
        }
        try {
          await oldController.dispose();
        } catch (e) {
          debugPrint('CameraFrameSource switch dispose error: $e');
        }
      }

      if (!_running || _stopRequested) return false;

      final nextController = CameraController(
        nextDesc,
        preset,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );

      await nextController.initialize();
      if (!_running || _stopRequested) {
        try {
          await nextController.dispose();
        } catch (_) {}
        return false;
      }

      _controller = nextController;
      _currentDesc = nextDesc;
      _currentLens = nextDesc.lensDirection;
      _rotation = ((nextDesc.sensorOrientation / 90).round() * 90) % 360;

      final ps = nextController.value.previewSize;
      final sizeStr = ps != null ? '${ps.width.toInt()}x${ps.height.toInt()}' : '';
      final dirName = nextDesc.lensDirection == CameraLensDirection.back
          ? 'Camera sau'
          : (nextDesc.lensDirection == CameraLensDirection.front ? 'Camera trước' : 'Camera');
      _label = '$dirName $sizeStr'.trim();

      final onFrame = _onFrameCallback;
      if (onFrame != null) {
        await nextController.startImageStream((CameraImage image) {
          if (!_running) return;
          if (_isBusyCallback != null && _isBusyCallback!()) return;
          try {
            final frame = nv21Frame(
              image,
              rotation: _rotation,
              outBuffer: _cachedNv21Buffer,
            );
            if (frame != null) {
              _cachedNv21Buffer = frame.pixels;
              onFrame(frame);
            }
          } catch (e) {
            debugPrint('nv21Frame stream error: $e');
          }
        });
      }

      return true;
    } catch (e) {
      debugPrint('CameraFrameSource.switchCamera error: $e');
      return false;
    } finally {
      _switching = false;
    }
  }

  @override
  Future<void> stop() async {
    _running = false;
    _stopRequested = true;
    _cachedNv21Buffer = null;
    _torchOn = false;
    final controller = _controller;
    _controller = null;
    if (controller == null) return;
    try {
      await controller.setFlashMode(FlashMode.off);
    } catch (_) {}
    try {
      if (controller.value.isStreamingImages) {
        await controller.stopImageStream();
      }
    } catch (e) {
      debugPrint('CameraFrameSource.stop stopImageStream error: $e');
    }
    try {
      await controller.dispose();
    } catch (e) {
      debugPrint('CameraFrameSource.stop dispose error: $e');
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _running = false;
    _stopRequested = true; // chặn start() mở lại sau khi đã dispose
    _cachedNv21Buffer = null;
    _torchOn = false;
    _onFrameCallback = null;
    _isBusyCallback = null;
    _cachedCameras = const [];
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      try {
        await controller.setFlashMode(FlashMode.off);
      } catch (_) {}
      try {
        if (controller.value.isStreamingImages) {
          await controller.stopImageStream();
        }
      } catch (e) {
        debugPrint('CameraFrameSource.dispose stopImageStream error: $e');
      }
      try {
        await controller.dispose();
      } catch (e) {
        debugPrint('CameraFrameSource.dispose error: $e');
      }
    }
  }
}

/// Đệm NV21 kế tiếp: Y rồi VU xen kẽ. Hai thành phần đầu của một điểm ảnh màu
/// thuộc hai ô chẵn, nên width/height phải chẵn - CameraX luôn trả như vậy.
/// Có kiểm tra biên chặt chẽ (`pixelStride` và `rowStride` của YUV_420_888, 1 plane,
/// 2 plane, 3 plane) để không bao giờ ném `RangeError` kể cả khi driver camera
/// cắt bỏ byte padding cuối hàng hay kích thước bất thường.
RawFrame? nv21Frame(
  CameraImage image, {
  int rotation = 0,
  int? tMs,
  Uint8List? outBuffer,
}) {
  try {
    final width = image.width & ~1;
    final height = image.height & ~1;
    if (width <= 0 || height <= 0) return null;
    final yBytes = width * height;
    final cBytes = (width >> 1) * (height >> 1) * 2;
    final needBytes = yBytes + cBytes;
    final Uint8List out = (outBuffer != null && outBuffer.length == needBytes)
        ? outBuffer
        : Uint8List(needBytes);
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
          final dstStart = y * width;
          if (copyLen > 0 && dstStart + copyLen <= out.length) {
            out.setRange(dstStart, dstStart + copyLen, src, srcStart);
          }
        }
        final chromaRows = height >> 1;
        final chromaBase = row * height;
        for (var y = 0; y < chromaRows; y++) {
          final srcStart = chromaBase + y * row;
          if (srcStart >= src.length) break;
          final copyLen = (srcStart + width <= src.length) ? width : (src.length - srcStart);
          final dstStart = yBytes + y * width;
          if (copyLen > 0 && dstStart + copyLen <= out.length) {
            out.setRange(dstStart, dstStart + copyLen, src, srcStart);
          }
        }
      }
    } else if (planes.length == 2) {
      // 2 planes: Plane 0 là Y, Plane 1 là UV hoặc VU xen kẽ (semi-planar NV12 / NV21)
      final yPlane = planes[0];
      final uvPlane = planes[1];
      final yBuf = yPlane.bytes;
      final uvBuf = uvPlane.bytes;
      final rowY = yPlane.bytesPerRow <= 0 ? width : yPlane.bytesPerRow;
      for (var y = 0; y < height; y++) {
        final srcStart = y * rowY;
        if (srcStart >= yBuf.length) break;
        final copyLen = (srcStart + width <= yBuf.length) ? width : (yBuf.length - srcStart);
        final dstStart = y * width;
        if (copyLen > 0 && dstStart + copyLen <= out.length) {
          out.setRange(dstStart, dstStart + copyLen, yBuf, srcStart);
        }
      }
      final halfH = height >> 1;
      final rowUV = uvPlane.bytesPerRow <= 0 ? width : uvPlane.bytesPerRow;
      for (var y = 0; y < halfH; y++) {
        final srcStart = y * rowUV;
        if (srcStart >= uvBuf.length) break;
        final copyLen = (srcStart + width <= uvBuf.length) ? width : (uvBuf.length - srcStart);
        final dstStart = yBytes + y * width;
        if (copyLen > 0 && dstStart + copyLen <= out.length) {
          out.setRange(dstStart, dstStart + copyLen, uvBuf, srcStart);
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
        final dstStart = i * width;
        if (copyLen > 0 && dstStart + copyLen <= out.length) {
          out.setRange(dstStart, dstStart + copyLen, yBuf, srcStart);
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
          if (at + 1 >= out.length) break;
          final idxV = baseV + j * pixV;
          final idxU = baseU + j * pixU;
          out[at++] = (idxV >= 0 && idxV < vBuf.length) ? vBuf[idxV] : 128;
          out[at++] = (idxU >= 0 && idxU < uBuf.length) ? uBuf[idxU] : 128;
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
  } catch (e, st) {
    debugPrint('nv21Frame error: $e\n$st');
    return null;
  }
}
