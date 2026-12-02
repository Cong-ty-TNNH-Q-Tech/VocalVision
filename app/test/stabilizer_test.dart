import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vocal_vision/engine/classes_o365.dart';
import 'package:vocal_vision/engine/detection.dart';
import 'package:vocal_vision/engine/geometry.dart';
import 'package:vocal_vision/vision/detection_stabilizer.dart';
import 'package:vocal_vision/vision/postprocess.dart';
import 'package:vocal_vision/vision/preprocess.dart';

int _o365Id(String key) => kObjects365Registry.firstWhere((s) => s.key == key).cocoId;

void main() {
  group('Cross-Class Overlap Suppression Tests', () {
    test('Triệt tiêu hộp trùng lặp liên lớp khi IoU vượt ngưỡng crossClassThr', () {
      // Giả lập 2 hộp ở cùng 1 vị trí (chồng lấn IoU = 0.85):
      // Hộp 1: điện thoại (cocoId: 61), conf: 0.55
      // Hộp 2: tủ lạnh (cocoId: 133), conf: 0.48
      final detPhone = RawDetection(
        trackId: null,
        cocoId: 61,
        conf: 0.55,
        box: const Box(100, 100, 200, 300),
      );
      final detFridge = RawDetection(
        trackId: null,
        cocoId: 133,
        conf: 0.48,
        box: const Box(105, 105, 195, 295),
      );

      // Khi không có crossClassThr (class-wise NMS truyền thống): CẢ HAI ĐỀU GIỮ LẠI
      final standardNms = nms([detPhone, detFridge], thr: 0.7);
      expect(standardNms.length, 2, reason: 'NMS truyền thống không lọc khác lớp');

      // Khi bật Cross-Class NMS (crossClassThr = 0.60): CHỈ GIỮ ĐIỆN THOẠI (conf cao hơn)
      final crossNms = nms([detPhone, detFridge], thr: 0.7, crossClassThr: 0.60);
      expect(crossNms.length, 1, reason: 'Chỉ giữ lại 1 nhãn có điểm cao nhất');
      expect(crossNms.first.cocoId, 61);
      expect(crossNms.first.conf, 0.55);
    });
  });

  group('Physical Scale Sanity Check Tests', () {
    test('Loại bỏ nhận diện Tủ lạnh nếu hộp quá nhỏ trên mặt bàn', () {
      final fridgeId = _o365Id('refrigerator');
      // Hộp kích thước 50x80 px trên ảnh 640x480 (hRatio = 80/480 = 0.166 < 0.20)
      final tinyFridge = RawDetection(
        trackId: null,
        cocoId: fridgeId,
        conf: 0.50,
        box: const Box(100, 100, 150, 180),
      );
      expect(isPhysicallyPlausible(tinyFridge, 640, 480, 365), isFalse);

      // Hộp kích thước lớn thật (hRatio = 350/480 = 0.729 >= 0.20)
      final realFridge = RawDetection(
        trackId: null,
        cocoId: fridgeId,
        conf: 0.80,
        box: const Box(100, 50, 300, 400),
      );
      expect(isPhysicallyPlausible(realFridge, 640, 480, 365), isTrue);
    });

    test('Giữ lại vật thể nhỏ thực tế (điện thoại, chìa khoá, chuột)', () {
      final phoneId = _o365Id('cell_phone');
      final phone = RawDetection(
        trackId: null,
        cocoId: phoneId,
        conf: 0.50,
        box: const Box(100, 100, 150, 200),
      );
      expect(isPhysicallyPlausible(phone, 640, 480, 365), isTrue);
    });
  });

  group('Temporal Multi-Frame Voting Tests', () {
    test('Vật thể ở độ tin cậy trung bình (0.45 - 0.60) cần 2 khung hình để xác nhận', () {
      final stabilizer = DetectionStabilizer(minConfirmedFrames: 2, instantConfidence: 0.60);

      final detFrame1 = RawDetection(
        trackId: null,
        cocoId: 61, // Phone
        conf: 0.50,
        box: const Box(100, 100, 200, 250),
      );

      // Khung hình 1: Lần đầu nhìn thấy -> chưa xác nhận ngay
      final out1 = stabilizer.filter([detFrame1], 640, 480, 100, 365);
      expect(out1.isEmpty, isTrue, reason: 'Khung 1 cần xác thực thêm');

      // Khung hình 2: Xuất hiện lần thứ hai -> XÁC NHẬN!
      final detFrame2 = RawDetection(
        trackId: null,
        cocoId: 61,
        conf: 0.52,
        box: const Box(102, 101, 202, 251),
      );
      final out2 = stabilizer.filter([detFrame2], 640, 480, 160, 365);
      expect(out2.length, 1);
      expect(out2.first.cocoId, 61);
    });

    test('Nhiễu chớp tắt 1 khung hình (Glitch) bị loại bỏ hoàn toàn', () {
      final stabilizer = DetectionStabilizer(minConfirmedFrames: 2, instantConfidence: 0.60);

      final glitch = RawDetection(
        trackId: null,
        cocoId: 25, // Chậu cây nhầm
        conf: 0.48,
        box: const Box(50, 50, 120, 120),
      );

      // Khung 1: Thấy glitch
      final out1 = stabilizer.filter([glitch], 640, 480, 100, 365);
      expect(out1.isEmpty, isTrue);

      // Khung 2: Glitch biến mất (không còn trong danh sách detections)
      final out2 = stabilizer.filter([], 640, 480, 160, 365);
      expect(out2.isEmpty, isTrue);

      // Khung 3: Glitch không bao giờ được phát ra tiếng
      final out3 = stabilizer.filter([], 640, 480, 220, 365);
      expect(out3.isEmpty, isTrue);
    });

    test('Vật cản có độ tin cậy cao (>= 0.60) được thông qua ngay lập tức', () {
      final stabilizer = DetectionStabilizer(minConfirmedFrames: 2, instantConfidence: 0.60);

      final clearObstacle = RawDetection(
        trackId: null,
        cocoId: 0, // Người
        conf: 0.85,
        box: const Box(100, 50, 300, 450),
      );

      // Ngay khung 1 đã thông qua 0ms độ trễ
      final out1 = stabilizer.filter([clearObstacle], 640, 480, 100, 365);
      expect(out1.length, 1);
      expect(out1.first.cocoId, 0);
      expect(out1.first.conf, 0.85);
    });

    test('Cross-Class NMS chọn lọc: giữ cả người và xe máy chồng lấn, lọc cặp xe ô tô vs xe tải', () {
      final person = const RawDetection(
        trackId: null,
        cocoId: 0, // person
        conf: 0.88,
        box: Box(100, 100, 200, 300),
      );
      final moto = const RawDetection(
        trackId: null,
        cocoId: 3, // motorcycle (IoU ~0.82 > 0.65)
        conf: 0.62,
        box: Box(105, 110, 195, 295),
      );
      final keptPair = nms(
        [person, moto],
        thr: 0.70,
        crossClassThr: 0.65,
        canCrossSuppress: (a, b) => shouldSuppressCrossClassPair(a, b, 80),
      );
      expect(keptPair.length, 2, reason: 'Không được để person xóa mất xe máy');

      final car = const RawDetection(
        trackId: null,
        cocoId: 2, // car
        conf: 0.80,
        box: Box(50, 50, 250, 250),
      );
      final truck = const RawDetection(
        trackId: null,
        cocoId: 7, // truck
        conf: 0.55,
        box: Box(55, 55, 245, 245),
      );
      final dedup = nms(
        [car, truck],
        thr: 0.70,
        crossClassThr: 0.65,
        canCrossSuppress: (a, b) => shouldSuppressCrossClassPair(a, b, 80),
      );
      expect(dedup.length, 1);
      expect(dedup.single.cocoId, 2);
    });

    test('Track frame 1 conf cao giữ mạch qua frame 2 conf tụt nhẹ, khớp xe nhanh và làm mượt EMA', () {
      final stabilizer = DetectionStabilizer(
        minConfirmedFrames: 2,
        instantConfidence: 0.55,
        matchIou: 0.25,
        emaAlpha: 0.5,
      );

      // Frame 1: conf >= 0.55 -> thông qua ngay AND phải tạo sẵn track confirmed
      final f1 = stabilizer.filter(
        const [
          RawDetection(trackId: null, cocoId: 3, conf: 0.75, box: Box(100, 100, 200, 300)),
        ],
        640,
        480,
        100,
        80,
      );
      expect(f1.length, 1);
      expect(f1.first.trackId, isNotNull);

      // Frame 2: di chuyển nhanh (dịch 50px ngang -> IoU thấp) và conf sụt còn 0.42 < instantConfidence
      // Phải khớp bằng center-distance fallback + KHÔNG bị chặn ở khung 2 + hộp làm mượt EMA!
      final f2 = stabilizer.filter(
        const [
          RawDetection(trackId: null, cocoId: 3, conf: 0.42, box: Box(185, 100, 285, 320)),
        ],
        640,
        480,
        250,
        80,
      );
      expect(f2.length, 1, reason: 'Xe di chuyển nhanh + tụt nhẹ conf phải giữ được track liên tục');
      expect(f2.first.trackId, f1.first.trackId);
      // EMA 0.5 * (200 + 220) -> y2 = 310 thay vì nhảy vọt 320
      expect(f2.first.box.y2, closeTo(310.0, 1e-6));
    });

    test('effectiveConfForClass ưu tiên xe/người và lọc chặt đồ vật tĩnh dễ nhầm', () {
      expect(effectiveConfForClass(0, 0.35, 80), closeTo(0.30, 1e-6)); // person
      expect(effectiveConfForClass(3, 0.35, 80), closeTo(0.30, 1e-6)); // motorcycle
      expect(effectiveConfForClass(72, 0.35, 80), closeTo(0.43, 1e-6)); // refrigerator (COCO id 72)
    });

    test('fillTensor tăng sáng gamma khi ảnh thiếu sáng và giữ nguyên khi đủ sáng', () {
      const w = 16, h = 16;
      final darkPx = Uint8List(w * h * 3 ~/ 2);
      darkPx.fillRange(0, w * h, 20); // Y = 20 (tối)
      darkPx.fillRange(w * h, darkPx.length, 128);
      final darkFrame = RawFrame(pixels: darkPx, width: w, height: h, format: FrameFormat.nv21);
      final bufDark = TensorBuffer(size: kImgSz);
      final lb = letterboxParams(w, h);

      fillTensor(frame: darkFrame, lb: lb, buf: bufDark, meanLuma: 20.0);
      final centerIdx = (kImgSz ~/ 2) * kImgSz + (kImgSz ~/ 2);
      expect(bufDark.data[centerIdx], greaterThan(20.0 / 255.0));
      expect(bufDark.data[centerIdx], lessThanOrEqualTo(1.0));

      final dayPx = Uint8List(w * h * 3 ~/ 2);
      dayPx.fillRange(0, w * h, 120); // Y = 120 (đủ sáng)
      dayPx.fillRange(w * h, dayPx.length, 128);
      final dayFrame = RawFrame(pixels: dayPx, width: w, height: h, format: FrameFormat.nv21);
      final bufDay = TensorBuffer(size: kImgSz);
      fillTensor(frame: dayFrame, lb: lb, buf: bufDay, meanLuma: 120.0);
      expect(bufDay.data[centerIdx], closeTo(120.0 / 255.0, 1e-3));
    });
  });
}
