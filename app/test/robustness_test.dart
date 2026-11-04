/// Kiểm biên (robustness) của pipeline thị giác với đầu vào xấu.
///
/// Lý do nhóm test này tồn tại: một exception lọt ra ngoài là
/// `GuardController._process` bắt được và gọi `_failAndSay` -> **dừng hẳn ca trực**
/// rồi nói "Lỗi xử lý khung hình". Với người mù đang đi đường, "dừng vì một khung
/// hình hỏng" nguy hiểm gần bằng "im lặng": thiết bị đang là chỗ dựa thì nghỉ việc
/// giữa chừng. Nên khung xấu phải được xử *mềm* ở biên, không chết giữa pipeline.
///
/// Ba lỗi thật đã bị nhóm test này bắt được ngay lần chạy đầu:
///  * `letterboxParams(0, 0)` ném `Unsupported operation: Infinity or NaN toInt`
///    (size/0 = Infinity, `_pyRound(0*Infinity)` = NaN, `.floor()` của NaN là lỗi).
///  * `fillTensor` đọc quá cuối đệm ảnh bị cắt -> `RangeError` giữa vòng lặp.
///  * đường nào cũng kết liễu ca trực chỉ vì một khung hình méo.
library;

import 'dart:typed_data';

import 'package:camera/camera.dart';
// ignore: depend_on_referenced_packages
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vocal_vision/vision/frame_source.dart';
import 'package:vocal_vision/vision/postprocess.dart';
import 'package:vocal_vision/vision/preprocess.dart';

CameraImage fakeImage({
  required int width,
  required int height,
  required List<CameraImagePlane> planes,
  ImageFormatGroup group = ImageFormatGroup.yuv420,
}) {
  return CameraImage.fromPlatformInterface(
    CameraImageData(
      format: CameraImageFormat(group, raw: 35),
      planes: planes,
      width: width,
      height: height,
    ),
  );
}

RawFrame rgba({required int w, required int h, required int bytes, int? fill}) {
  // Viết tay `cond ? Uint8List(n) : Uint8List(n)..fillRange(...)` KHÔNG như hiểu:
  // cascade bind chặt hơn conditional nên nó gắn lên KẾT QUẢ của conditional, và
  // `fillRange` chạy cả khi `fill == null` -> "Invalid argument(s) (fillValue):
  // Must not be null". Phải tách thành hai câu rõ ràng.
  final px = Uint8List(bytes);
  if (fill != null) px.fillRange(0, bytes, fill);
  return RawFrame(pixels: px, width: w, height: h, format: FrameFormat.rgba8888);
}

/// Giá trị pad **sau khi đã làm tròn vào Float32List**.
///
/// So trực tiếp `kPadValue / 255.0` (double 64 bit) với một ô của `Float32List` là
/// luôn lệch ở bit thứ 8: tensor lưu float32 nên `every((v) => v == _pad)` sẽ fail
/// dù đệm đúng pad 114. Lấy đúng giá trị đã lưu về so cho chắc.
final double _pad = (Float32List(1)..[0] = kPadValue / 255.0)[0];

bool isAllPad(Float32List t) => t.every((v) => v == _pad);

void main() {
  group('biên của letterbox + tensor', () {
    test('letterboxParams không sinh NaN/Infinity với kích thước thoái hóa', () {
      for (final wh in const <List<int>>[
        [0, 0],
        [1, 0],
        [0, 640],
        [-5, 10],
        [1, 1],
        [3, 2],
      ]) {
        final lb = letterboxParams(wh[0], wh[1]);
        expect(lb.ratio.isFinite, isTrue, reason: 'ratio=${lb.ratio} cho ${wh[0]}x${wh[1]}');
        expect(lb.dstW, greaterThanOrEqualTo(0), reason: 'dstW cho ${wh[0]}x${wh[1]}');
        expect(lb.dstH, greaterThanOrEqualTo(0), reason: 'dstH cho ${wh[0]}x${wh[1]}');
        expect(lb.padLeft, greaterThanOrEqualTo(0));
        expect(lb.padTop, greaterThanOrEqualTo(0));
        expect(lb.padLeft + lb.dstW, lessThanOrEqualTo(kImgSz));
      }
    });

    test('RawFrame.isUsable: đủ byte mới đi qua, NV21 tính theo 3/2', () {
      expect(rgba(w: 0, h: 0, bytes: 0).isUsable, isFalse);
      expect(rgba(w: 4, h: 4, bytes: 4 * 4 * 4 - 1).isUsable, isFalse, reason: 'thiếu 1 byte vẫn hỏng');
      expect(rgba(w: 4, h: 4, bytes: 4 * 4 * 4).isUsable, isTrue);
      final nv21 = RawFrame(
        pixels: Uint8List(8 * 8 * 3 ~/ 2),
        width: 8,
        height: 8,
        format: FrameFormat.nv21,
      );
      expect(nv21.isUsable, isTrue, reason: 'NV21 cần w*h*3/2 byte, không phải w*h*4');
    });

    test('fillTensor với đệm bị cắt: trả tensor toàn pad, không RangeError', () {
      // Đệm ảnh *ngắn hơn* w*h*4: đây chính xác là những gì một khung CameraX bị
      // cắt hoặc một asset giải mã dở dang để lại. Index tính theo (y*w+x)*4 nên
      // thiếu dòng cuối là RangeError giữa vòng lặp 409k điểm ảnh.
      final f = rgba(w: 64, h: 48, bytes: 64 * 48 * 4 - 16);
      final buf = TensorBuffer(size: kImgSz);
      fillTensor(frame: f, lb: letterboxParams(f.displayWidth, f.displayHeight), buf: buf);
      expect(isAllPad(buf.data), isTrue, reason: 'khung hỏng thì không được để lại màu nào');
      expect(buf.applied, isNull, reason: 'applied phải bị xóa để khung tốt kế tiếp tô lại pad');
    });

    test('fillTensor với khung 0x0 không ném', () {
      final f = rgba(w: 0, h: 0, bytes: 0);
      final buf = TensorBuffer(size: kImgSz);
      fillTensor(frame: f, lb: letterboxParams(f.displayWidth, f.displayHeight), buf: buf);
      expect(isAllPad(buf.data), isTrue);
    });

    test('khung hỏng KHÔNG để lại ảnh của khung tốt trước đó trong tensor', () {
      // Đây là thứ quan trọng nhất: nếu chỉ "bỏ qua" khung hỏng mà giữ nguyên
      // tensor cũ, model sẽ phát lại vật cản của khung trước - app đọc "tránh ra -
      // người" khi trước mặt đã thoáng. `fillTensor` phải tô lại pad dù ở biên.
      final good = rgba(w: 8, h: 8, bytes: 8 * 8 * 4, fill: 200);
      final buf = TensorBuffer(size: kImgSz);
      fillTensor(frame: good, lb: letterboxParams(8, 8), buf: buf);
      expect(isAllPad(buf.data), isFalse, reason: 'khung tốt phải để lại màu khác pad');

      fillTensor(
        frame: rgba(w: 8, h: 8, bytes: 8 * 8 * 4 - 4),
        lb: letterboxParams(8, 8),
        buf: buf,
      );
      expect(isAllPad(buf.data), isTrue, reason: 'tensor vẫn mang ảnh cũ sau khung hỏng');

      // và khung tốt kế tiếp phải được vẽ lại đúng chỗ (pad đã tô lại).
      fillTensor(frame: good, lb: letterboxParams(8, 8), buf: buf);
      expect(isAllPad(buf.data), isFalse);
    });

    test('decodeYolo chịu được tensor rỗng và độ dài lẻ', () {
      final lb = letterboxParams(640, 480);
      expect(decodeYolo(Float32List(0), lb: lb, imgW: 640, imgH: 480, conf: 0.25, anchors: 0), isEmpty);
      expect(
        decodeYolo(Float32List(84 * 100), lb: lb, imgW: 640, imgH: 480, conf: 0.25, anchors: 100),
        isEmpty,
      );
    });
  });

  group('nv21Frame và CameraFrameSource an toàn tuyệt đối', () {
    test('nv21Frame với 1 plane NV21', () {
      const w = 64, h = 48;
      final bytes = Uint8List(w * h * 3 ~/ 2)..fillRange(0, w * h * 3 ~/ 2, 100);
      final img = fakeImage(
        width: w,
        height: h,
        planes: [
          CameraImagePlane(bytes: bytes, bytesPerRow: w, bytesPerPixel: 1),
        ],
      );
      final frame = nv21Frame(img);
      expect(frame, isNotNull);
      expect(frame!.format, FrameFormat.nv21);
      expect(frame.width, w);
      expect(frame.height, h);
      expect(frame.pixels.length, w * h * 3 ~/ 2);
    });

    test('nv21Frame với 2 plane semi-planar (NV12 / NV21)', () {
      const w = 64, h = 48;
      final yBytes = Uint8List(w * h)..fillRange(0, w * h, 120);
      final uvBytes = Uint8List(w * (h ~/ 2))..fillRange(0, w * (h ~/ 2), 140);
      final img = fakeImage(
        width: w,
        height: h,
        planes: [
          CameraImagePlane(bytes: yBytes, bytesPerRow: w, bytesPerPixel: 1),
          CameraImagePlane(bytes: uvBytes, bytesPerRow: w, bytesPerPixel: 2),
        ],
      );
      final frame = nv21Frame(img);
      expect(frame, isNotNull);
      expect(frame!.format, FrameFormat.nv21);
      expect(frame.pixels.length, w * h * 3 ~/ 2);
    });

    test('nv21Frame với 3 plane YUV420 chuẩn (pixelStride 1 & 2)', () {
      const w = 64, h = 48;
      final yBytes = Uint8List(w * h)..fillRange(0, w * h, 80);
      final uBytes = Uint8List((w ~/ 2) * (h ~/ 2) * 2)..fillRange(0, (w ~/ 2) * (h ~/ 2) * 2, 110);
      final vBytes = Uint8List((w ~/ 2) * (h ~/ 2) * 2)..fillRange(0, (w ~/ 2) * (h ~/ 2) * 2, 130);
      final img = fakeImage(
        width: w,
        height: h,
        planes: [
          CameraImagePlane(bytes: yBytes, bytesPerRow: w, bytesPerPixel: 1),
          CameraImagePlane(bytes: uBytes, bytesPerRow: w, bytesPerPixel: 2),
          CameraImagePlane(bytes: vBytes, bytesPerRow: w, bytesPerPixel: 2),
        ],
      );
      final frame = nv21Frame(img);
      expect(frame, isNotNull);
      expect(frame!.format, FrameFormat.nv21);
      expect(frame.pixels.length, w * h * 3 ~/ 2);
    });

    test('nv21Frame với buffer bị cắt ngắn không bao giờ throw RangeError', () {
      const w = 64, h = 48;
      // Đệm bị cắt ngắn hơn so với width*height
      final yBytes = Uint8List(w * h - 50);
      final uBytes = Uint8List(10);
      final vBytes = Uint8List(5);
      final img = fakeImage(
        width: w,
        height: h,
        planes: [
          CameraImagePlane(bytes: yBytes, bytesPerRow: w, bytesPerPixel: 1),
          CameraImagePlane(bytes: uBytes, bytesPerRow: w, bytesPerPixel: 2),
          CameraImagePlane(bytes: vBytes, bytesPerRow: w, bytesPerPixel: 2),
        ],
      );
      final frame = nv21Frame(img);
      expect(frame, isNotNull);
      expect(frame!.pixels.length, w * h * 3 ~/ 2);
    });

    test('nv21Frame với 0 plane hoặc kích thước 0x0 an toàn trả null', () {
      final img0 = fakeImage(width: 0, height: 0, planes: []);
      expect(nv21Frame(img0), isNull);

      final imgNoPlanes = fakeImage(width: 64, height: 48, planes: []);
      expect(nv21Frame(imgNoPlanes), isNull);
    });

    test('CameraFrameSource khởi tạo an toàn với targetFps mặc định null', () {
      final source = CameraFrameSource();
      expect(source.targetFps, isNull);
      expect(source.isLive, isTrue);
      expect(source.label, 'camera');
    });

    test('CameraFrameSource: stop() và dispose() dọn sạch controller, dispose chặn start() gọi lại', () async {
      final source = CameraFrameSource();
      expect(source.cameraController, isNull);
      await source.stop();
      expect(source.cameraController, isNull);
      await source.dispose();
      expect(source.cameraController, isNull);
      expect(
        () => source.start((_) {}),
        throwsA(isA<StateError>().having((e) => e.message, 'message', contains('đã bị dispose'))),
      );
    });

    test('nv21Frame tái sử dụng outBuffer không sinh rác GC', () {
      const w = 64, h = 48;
      final yBytes = Uint8List(w * h)..fillRange(0, w * h, 120);
      final uvBytes = Uint8List(w * (h ~/ 2))..fillRange(0, w * (h ~/ 2), 140);
      final img = fakeImage(
        width: w,
        height: h,
        planes: [
          CameraImagePlane(bytes: yBytes, bytesPerRow: w, bytesPerPixel: 1),
          CameraImagePlane(bytes: uvBytes, bytesPerRow: w, bytesPerPixel: 2),
        ],
      );
      final preallocated = Uint8List(w * h * 3 ~/ 2);
      final frame = nv21Frame(img, outBuffer: preallocated);
      expect(frame, isNotNull);
      expect(identical(frame!.pixels, preallocated), isTrue);
    });
  });
}
