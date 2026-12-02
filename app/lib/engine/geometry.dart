/// Hình học camera đơn mắt: ước lượng khoảng cách, chia dải và chia vùng hướng.
///
/// Port trung thực từ `vision/geometry.py` của oracle Python; hành vi được kiểm
/// chứng bằng fixture `test/fixtures/geometry.jsonl.gz` (test/oracle_test.dart).
///
/// Không cố đo mét chính xác. Mục tiêu là trả về **dải khoảng cách**
/// (GẦN / VỪA / XA) kèm độ tin cậy, đủ để câu cảnh báo ngắn và an toàn.
library;

import 'dart:math' as math;

import 'class_spec.dart';
import 'round.dart';

enum Band {
  near, // < 1.5 m  - trong tầm phản ứng
  mid, // 1.5-3 m  - vùng cảnh báo chính
  far, // 3-6 m    - chỉ INFO / truy vấn
  ignore;

  static Band parse(String s) => switch (s) {
    'near' => Band.near,
    'mid' => Band.mid,
    'far' => Band.far,
    _ => Band.ignore,
  };
}

enum Zone {
  left,
  center,
  right;

  static Zone parse(String s) => switch (s) {
    'left' => Zone.left,
    'right' => Zone.right,
    _ => Zone.center,
  };
}

enum Method {
  height,
  ground,
  fused,
  none;

  static Method parse(String s) => Method.values.firstWhere(
    (m) => m.name == s,
    orElse: () => Method.none,
  );
}

/// Hình chữ nhật trong hệ pixel gốc của ảnh đã giải mã.
class Box {
  const Box(this.x1, this.y1, this.x2, this.y2);

  final double x1;
  final double y1;
  final double x2;
  final double y2;

  double get w => math.max(0.0, x2 - x1);
  double get h => math.max(0.0, y2 - y1);
  double get cx => (x1 + x2) / 2.0;
  double get bottom => y2;
  double get top => y1;

  /// (x, y, w, h) theo tỉ lệ 0..1, phục vụ vẽ đè lên preview.
  List<double> normalized(int imgW, int imgH) {
    if (imgW <= 0 || imgH <= 0) return const [0, 0, 0, 0];
    return [x1 / imgW, y1 / imgH, w / imgW, h / imgH];
  }

  /// Tính chỉ số Intersection over Union (IoU) giữa 2 bounding box.
  double iou(Box other) {
    final ix1 = math.max(x1, other.x1);
    final iy1 = math.max(y1, other.y1);
    final ix2 = math.min(x2, other.x2);
    final iy2 = math.min(y2, other.y2);
    final iw = math.max(0.0, ix2 - ix1);
    final ih = math.max(0.0, iy2 - iy1);
    final inter = iw * ih;
    if (inter <= 0.0) return 0.0;
    final union = w * h + other.w * other.h - inter;
    if (union <= 0.0) return 0.0;
    return inter / union;
  }
}

/// Thông số máy ảnh đơn giản hoá, hiệu chỉnh được từ phía người dùng.
class CameraModel {
  const CameraModel({
    this.hfovDeg = 70.0,
    this.pitchDeg = 15.0, // dương = chúi xuống dưới
    this.heightM = 1.30, // độ cao camera so với mặt đất
    this.fPx, // tiêu chuẩn hiệu chuẩn sẵn (theo chiều cao ảnh); ưu tiên hơn hfov
    this.aspect = 4.0 / 3.0,
  });

  final double hfovDeg;
  final double pitchDeg;
  final double heightM;
  final double? fPx;
  final double aspect;

  /// Tiêu cự theo trục đứng, tính bằng pixel.
  double fy(int imgH) {
    final f = fPx;
    if (f != null && f != 0.0) return f;
    return (imgH * aspect) / 2.0 / math.tan(radians(hfovDeg) / 2.0);
  }

  double cy(int imgH) => imgH / 2.0;
}

class DistanceEstimate {
  const DistanceEstimate(this.meters, this.band, this.method, this.confidence);

  final double meters;
  final Band band;
  final Method method;

  /// 0..1 - thấp nghĩa là hai phương pháp mâu thuẫn, câu nói sẽ bớt khẳng định.
  final double confidence;
}

double _clamp(num v, num lo, num hi) => math.max(lo, math.min(hi, v)).toDouble();

/// dart:math không có radians; nhân trực tiếp với pi/180 để giống
/// `math.radians` của Python từng bit (Python cũng dùng hằng số này).
const double _degToRad = math.pi / 180.0;

double radians(double deg) => deg * _degToRad;

Band bandOf(double meters) {
  if (meters <= 0 || meters.isNaN || meters.isInfinite) return Band.ignore;
  if (meters < bandNearM) return Band.near;
  if (meters < bandMidM) return Band.mid;
  if (meters <= bandFarM) return Band.far;
  return Band.ignore;
}

/// Chia ba phần theo chiều ngang.
///
/// Với lớp nguy hiểm cao (>= 0.8), vùng CENTER được mở rộng ra 50% giữa ảnh
/// để tránh nói sai trái/phải cho vật rất cần cảnh báo.
Zone zoneOf(Box box, int imgW, double danger) {
  if (imgW <= 0) return Zone.center;
  final r = box.cx / imgW;
  final double lo;
  final double hi;
  if (danger >= 0.8) {
    lo = 0.25;
    hi = 0.75;
  } else {
    lo = 1.0 / 3.0;
    hi = 2.0 / 3.0;
  }
  if (r < lo) return Zone.left;
  if (r > hi) return Zone.right;
  return Zone.center;
}

/// D = f_y * H_vật / h_box. Trả về null nếu bbox quá nhỏ hoặc khoảng cách vô lý.
double? distanceByHeight(Box box, ClassSpec spec, CameraModel cam, int imgH) {
  if (box.h <= 2.0 || imgH <= 0) return null;
  final d = cam.fy(imgH) * spec.heightM / box.h;
  if (d <= 0.05 || d > 20.0) return null;
  return d;
}

/// Giao tia qua đáy bbox với mặt phẳng đất.
///
/// Chỉ hợp lệ khi vật thực sự chạm đất trong khung hình và camera chúi xuống.
double? distanceByGround(Box box, CameraModel cam, int imgH) {
  final pitch = radians(cam.pitchDeg);
  final fy = cam.fy(imgH);
  final alpha = math.atan((box.bottom - cam.cy(imgH)) / fy);
  final belowHorizon = pitch + alpha;
  if (belowHorizon <= radians(2.0)) {
    // vật nằm trên/gần đường chân trời -> khoảng cách vô nghĩa
    return null;
  }
  final d = cam.heightM / math.tan(belowHorizon);
  if (d <= 0.05 || d > 20.0) return null;
  return d;
}

/// Hợp nhất hai phương pháp thành một ước lượng khoảng cách.
DistanceEstimate estimateDistance(
  Box box,
  ClassSpec spec,
  CameraModel cam,
  int imgW,
  int imgH, {
  double minBoxHRatioOverride = 0.0,
  bool legacyGroundOnly = false,
}) {
  if (imgH <= 0) {
    return const DistanceEstimate(0.0, Band.ignore, Method.none, 0.0);
  }
  if (minBoxHRatioOverride > 0 &&
      box.h < minBoxHRatioOverride * imgH) {
    return const DistanceEstimate(0.0, Band.ignore, Method.none, 0.0);
  }

  final dH = distanceByHeight(box, spec, cam, imgH);
  // Vật thấp (<= 1.7m) thì đáy bbox gần đất -> ground đáng tin hơn.
  // Với vật cao (> 1.7m như xe buýt 2.8m, xe tải 2.4m): nới điều kiện ground
  // khi đáy box nằm ở nửa dưới / gần mặt đất trong khung hình để kích hoạt fail-safe.
  // Vật thấp (<= 1.7m): đáy box gần đất -> ground đáng tin cậy.
  // Với vật cao (> 1.7m như xe buýt 2.8m, xe tải 2.4m): khi đáy box bị cắt ở mép dưới
  // khung hình (box.bottom >= 0.95 * imgH), vật đang ở rất gần camera, cần nới điều kiện
  // để ground estimate tính ra khoảng cách sát đất và kích hoạt fail-safe dải gần hơn.
  final canGround = legacyGroundOnly
      ? spec.heightM <= 1.7
      : (spec.heightM <= 1.7 || box.bottom >= 0.95 * imgH);
  final dG = canGround ? distanceByGround(box, cam, imgH) : null;

  if (dH == null && dG == null) {
    return const DistanceEstimate(0.0, Band.ignore, Method.none, 0.0);
  }
  if (dH == null) return _finish(dG!, Method.ground, 0.6);
  if (dG == null) return _finish(dH, Method.height, 0.7);

  final wG = spec.heightM <= 1.0 ? 0.65 : 0.45;
  var fused = wG * dG + (1.0 - wG) * dH;
  final bandH = bandOf(dH);
  final bandG = bandOf(dG);
  var confidence = bandH == bandG ? 0.85 : 0.55;
  if (bandH != bandG) {
    // thiên về an toàn: khi mâu thuẫn, chọn dải gần hơn
    if (_bandOrder(bandH) <= _bandOrder(bandG)) {
      fused = math.min(fused, dH);
    } else {
      fused = math.min(fused, dG);
    }
    confidence = 0.5;
  }
  return _finish(fused, Method.fused, confidence);
}

int _bandOrder(Band b) => switch (b) {
  Band.near => 0,
  Band.mid => 1,
  Band.far => 2,
  Band.ignore => 3,
};

DistanceEstimate _finish(double meters, Method method, double confidence) {
  final m = _clamp(meters, 0.2, maxRangeM + 0.5);
  final band = bandOf(m);
  if (band == Band.ignore && m > maxRangeM) {
    // vượt tầm: giữ khoảng cách thật để log, nhưng gắn cờ BỎ QUA
    return DistanceEstimate(m, Band.ignore, method, confidence);
  }
  return DistanceEstimate(
    m,
    band,
    method,
    round2(_clamp(confidence, 0.0, 1.0)),
  );
}

/// Đỉnh bbox nằm cao hơn đường chân trời dự kiến -> vật cản tầm ngực/trên đầu.
bool isOverhead(Box box, CameraModel cam, int imgH, {double margin = 0.06}) {
  final horizon =
      cam.cy(imgH) - cam.fy(imgH) * math.tan(radians(cam.pitchDeg));
  return box.top < horizon + margin * imgH;
}

/// Hợp nhất khoảng cách hình học [est] với ước lượng từ bản đồ độ sâu [depthMeters].
///
/// Chỉ gọi khi đã có giá trị độ sâu hợp lệ (>= 0.2m), giữ nguyên hoàn toàn hành
/// vi cũ của `estimateDistance` khi không bật Depth.
DistanceEstimate fuseWithDepth(DistanceEstimate est, double depthMeters) {
  if (!depthMeters.isFinite || depthMeters < 0.2 || depthMeters > maxRangeM + 0.5) {
    return est;
  }
  if (est.method == Method.none || est.meters <= 0.0) {
    return _finish(depthMeters, Method.fused, 0.72);
  }
  final blended = 0.55 * depthMeters + 0.45 * est.meters;
  final bandD = bandOf(depthMeters);
  if (bandD != est.band) {
    // Thiên về an toàn khi 2 ước lượng lệch dải: kéo về giá trị gần hơn.
    final closer = math.min(depthMeters, est.meters);
    final safe = math.min(blended, 0.45 * closer + 0.55 * blended);
    return _finish(safe, Method.fused, 0.72);
  }
  return _finish(blended, Method.fused, 0.90);
}
