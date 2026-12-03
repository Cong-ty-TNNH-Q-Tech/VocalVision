import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vocal_vision/app/settings_store.dart';
import 'package:vocal_vision/engine/alert_engine.dart';
import 'package:vocal_vision/engine/class_spec.dart';
import 'package:vocal_vision/engine/classes_generated.dart';
import 'package:vocal_vision/engine/classes_vn_street.dart';
import 'package:vocal_vision/engine/detection.dart';
import 'package:vocal_vision/engine/geometry.dart';
import 'package:vocal_vision/engine/risk.dart';
import 'package:vocal_vision/engine/settings.dart';
import 'package:vocal_vision/vision/depth_estimator.dart';
import 'package:vocal_vision/vision/detection_stabilizer.dart';
import 'package:vocal_vision/vision/preprocess.dart';

DepthMap _makeSyntheticMap(
  int w,
  int h,
  double Function(double nx, double ny) fn,
) {
  final vals = Float32List(w * h);
  for (var y = 0; y < h; y++) {
    final ny = (y + 0.5) / h;
    for (var x = 0; x < w; x++) {
      final nx = (x + 0.5) / w;
      vals[y * w + x] = fn(nx, ny);
    }
  }
  return DepthMap.fromRaw(w, h, vals);
}

void main() {
  tearDown(() => setActiveDataset(DetectionDataset.coco));

  test('fillDepthTensor chuan hoa ImageNet cho RGBA8888 va NV21 xoay 90 do', () {
    // Anh trang (255,255,255) -> sau chuan hoa R = (1 - 0.485)/0.229 ~ 2.2489
    final rgba = Uint8List(4 * 4 * 4);
    for (var i = 0; i < rgba.length; i += 4) {
      rgba[i] = 255;
      rgba[i + 1] = 128;
      rgba[i + 2] = 0;
      rgba[i + 3] = 255;
    }
    final frameRgba = RawFrame(
      pixels: rgba,
      width: 4,
      height: 4,
      format: FrameFormat.rgba8888,
    );
    final dst = Float32List(3 * 28 * 28);
    fillDepthTensor(frame: frameRgba, dst: dst, size: 28);
    const plane = 28 * 28;
    expect(dst[0], closeTo((1.0 - 0.485) / 0.229, 0.02));
    expect(dst[plane], closeTo((128.0 / 255.0 - 0.456) / 0.224, 0.03));
    expect(dst[2 * plane], closeTo((0.0 - 0.406) / 0.225, 0.02));

    // NV21 4x4: Y=0..255, U=V=128 (xam trung tinh), rotation=90
    final nv21 = Uint8List(4 * 4 * 3 ~/ 2);
    nv21.fillRange(0, 16, 200);
    nv21.fillRange(16, 24, 128);
    final frameNv21 = RawFrame(
      pixels: nv21,
      width: 4,
      height: 4,
      format: FrameFormat.nv21,
      rotation: 90,
    );
    fillDepthTensor(frame: frameNv21, dst: dst, size: 28);
    final gray = 200.0 / 255.0;
    expect(dst[10], closeTo((gray - 0.485) / 0.229, 0.03));
  });

  test('DepthScaleCalibrator + fuseWithDepth + AlertEngine refine khoang cach', () {
    // Khung 640x480: nguoi co chieu cao hop 200px (hinh hoc ~ 2.9m), nhung disparity cao
    final dmap = _makeSyntheticMap(84, 84, (nx, ny) {
      if (nx >= 0.35 && nx <= 0.65 && ny >= 0.2 && ny <= 0.8) {
        return 4.0; // vat foreground
      }
      return 0.5; // nen xa
    });

    final cal = DepthScaleCalibrator();
    final boxPerson = const Box(224, 96, 416, 384); // w=192, h=288
    final det = RawDetection(trackId: 1, cocoId: 0, conf: 0.85, box: boxPerson);
    final attached = cal.attachDepthToDetections(
      dmap,
      [det],
      640,
      480,
      const CameraModel(),
    );
    expect(attached, hasLength(1));
    expect(attached.first.depthMeters, isNotNull);
    expect(attached.first.depthMeters!, inInclusiveRange(0.5, 4.0));

    // Kiem tra fuseWithDepth giua geometry & depth
    const geomNear = DistanceEstimate(2.4, Band.mid, Method.fused, 0.8);
    final fusedClose = fuseWithDepth(geomNear, 1.1);
    expect(fusedClose.method, Method.fused);
    expect(fusedClose.meters, lessThan(2.0));

    // Kiem tra AlertEngine dùng depthMeters khong lam sai mac dinh khi depthMeters = null
    final engWithDepth = AlertEngine(GuardSettings(), clock: () => 100);
    final res = engWithDepth.process(attached, 640, 480, tMs: 100);
    expect(res.objects, hasLength(1));
    expect(res.objects.first.meters, greaterThan(0.2));
  });

  test('analyzeDepthMap phat hien vat can la gan nhung bo qua neu YOLO da che', () {
    // Tuong chan o chinh dien (nx in 0.33..0.67, ny in 0.22..0.72) rat gan (disp=5.0)
    final wallMap = _makeSyntheticMap(84, 84, (nx, ny) {
      if (nx >= 0.30 && nx <= 0.70 && ny >= 0.20 && ny <= 0.75) {
        return 5.0;
      }
      return 0.4;
    });

    final cal = DepthScaleCalibrator(initialScaleK: 3.6);
    final analysis = analyzeDepthMap(wallMap, cal, const [], 640, 480);
    expect(
      analysis.hazards.any((h) => h.type == DepthHazardType.unknownObstacle && h.zone == Zone.center),
      isTrue,
    );

    // Khi YOLO da co hop che phu chinh dien (>= 35% hanh lang), khong bao lap unknownObstacle
    final yoloCoveringCenter = RawDetection(
      trackId: 2,
      cocoId: 0,
      conf: 0.90,
      box: const Box(210, 100, 430, 360),
    );
    final coveredAnalysis = analyzeDepthMap(wallMap, cal, [yoloCoveringCenter], 640, 480);
    expect(
      coveredAnalysis.hazards.any((h) => h.type == DepthHazardType.unknownObstacle && h.zone == Zone.center),
      isFalse,
    );
  });

  test('analyzeDepthMap phat hien bac xuong / ho sau nhung khong bao gia san phang', () {
    // Kich ban 1: Bac tut xuong dot ngot (san gan 3.8, tut xuong 0.4 ngay phia truoc)
    final dropMap = _makeSyntheticMap(84, 84, (nx, ny) {
      if (ny >= 0.80) return 3.8; // san ngay chan
      if (ny >= 0.52) return 0.4; // ho sau / cau thang tut xuong
      return 0.3;
    });
    final cal = DepthScaleCalibrator(initialScaleK: 3.6);
    final dropAnalysis = analyzeDepthMap(dropMap, cal, const [], 640, 480);
    expect(
      dropAnalysis.hazards.any((h) => h.type == DepthHazardType.dropOff),
      isTrue,
    );

    // Kich ban 2: San phang giam deu dan tu gan -> xa (khong phai ho sau)
    final flatFloor = _makeSyntheticMap(84, 84, (nx, ny) {
      return 0.5 + ny * 3.0; // gradient muot tuyen tinh theo chieu doc
    });
    final flatAnalysis = analyzeDepthMap(flatFloor, cal, const [], 640, 480);
    expect(
      flatAnalysis.hazards.any((h) => h.type == DepthHazardType.dropOff),
      isFalse,
    );
  });

  test('DepthHazardTracker xac nhan 2 khung va giu cooldown', () {
    final tracker = DepthHazardTracker();
    const analysis = DepthAnalysis(
      corridorMeters: {Zone.left: 4.0, Zone.center: 1.1, Zone.right: 4.0},
      hazards: [
        DepthHazard(
          type: DepthHazardType.unknownObstacle,
          zone: Zone.center,
          meters: 1.1,
          tier: Tier.critical,
          closeness: 0.90,
          confidence: 0.85,
        ),
      ],
      dropOffScore: 0.0,
      inferenceMs: 120,
    );

    // Khung 1: cho xac nhan
    expect(tracker.update(analysis, 100), isEmpty);
    // Khung 2 trong cua so 1800ms: phat canh bao
    final alerts2 = tracker.update(analysis, 300);
    expect(alerts2, hasLength(1));
    expect(alerts2.first.kind, kindDepth);
    expect(alerts2.first.tier, Tier.critical);
    // Khung 3 ngay sau do: bi chan boi cooldown 2500ms
    expect(tracker.update(analysis, 1600), isEmpty);
    // Sau cooldown (cua so 1800ms van con lien mach tu 1600 -> 2900): duoc phep noi lai
    final alertsAfterCd = tracker.update(analysis, 2900);
    expect(alertsAfterCd, hasLength(1));
  });

  test('kVnStreetRegistry co du 86 lop (COCO 80 + 6 VN) va chong de boi person', () {
    // Khong lam hong kClassRegistry goc
    expect(kClassRegistry.length, 81);

    // kVnStreetRegistry gom 80 COCO (0..79) + 6 VN (80..85) + unknown (-1) = 87 phan tu
    expect(kVnStreetRegistry.length, 87);
    for (var i = 0; i < 80; i++) {
      expect(kVnStreetRegistry[i].cocoId, kClassRegistry[i].cocoId);
      expect(kVnStreetRegistry[i].key, kClassRegistry[i].key);
    }

    setActiveDataset(DetectionDataset.vnStreet);
    expect(getSpec(80).key, 'stairs');
    expect(getSpec(81).key, 'pothole');
    expect(getSpec(82).key, 'utility_pole');
    expect(getSpec(83).key, 'traffic_cone');
    expect(getSpec(84).key, 'barrier');
    expect(getSpec(85).key, 'glass_door');

    // Cross-class NMS chon loc: person (0) khong duoc xoa stairs (80), barrier (84), glass_door (85)
    expect(shouldSuppressCrossClassPair(0, 80, 86), isFalse);
    expect(shouldSuppressCrossClassPair(0, 84, 86), isFalse);
    expect(shouldSuppressCrossClassPair(85, 0, 86), isFalse);
    // Confidence uu tien -0.05 cho vat can VN
    expect(effectiveConfForClass(81, 0.35, 86), closeTo(0.30, 1e-6));
  });

  test('SettingsStore.depthAssist mac dinh tat de toi uu RAM mobile va luu khi bat', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = SettingsStore(prefs);
    expect(store.depthAssist, isFalse);

    await store.setDepthAssist(true);
    expect(store.depthAssist, isTrue);

    await store.setDepthAssist(false);
    expect(store.depthAssist, isFalse);
  });
}
