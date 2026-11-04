import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vocal_vision/engine/alert_engine.dart';
import 'package:vocal_vision/engine/class_spec.dart';
import 'package:vocal_vision/engine/classes_o365.dart';
import 'package:vocal_vision/engine/geometry.dart';
import 'package:vocal_vision/engine/phrasing.dart';
import 'package:vocal_vision/engine/risk.dart';
import 'package:vocal_vision/engine/settings.dart';
import 'package:vocal_vision/vision/postprocess.dart';

void main() {
  setUp(() {
    setActiveDataset(DetectionDataset.objects365);
  });

  tearDown(() {
    setActiveDataset(DetectionDataset.coco);
  });

  group('Objects365 v2 Registry Tests', () {
    test('kObjects365Registry có đủ 365 lớp thực tế + 1 spec dự phòng', () {
      expect(kObjects365Registry.length, 366);
      expect(kObjects365Registry.last.cocoId, -1);
      expect(kObjects365Registry.last.key, 'object');
    });

    test('Điện thoại và Chuột có đúng mã lớp và tên tiếng Việt chuẩn', () {
      final phone = getSpec(61);
      expect(phone.key, 'cell_phone');
      expect(phone.vi, 'điện thoại');
      expect(phone.en, 'Cell Phone');
      expect(phone.enabled, isTrue);
      expect(phone.group, MotionGroup.stationary);

      final mouse = getSpec(115);
      expect(mouse.key, 'mouse');
      expect(mouse.vi, 'con chuột');
      expect(mouse.en, 'Mouse');
      expect(mouse.enabled, isTrue);
      expect(mouse.group, MotionGroup.stationary);
    });

    test('Tủ lạnh và Chậu cây phân biệt rõ ràng không bị nhầm lẫn', () {
      final fridge = getSpec(133);
      expect(fridge.key, 'refrigerator');
      expect(fridge.vi, 'tủ lạnh');
      expect(fridge.heightM, 1.8);

      final plant = getSpec(25);
      expect(plant.key, 'potted_plant');
      expect(plant.vi, 'chậu cây');
      expect(plant.heightM, 0.8);
      expect(plant.lowObstacle, isTrue);
    });

    test('Các vật dụng bàn làm việc phổ biến được hỗ trợ đầy đủ', () {
      expect(getSpec(10).vi, 'cái cốc'); // Cup
      expect(getSpec(73).vi, 'laptop'); // Laptop
      expect(getSpec(106).vi, 'bàn phím'); // Keyboard
      expect(getSpec(251).vi, 'chìa khoá'); // Key
      expect(getSpec(8).vi, 'cái chai'); // Bottle
      expect(getSpec(9).vi, 'bàn làm việc'); // Desk
      expect(getSpec(2).vi, 'cái ghế'); // Chair
    });

    test('getSpecByKey tìm đúng lớp Objects365', () {
      final s = getSpecByKey('cell_phone');
      expect(s, isNotNull);
      expect(s!.cocoId, 61);
      expect(s.vi, 'điện thoại');

      final m = getSpecByKey('mouse');
      expect(m, isNotNull);
      expect(m!.cocoId, 115);
      expect(m.vi, 'con chuột');
    });
  });

  group('Objects365 Postprocess & Decode Tests', () {
    test('decodeYolo hỗ trợ 365 lớp và phát hiện chính xác vật thể', () {
      const anchors = 8400;
      const numClasses = 365;
      final tensor = Float32List((4 + numClasses) * anchors);

      // Giả lập anchor 100: phát hiện Cell Phone (lớp 61) ở chính giữa
      const aPhone = 100;
      tensor[0 * anchors + aPhone] = 320.0; // cx
      tensor[1 * anchors + aPhone] = 320.0; // cy
      tensor[2 * anchors + aPhone] = 120.0; // w
      tensor[3 * anchors + aPhone] = 200.0; // h
      tensor[(4 + 61) * anchors + aPhone] = 0.88; // Điểm lớp 61 = 88%

      // Giả lập anchor 200: phát hiện Mouse (lớp 115) ở bên phải
      const aMouse = 200;
      tensor[0 * anchors + aMouse] = 480.0; // cx
      tensor[1 * anchors + aMouse] = 360.0; // cy
      tensor[2 * anchors + aMouse] = 80.0; // w
      tensor[3 * anchors + aMouse] = 80.0; // h
      tensor[(4 + 115) * anchors + aMouse] = 0.82; // Điểm lớp 115 = 82%

      final lb = letterboxParams(640, 480);
      final dets = decodeYolo(
        tensor,
        lb: lb,
        imgW: 640,
        imgH: 480,
        conf: 0.25,
        anchors: anchors,
        numClasses: numClasses,
      );

      expect(dets.length, 2);
      expect(dets[0].cocoId, 61); // Cell phone
      expect(dets[0].conf, closeTo(0.88, 0.01));
      expect(dets[1].cocoId, 115); // Mouse
      expect(dets[1].conf, closeTo(0.82, 0.01));
    });
  });

  group('Objects365 Phrasing & Engine Integration Tests', () {
    test('Subject tạo từ Objects365 ClassSpec sinh câu cảnh báo tự nhiên', () {
      final phoneSpec = getSpec(61);
      final subj = Subject(
        key: phoneSpec.key,
        nameVi: phoneSpec.vi,
        nameEn: phoneSpec.en,
        zone: Zone.center,
        band: Band.near,
        tier: Tier.warning,
        meters: 1.0,
      );
      final text = alertText(subj, 'vi');
      expect(text.toLowerCase(), contains('điện thoại'));
      expect(text, contains('phía trước'));
    });

    test('AlertEngine xử lý detection Objects365 và sinh cảnh báo chuẩn', () {
      final settings = GuardSettings(
        language: 'vi',
        verbosity: 'detailed',
        enabledKeys: defaultEnabledKeys(),
      );
      final engine = AlertEngine(settings);

      final lb = letterboxParams(640, 480);
      const anchors = 8400;
      const numClasses = 365;
      final tensor = Float32List((4 + numClasses) * anchors);

      // Detection lớp 61 (cell phone)
      const a = 50;
      tensor[0 * anchors + a] = 320.0;
      tensor[1 * anchors + a] = 320.0;
      tensor[2 * anchors + a] = 160.0;
      tensor[3 * anchors + a] = 240.0;
      tensor[(4 + 61) * anchors + a] = 0.90;

      final dets = decodeYolo(
        tensor,
        lb: lb,
        imgW: 640,
        imgH: 480,
        anchors: anchors,
        numClasses: numClasses,
      );

      final result = engine.process(dets, 640, 480, tMs: 1000);
      expect(result.objects.isNotEmpty, isTrue);
      expect(result.objects.first.specKey, 'cell_phone');
      expect(result.objects.first.nameVi, 'điện thoại');
    });
  });
}
