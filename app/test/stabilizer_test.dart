import 'package:flutter_test/flutter_test.dart';
import 'package:vocal_vision/engine/detection.dart';
import 'package:vocal_vision/engine/geometry.dart';
import 'package:vocal_vision/vision/detection_stabilizer.dart';
import 'package:vocal_vision/vision/postprocess.dart';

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
      // Hộp kích thước 50x80 px trên ảnh 640x480 (hRatio = 80/480 = 0.166 < 0.20)
      final tinyFridge = RawDetection(
        trackId: null,
        cocoId: 133, // Refrigerator trong Objects365
        conf: 0.50,
        box: const Box(100, 100, 150, 180),
      );
      expect(isPhysicallyPlausible(tinyFridge, 640, 480, 365), isFalse);

      // Hộp kích thước lớn thật (hRatio = 350/480 = 0.729 >= 0.20)
      final realFridge = RawDetection(
        trackId: null,
        cocoId: 133,
        conf: 0.80,
        box: const Box(100, 50, 300, 400),
      );
      expect(isPhysicallyPlausible(realFridge, 640, 480, 365), isTrue);
    });

    test('Giữ lại vật thể nhỏ thực tế (điện thoại, chìa khoá, chuột)', () {
      final phone = RawDetection(
        trackId: null,
        cocoId: 61,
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
  });
}
