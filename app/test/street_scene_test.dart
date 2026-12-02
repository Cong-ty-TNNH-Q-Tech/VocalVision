/// Test cảnh phố: màu đèn giao thông, vạch qua đường, câu cảnh báo theo hướng đi.
///
/// Dùng ảnh tổng hợp (RGBA tự vẽ) nên chạy được ở mọi máy, không cần camera hay
/// model. Phần kiểm chứng trên ảnh phố thật vẫn phải làm trên máy thật.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vocal_vision/engine/alert_engine.dart';
import 'package:vocal_vision/engine/class_spec.dart';
import 'package:vocal_vision/engine/detection.dart';
import 'package:vocal_vision/engine/geometry.dart';
import 'package:vocal_vision/engine/phrasing.dart';
import 'package:vocal_vision/engine/risk.dart';
import 'package:vocal_vision/tts/vieneu_composer.dart';
import 'package:vocal_vision/vision/preprocess.dart';
import 'package:vocal_vision/vision/street_scene.dart';

/// Ảnh RGBA [w]x[h]; [paint] trả (r,g,b) cho từng điểm.
RawFrame synth(int w, int h, (int, int, int) Function(int x, int y) paint) {
  final px = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final c = paint(x, y);
      final i = (y * w + x) * 4;
      px[i] = c.$1;
      px[i + 1] = c.$2;
      px[i + 2] = c.$3;
      px[i + 3] = 255;
    }
  }
  return RawFrame(pixels: px, width: w, height: h, format: FrameFormat.rgba8888);
}

/// Thân đèn tối với một đèn tròn sáng [lamp] ở vị trí trên/giữa/dưới.
RawFrame lightFrame((int, int, int) lamp, {int slot = 0}) {
  const w = 120;
  const h = 240;
  final cy = [50, 120, 190][slot];
  return synth(w, h, (x, y) {
    final dx = x - 60;
    final dy = y - cy;
    if (dx * dx + dy * dy <= 28 * 28) return lamp;
    return (25, 25, 28);
  });
}

const Box lightBox = Box(0, 0, 120, 240);

void main() {
  group('màu đèn giao thông', () {
    test('đỏ, vàng, xanh nhận đúng ở mọi vị trí đèn', () {
      for (final slot in [0, 1, 2]) {
        expect(classifyTrafficLight(lightFrame((255, 40, 30), slot: slot), lightBox),
            TrafficLightColor.red);
        expect(classifyTrafficLight(lightFrame((255, 190, 20), slot: slot), lightBox),
            TrafficLightColor.yellow);
        expect(classifyTrafficLight(lightFrame((30, 230, 120), slot: slot), lightBox),
            TrafficLightColor.green);
      }
    });

    test('đèn tắt hoặc ảnh xám trả null, không đoán bừa', () {
      expect(classifyTrafficLight(synth(120, 240, (x, y) => (40, 40, 40)), lightBox), isNull);
      expect(classifyTrafficLight(synth(120, 240, (x, y) => (200, 200, 200)), lightBox), isNull);
    });

    test('hộp quá nhỏ hoặc khung hỏng không ném lỗi', () {
      expect(classifyTrafficLight(lightFrame((255, 40, 30)), const Box(0, 0, 2, 4)), isNull);
      final broken = RawFrame(
        pixels: Uint8List(10),
        width: 120,
        height: 240,
        format: FrameFormat.rgba8888,
      );
      expect(classifyTrafficLight(broken, lightBox), isNull);
    });
  });

  group('vạch qua đường', () {
    test('các dải sáng tối nằm ngang ở nửa dưới được nhận ra', () {
      final f = synth(160, 240, (x, y) {
        if (y < 120) return (120, 160, 220); // trời
        return ((y ~/ 12) % 2 == 0) ? (235, 235, 235) : (45, 45, 48);
      });
      expect(looksLikeCrosswalk(f), isTrue);
    });

    test('mặt đường trơn, bầu trời, hay một vạch đơn lẻ thì không', () {
      expect(looksLikeCrosswalk(synth(160, 240, (x, y) => (90, 90, 95))), isFalse);
      expect(
        looksLikeCrosswalk(synth(160, 240, (x, y) => (y > 160 && y < 180) ? (240, 240, 240) : (60, 60, 60))),
        isFalse,
      );
    });

    test('dải kẻ DỌC (hàng rào, không phải vạch) không bị nhận nhầm', () {
      final f = synth(160, 240, (x, y) => ((x ~/ 10) % 2 == 0) ? (235, 235, 235) : (45, 45, 48));
      expect(looksLikeCrosswalk(f), isFalse);
    });
  });

  group('StreetSceneTracker', () {
    RawDetection tl() => const RawDetection(
      trackId: null,
      cocoId: kCocoTrafficLight,
      conf: 0.8,
      box: Box(0, 0, 120, 240),
    );

    test('chỉ nói khi màu ổn định qua nhiều khung, và nói lại khi đổi màu', () {
      final t = StreetSceneTracker();
      final red = lightFrame((255, 40, 30));
      final green = lightFrame((30, 230, 120));

      // khung 1: chưa đủ phiếu
      expect(t.update(frame: red, detections: [tl()], tMs: 0), isEmpty);
      // khung 2: đủ 2 phiếu đỏ
      final a = t.update(frame: red, detections: [tl()], tMs: 300);
      expect(a.single.text, kRedLightVi);
      expect(a.single.kind, kindStreet);
      // vẫn đỏ: im lặng (chưa tới nhịp nhắc lại)
      expect(t.update(frame: red, detections: [tl()], tMs: 600), isEmpty);
      // đổi sang xanh: cần 2 phiếu xanh
      expect(t.update(frame: green, detections: [tl()], tMs: 900), isEmpty);
      final b = t.update(frame: green, detections: [tl()], tMs: 1200);
      expect(b.single.text, kGreenLightVi);
    });

    test('đèn xanh không bao giờ khẳng định được phép qua đường', () {
      expect(kGreenLightVi, contains('nghe xe'));
      expect(kGreenLightEn.toLowerCase(), contains('listen'));
    });

    test('nhắc lại sau repeatLightMs, và báo lại như mới khi đèn biến mất rồi hiện lại', () {
      final t = StreetSceneTracker(repeatLightMs: 5000);
      final red = lightFrame((255, 40, 30));
      t.update(frame: red, detections: [tl()], tMs: 0);
      expect(t.update(frame: red, detections: [tl()], tMs: 300), isNotEmpty);
      expect(t.update(frame: red, detections: [tl()], tMs: 2000), isEmpty);
      expect(t.update(frame: red, detections: [tl()], tMs: 6000), isNotEmpty);

      final empty = synth(120, 240, (x, y) => (60, 60, 60));
      expect(t.update(frame: empty, detections: const [], tMs: 7000), isEmpty);
      expect(t.update(frame: empty, detections: const [], tMs: 11000), isEmpty);
      t.update(frame: red, detections: [tl()], tMs: 11300);
      expect(t.update(frame: red, detections: [tl()], tMs: 11600), isNotEmpty);
    });

    test('độ chi tiết "tối thiểu" thì im lặng, "tiêu chuẩn" thì nói', () {
      final red = lightFrame((255, 40, 30));
      final minimal = StreetSceneTracker();
      minimal.update(frame: red, detections: [tl()], tMs: 0, minTier: Tier.critical);
      expect(
        minimal.update(frame: red, detections: [tl()], tMs: 300, minTier: Tier.critical),
        isEmpty,
      );
    });

    test('vạch qua đường cần 3 khung liên tiếp và có cooldown', () {
      final zebra = synth(160, 240, (x, y) {
        if (y < 120) return (120, 160, 220);
        return ((y ~/ 12) % 2 == 0) ? (235, 235, 235) : (45, 45, 48);
      });
      final t = StreetSceneTracker();
      expect(t.update(frame: zebra, detections: const [], tMs: 0), isEmpty);
      expect(t.update(frame: zebra, detections: const [], tMs: 300), isEmpty);
      final a = t.update(frame: zebra, detections: const [], tMs: 600);
      expect(a.single.text, kCrosswalkVi);
      expect(a.single.text, contains('Có thể'));
      for (var ms = 900; ms < 15000; ms += 300) {
        expect(t.update(frame: zebra, detections: const [], tMs: ms), isEmpty);
      }
    });

    test('nhận đúng đèn giao thông trong Objects365 và bỏ qua ID 9 không phải đèn', () {
      setActiveDataset(DetectionDataset.objects365);
      addTearDown(() => setActiveDataset(DetectionDataset.coco));

      final tlId = getSpecByKey('traffic_light')!.cocoId;
      expect(tlId, isNot(9));

      final red = lightFrame((255, 40, 30));
      final t = StreetSceneTracker();

      // Detection ID 9 trong Objects365 (glasses/desk) không được nhận nhầm thành đèn
      const wrongId9 = RawDetection(
        trackId: null,
        cocoId: 9,
        conf: 0.9,
        box: Box(0, 0, 120, 240),
      );
      expect(t.update(frame: red, detections: [wrongId9], tMs: 0), isEmpty);
      expect(t.update(frame: red, detections: [wrongId9], tMs: 300), isEmpty);

      // Detection đúng ID traffic_light trong Objects365 -> báo đèn đỏ sau 2 khung
      final o365Tl = RawDetection(
        trackId: null,
        cocoId: tlId,
        conf: 0.85,
        box: const Box(0, 0, 120, 240),
      );
      expect(t.update(frame: red, detections: [o365Tl], tMs: 600), isEmpty);
      final res = t.update(frame: red, detections: [o365Tl], tMs: 900);
      expect(res.single.text, kRedLightVi);
    });
  });

  group('cảnh báo theo hướng đi', () {
    final spec = getSpecByKey('motorcycle')!;

    Subject subj(Zone z, Tier tier, {bool closing = true, bool overhead = false}) =>
        Subject.fromSpec(spec, z, Band.mid, tier, 2.2, closing: closing, overhead: overhead);

    test('mức cẩn thận + đang tiến lại thì nói rõ hướng và chuyển động', () {
      expect(approachText(subj(Zone.left, Tier.warning)), 'Cẩn thận. Xe máy bên trái, đang tới.');
      expect(approachText(subj(Zone.right, Tier.warning)), 'Cẩn thận. Xe máy bên phải, đang tới.');
      expect(approachText(subj(Zone.center, Tier.warning)), 'Cẩn thận. Xe máy phía trước, đang tới.');
      expect(
        approachText(subj(Zone.left, Tier.warning), 'en'),
        'Careful. Motorcycle on your left approaching.',
      );
    });

    test('không áp dụng khi vật không tiến lại, mức khác, hay vật trên cao', () {
      expect(approachText(subj(Zone.left, Tier.warning, closing: false)), isNull);
      expect(approachText(subj(Zone.left, Tier.critical)), isNull);
      expect(approachText(subj(Zone.left, Tier.info)), isNull);
      expect(approachText(subj(Zone.left, Tier.warning, overhead: true)), isNull);
    });

    test('mọi câu đều nằm trong ngân sách lời nói của mọi lớp bật mặc định', () {
      for (final s in enabledSpecs()) {
        for (final z in Zone.values) {
          final t = approachText(Subject.fromSpec(s, z, Band.mid, Tier.warning, 2.0, closing: true));
          if (t != null) expect(withinBudget(t), isTrue, reason: t);
        }
      }
    });

    test('directionalizeAlerts chỉ đổi câu, giữ nguyên khoá, mức và hướng', () {
      const obj = TrackedObject(
        key: 'k1',
        cocoId: 3,
        specKey: 'motorcycle',
        nameVi: 'xe máy',
        zone: Zone.left,
        band: Band.mid,
        tier: Tier.warning,
        meters: 2.2,
        risk: 0.6,
        conf: 0.9,
        closingSpeed: 0.8,
        overhead: false,
        boxNorm: [0.1, 0.2, 0.2, 0.4],
        ageS: 1.0,
      );
      const base = Alert(
        key: 'k1',
        kind: kindAlert,
        text: 'Cẩn thận. Xe máy bên trái, cách hai bước.',
        tier: Tier.warning,
        zone: Zone.left,
        band: Band.mid,
        meters: 2.2,
        risk: 0.6,
        preempt: false,
        tMs: 1234,
      );
      final out = directionalizeAlerts([base], [obj]).single;
      expect(out.text, 'Cẩn thận. Xe máy bên trái, đang tới.');
      expect(out.key, base.key);
      expect(out.tier, base.tier);
      expect(out.zone, base.zone);
      expect(out.tMs, base.tMs);

      // vật không tiến lại -> giữ nguyên câu cũ
      const still = TrackedObject(
        key: 'k1',
        cocoId: 3,
        specKey: 'motorcycle',
        nameVi: 'xe máy',
        zone: Zone.left,
        band: Band.mid,
        tier: Tier.warning,
        meters: 2.2,
        risk: 0.6,
        conf: 0.9,
        closingSpeed: 0.0,
        overhead: false,
        boxNorm: [0.1, 0.2, 0.2, 0.4],
        ageS: 1.0,
      );
      expect(directionalizeAlerts([base], [still]).single.text, base.text);
      // không có object tương ứng -> giữ nguyên
      expect(directionalizeAlerts([base], const []).single.text, base.text);
    });
  });

  group('gói giọng VieNeu phủ câu mới', () {
    late VieNeuComposer composer;
    setUpAll(() {
      composer = VieNeuComposer.fromJsonAndBlob(
        File('assets/tts/vieneu_voicepack.json').readAsStringSync(),
        File('assets/tts/vieneu_voicepack.bin').readAsBytesSync(),
      );
    });

    test('câu đèn giao thông và vạch qua đường có sẵn giọng thật', () {
      for (final s in kStreetSentencesVi) {
        final a = composer.trySynthesize(s, speed: 0.85);
        expect(a, isNotNull, reason: 'thiếu câu trong gói giọng: $s');
        expect(a!.seconds, greaterThan(0.8));
      }
    });

    test('câu theo hướng đi ghép được từ mệnh đề cho mọi lớp và hướng', () {
      var n = 0;
      for (final s in enabledSpecs()) {
        for (final z in Zone.values) {
          final t = approachText(Subject.fromSpec(s, z, Band.mid, Tier.warning, 2.0, closing: true));
          if (t == null) continue;
          expect(composer.trySynthesize(t, speed: 0.85), isNotNull, reason: 'không ghép được: $t');
          n++;
        }
      }
      expect(n, greaterThan(50));
    });
  });
}
