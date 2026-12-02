import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vocal_vision/vision/low_light.dart';
import 'package:vocal_vision/vision/preprocess.dart';

RawFrame _nv21(int w, int h, int yVal) {
  final pixels = Uint8List((w * h * 3) ~/ 2);
  pixels.fillRange(0, w * h, yVal.clamp(0, 255));
  return RawFrame(pixels: pixels, width: w, height: h, format: FrameFormat.nv21);
}

RawFrame _rgba(int w, int h, int r, int g, int b) {
  final pixels = Uint8List(w * h * 4);
  for (var i = 0; i < pixels.length; i += 4) {
    pixels[i] = r;
    pixels[i + 1] = g;
    pixels[i + 2] = b;
    pixels[i + 3] = 255;
  }
  return RawFrame(pixels: pixels, width: w, height: h, format: FrameFormat.rgba8888);
}

void main() {
  test('estimateFrameLuma đo chính xác độ sáng NV21, RGBA và khung lỗi', () {
    expect(estimateFrameLuma(_nv21(64, 64, 18)), closeTo(18.0, 0.5));
    expect(estimateFrameLuma(_nv21(64, 64, 210)), closeTo(210.0, 0.5));
    expect(estimateFrameLuma(_rgba(64, 64, 200, 200, 200)), closeTo(199.0, 2.0));
    expect(estimateFrameLuma(_rgba(64, 64, 10, 10, 10)), closeTo(9.9, 1.5));

    final broken = RawFrame(
      pixels: Uint8List(0),
      width: 0,
      height: 0,
      format: FrameFormat.nv21,
    );
    expect(estimateFrameLuma(broken), 128.0);
  });

  test('AutoTorchController: chờ đủ ngưỡng tối, chống nhấp nháy minOnMs, và tắt khi sáng', () {
    final ctrl = AutoTorchController();

    // Khung tối thoáng qua chưa đủ 1500ms -> chưa bật
    expect(ctrl.update(luma: 22.0, tMs: 1000, mode: TorchMode.auto), isNull);
    expect(ctrl.isTorchOn, isFalse);

    // Liên tục tối đủ 1500ms -> tự động bật đèn
    expect(ctrl.update(luma: 20.0, tMs: 2600, mode: TorchMode.auto), isTrue);
    expect(ctrl.isTorchOn, isTrue);

    // Ngay cả khi flash phản xạ làm ảnh sáng lên 200 ngay sau đó, trong minOnMs (8000ms)
    // đèn vẫn KHÔNG tắt để chống hiện tượng nhấp nháy bật/tắt liên tục.
    expect(ctrl.update(luma: 205.0, ambientLux: 120.0, tMs: 6000, mode: TorchMode.auto), isNull);
    expect(ctrl.isTorchOn, isTrue);

    // Hết minOnMs (tMs = 11000), bắt đầu đếm chuỗi sáng liên tục (>= 5000ms)
    expect(ctrl.update(luma: 185.0, ambientLux: 80.0, tMs: 11000, mode: TorchMode.auto), isNull);
    expect(ctrl.update(luma: 190.0, ambientLux: 85.0, tMs: 16200, mode: TorchMode.auto), isFalse);
    expect(ctrl.isTorchOn, isFalse);
  });

  test('AutoTorchController: tôn trọng chế độ thủ công On / Off', () {
    final ctrl = AutoTorchController();
    expect(ctrl.update(luma: 220.0, tMs: 100, mode: TorchMode.on), isTrue);
    expect(ctrl.update(luma: 220.0, tMs: 200, mode: TorchMode.on), isNull);
    expect(ctrl.update(luma: 10.0, tMs: 300, mode: TorchMode.off), isFalse);
    expect(ctrl.update(luma: 10.0, tMs: 400, mode: TorchMode.off), isNull);
  });
}
