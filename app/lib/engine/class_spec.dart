/// Danh mục lớp đối tượng phục vụ cảnh báo cho người khiếm thị.
///
/// Bảng lớp được **sinh tự động** từ registry Python (xem
/// `classes_generated.dart`). Oracle Python đã được gỡ khỏi cây làm việc vì app
/// chạy độc lập; muốn thêm/bớt lớp thì sửa trực tiếp `allSpecs()` trong Dart rồi
/// chạy `flutter test` - fixture `test/fixtures/classes.jsonl.gz` sẽ đỏ nếu bảng
/// mới lệch với hành vi đã kiểm chứng. Khôi phục oracle khi cần đối chiếu lại:
/// `git checkout oracle-last -- ../backend` (xem `docs/PROGRESS.md`).
library;

import 'classes_generated.dart';
import 'classes_o365.dart';
import 'classes_vn_street.dart';

/// Nhóm hành vi của vật - quyết định có tính TTC và có bật mặc định hay không.
/// `moving` là tên khác của "dynamic" vì `dynamic` là từ khoá của Dart.
enum MotionGroup {
  moving,
  stationary,
  ignored;

  static MotionGroup parse(String s) => switch (s) {
    'dynamic' => MotionGroup.moving,
    'static' => MotionGroup.stationary,
    _ => MotionGroup.ignored,
  };

  /// Giá trị dùng trong JSON fixture - trùng tên với Python để không dịch nhầm.
  String get wire => switch (this) {
    MotionGroup.moving => 'dynamic',
    MotionGroup.stationary => 'static',
    MotionGroup.ignored => 'ignore',
  };
}

/// Một lớp: tên đọc bằng TTS, chiều cao vật lý chuẩn, trọng số nguy hiểm, ngưỡng.
class ClassSpec {
  const ClassSpec({
    required this.cocoId,
    required this.key,
    required this.vi,
    required this.en,
    required this.heightM,
    required this.danger,
    required this.group,
    required this.minConf,
    required this.enabled,
    required this.lowObstacle,
    required this.overhead,
  });

  final int cocoId;
  final String key;

  /// Tên tiếng Việt để đọc - nguồn câu cảnh báo.
  final String vi;
  final String en;

  /// Chiều cao vật lý (mét) để ước lượng khoảng cách bằng camera đơn mắt.
  final double heightM;

  /// 0..1 - trọng số nguy hiểm trong công thức rủi ro.
  final double danger;
  final MotionGroup group;
  final double minConf;
  final bool enabled;

  /// Vật thấp dễ vấp: cảnh báo cả khi không ở giữa khung hình.
  final bool lowObstacle;

  /// Vật cản tầm ngực/trên đầu (cửa kính, biển treo, tivi treo tường).
  final bool overhead;
}

/// Dải khoảng cách (mét) - quyết định từ vựng cảnh báo.
const double bandNearM = 1.5;
const double bandMidM = 3.0;
const double bandFarM = 6.0;

/// Không bao giờ cảnh báo xa hơn ngưỡng này.
const double maxRangeM = 6.0;

/// Bỏ detection nhỏ hơn ngưỡng này (tỉ lệ chiều cao khung hình) - lọc nhiễu xa vô ích.
const double minBoxHRatio = 0.02;

/// Bộ dữ liệu nhận diện: COCO 80 lớp, Objects365 365 lớp hoặc Đường phố VN 86 lớp.
enum DetectionDataset {
  coco,
  objects365,
  vnStreet,
}

DetectionDataset _activeDataset = DetectionDataset.coco;

DetectionDataset get activeDataset => _activeDataset;

void setActiveDataset(DetectionDataset dataset) {
  if (_activeDataset == dataset) return;
  _activeDataset = dataset;
  _cachedActiveRegistry = null;
  _cachedActiveMap = null;
}

List<ClassSpec>? _cachedActiveRegistry;
Map<int, ClassSpec>? _cachedActiveMap;

List<ClassSpec> get activeRegistry {
  return _cachedActiveRegistry ??= switch (_activeDataset) {
    DetectionDataset.coco => kClassRegistry,
    DetectionDataset.objects365 => kObjects365Registry,
    DetectionDataset.vnStreet => kVnStreetRegistry,
  };
}

Map<int, ClassSpec> get _registry => _cachedActiveMap ??= {
  for (final s in activeRegistry)
    if (s.cocoId >= 0) s.cocoId: s,
};

/// Spec của một id; dùng spec chung cho id không biết.
ClassSpec getSpec(int cocoId) => _registry[cocoId] ?? unknownSpec;

ClassSpec? getSpecByKey(String key) {
  for (final s in activeRegistry) {
    if (s.key == key) return s;
  }
  return null;
}

/// Toàn bộ registry hiện tại theo thứ tự cocoId (kèm spec dự phòng ở cuối).
List<ClassSpec> allSpecs() => activeRegistry;

/// Các lớp thực sự được cảnh báo - nguồn duy nhất cho mặc định bật/tắt.
List<ClassSpec> enabledSpecs() => [
  for (final s in activeRegistry)
    if (s.cocoId >= 0 && s.enabled && s.group != MotionGroup.ignored) s,
];

List<String> defaultEnabledKeys() => [for (final s in enabledSpecs()) s.key];
