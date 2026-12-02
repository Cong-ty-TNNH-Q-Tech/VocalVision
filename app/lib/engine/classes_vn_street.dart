/// Bảng 86 lớp cho mô hình YOLO26m-VN (80 lớp COCO gốc + 6 vật cản đặc thù
/// đường phố Việt Nam).
///
/// File này tách biệt hoàn toàn với `classes_generated.dart` để không phá vỡ
/// fixture `test/fixtures/classes.jsonl.gz` trong `oracle_test.dart`.
library;

import 'class_spec.dart';
import 'classes_generated.dart';

/// 6 lớp vật cản đặc thù đường phố Việt Nam (ID 80..85).
const List<ClassSpec> kVnExtraSpecs = [
  ClassSpec(
    cocoId: 80,
    key: 'stairs',
    vi: 'cầu thang',
    en: 'stairs',
    heightM: 1.2,
    danger: 0.90,
    group: MotionGroup.stationary,
    minConf: 0.30,
    enabled: true,
    lowObstacle: true,
    overhead: false,
  ),
  ClassSpec(
    cocoId: 81,
    key: 'pothole',
    vi: 'ổ gà',
    en: 'pothole',
    heightM: 0.25,
    danger: 0.92,
    group: MotionGroup.stationary,
    minConf: 0.30,
    enabled: true,
    lowObstacle: true,
    overhead: false,
  ),
  ClassSpec(
    cocoId: 82,
    key: 'utility_pole',
    vi: 'cột điện',
    en: 'utility pole',
    heightM: 2.8,
    danger: 0.85,
    group: MotionGroup.stationary,
    minConf: 0.30,
    enabled: true,
    lowObstacle: false,
    overhead: false,
  ),
  ClassSpec(
    cocoId: 83,
    key: 'traffic_cone',
    vi: 'cọc tiêu',
    en: 'traffic cone',
    heightM: 0.65,
    danger: 0.72,
    group: MotionGroup.stationary,
    minConf: 0.30,
    enabled: true,
    lowObstacle: true,
    overhead: false,
  ),
  ClassSpec(
    cocoId: 84,
    key: 'barrier',
    vi: 'rào chắn',
    en: 'construction barrier',
    heightM: 1.1,
    danger: 0.88,
    group: MotionGroup.stationary,
    minConf: 0.30,
    enabled: true,
    lowObstacle: false,
    overhead: false,
  ),
  ClassSpec(
    cocoId: 85,
    key: 'glass_door',
    vi: 'cửa kính',
    en: 'glass door',
    heightM: 2.0,
    danger: 0.88,
    group: MotionGroup.stationary,
    minConf: 0.30,
    enabled: true,
    lowObstacle: false,
    overhead: true,
  ),
];

/// Toàn bộ 86 lớp (0..79 COCO + 80..85 VN đường phố) kèm `unknownSpec` ở cuối.
final List<ClassSpec> kVnStreetRegistry = List<ClassSpec>.unmodifiable([
  ...kClassRegistry.where((s) => s.cocoId >= 0 && s.cocoId < 80),
  ...kVnExtraSpecs,
  unknownSpec,
]);
