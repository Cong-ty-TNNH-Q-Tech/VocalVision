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
      final phone = getSpecByKey('cell_phone');
      expect(phone, isNotNull);
      expect(phone!.cocoId, greaterThanOrEqualTo(0));
      expect(phone.vi, 'điện thoại');
      expect(phone.enabled, isTrue);
      expect(phone.group, MotionGroup.stationary);
      expect(getSpec(phone.cocoId).key, 'cell_phone');

      final mouse = getSpecByKey('mouse');
      expect(mouse, isNotNull);
      expect(mouse!.cocoId, greaterThanOrEqualTo(0));
      expect(mouse.vi, 'con chuột');
      expect(mouse.enabled, isTrue);
      expect(mouse.group, MotionGroup.stationary);
      expect(getSpec(mouse.cocoId).key, 'mouse');
    });

    test('Tủ lạnh và Chậu cây phân biệt rõ ràng không bị nhầm lẫn', () {
      final fridge = getSpecByKey('refrigerator');
      expect(fridge, isNotNull);
      expect(fridge!.vi, 'tủ lạnh');
      expect(fridge.heightM, 1.8);
      expect(fridge.enabled, isTrue);

      final plant = getSpecByKey('potted_plant');
      expect(plant, isNotNull);
      expect(plant!.vi, 'chậu cây');
      expect(plant.heightM, 0.8);
      expect(plant.lowObstacle, isTrue);
      expect(plant.enabled, isTrue);
    });

    test('Các vật dụng bàn làm việc và giao thông phổ biến được hỗ trợ đầy đủ', () {
      expect(getSpecByKey('cup')?.vi, 'cái cốc');
      expect(getSpecByKey('laptop')?.vi, 'laptop');
      expect(getSpecByKey('keyboard')?.vi, 'bàn phím');
      expect(getSpecByKey('key')?.vi, 'chìa khoá');
      expect(getSpecByKey('bottle')?.vi, 'cái chai');
      expect(getSpecByKey('desk')?.vi, 'bàn làm việc');
      expect(getSpecByKey('chair')?.vi, 'cái ghế');
      expect(getSpecByKey('traffic_light')?.vi, 'đèn tín hiệu');
    });

    test('getSpecByKey tìm đúng lớp Objects365', () {
      final s = getSpecByKey('cell_phone');
      expect(s, isNotNull);
      expect(getSpec(s!.cocoId).vi, 'điện thoại');

      final m = getSpecByKey('mouse');
      expect(m, isNotNull);
      expect(getSpec(m!.cocoId).vi, 'con chuột');
    });
  });

  group('Objects365 Postprocess & Decode Tests', () {
    test('decodeYoloEnd2End hỗ trợ 365 lớp và phát hiện chính xác vật thể', () {
      final phoneId = getSpecByKey('cell_phone')!.cocoId;
      final mouseId = getSpecByKey('mouse')!.cocoId;
      const numClasses = 365;
      final tensor = Float32List(2 * 6);

      // Hàng 0: Cell Phone ở giữa
      tensor[0] = 260.0;
      tensor[1] = 220.0;
      tensor[2] = 380.0;
      tensor[3] = 420.0;
      tensor[4] = 0.88;
      tensor[5] = phoneId.toDouble();

      // Hàng 1: Mouse ở bên phải
      tensor[6] = 440.0;
      tensor[7] = 320.0;
      tensor[8] = 520.0;
      tensor[9] = 400.0;
      tensor[10] = 0.82;
      tensor[11] = mouseId.toDouble();

      final lb = letterboxParams(640, 480);
      final dets = decodeYoloEnd2End(
        tensor,
        lb: lb,
        imgW: 640,
        imgH: 480,
        conf: 0.25,
        numClasses: numClasses,
      );

      expect(dets.length, 2);
      expect(dets[0].cocoId, phoneId);
      expect(dets[0].conf, closeTo(0.88, 0.01));
      expect(dets[1].cocoId, mouseId);
      expect(dets[1].conf, closeTo(0.82, 0.01));
    });
  });

  group('Objects365 Phrasing & Engine Integration Tests', () {
    test('Subject tạo từ Objects365 ClassSpec sinh câu cảnh báo tự nhiên', () {
      final phoneSpec = getSpecByKey('cell_phone')!;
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
      final phoneId = getSpecByKey('cell_phone')!.cocoId;
      final settings = GuardSettings(
        language: 'vi',
        verbosity: 'detailed',
        enabledKeys: defaultEnabledKeys(),
      );
      final engine = AlertEngine(settings);

      final lb = letterboxParams(640, 480);
      const numClasses = 365;
      final tensor = Float32List(6);
      tensor[0] = 240.0;
      tensor[1] = 200.0;
      tensor[2] = 400.0;
      tensor[3] = 440.0;
      tensor[4] = 0.90;
      tensor[5] = phoneId.toDouble();

      final dets = decodeYoloEnd2End(
        tensor,
        lb: lb,
        imgW: 640,
        imgH: 480,
        numClasses: numClasses,
      );

      final result = engine.process(dets, 640, 480, tMs: 1000);
      expect(result.objects.isNotEmpty, isTrue);
      expect(result.objects.first.specKey, 'cell_phone');
      expect(result.objects.first.nameVi, 'điện thoại');
    });
  });
}
