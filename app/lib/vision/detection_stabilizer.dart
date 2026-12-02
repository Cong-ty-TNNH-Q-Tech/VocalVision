/// Bộ lọc ổn định nhận diện: Cross-Class NMS chọn lọc, ngưỡng tin cậy theo
/// nhóm lớp, kiểm tra tính hợp lý vật lý, khớp track kể cả khi xe đi nhanh
/// và làm mượt tọa độ hộp bằng EMA để ước lượng khoảng cách & tốc độ chính xác.
library;

import 'dart:math' as math;

import '../engine/classes_generated.dart';
import '../engine/classes_o365.dart';
import '../engine/classes_vn_street.dart';
import '../engine/detection.dart';
import '../engine/geometry.dart';

String? _classKeyFor(int cocoId, int numClasses) {
  final list = numClasses == 86
      ? kVnStreetRegistry
      : (numClasses == 365 ? kObjects365Registry : kClassRegistry);
  if (cocoId >= 0 && cocoId < list.length && list[cocoId].cocoId == cocoId) {
    return list[cocoId].key;
  }
  for (final s in list) {
    if (s.cocoId == cocoId) return s.key;
  }
  return null;
}

const Set<String> _kVehicleAndCarryKeys = {
  'motorcycle',
  'bicycle',
  'car',
  'bus',
  'truck',
  'train',
  'scooter',
  'tricycle',
  'van',
  'suv',
  'pickup_truck',
  'rickshaw',
  'ambulance',
  'fire_truck',
  'stroller',
  'wheelchair',
  'backpack',
  'handbag',
  'suitcase',
  'dog',
  'stairs',
  'pothole',
  'utility_pole',
  'traffic_cone',
  'barrier',
  'glass_door',
};

const Set<String> _kHighPriorityTrafficKeys = {
  'person',
  'motorcycle',
  'bicycle',
  'car',
  'bus',
  'truck',
  'train',
  'scooter',
  'tricycle',
  'van',
  'suv',
  'pickup_truck',
  'rickshaw',
  'ambulance',
  'fire_truck',
  'stroller',
  'wheelchair',
  'traffic_light',
  'stop_sign',
  'dog',
  'stairs',
  'pothole',
  'utility_pole',
  'traffic_cone',
  'barrier',
  'glass_door',
};

const Set<String> _kStaticIndoorNoisyKeys = {
  'refrigerator',
  'bed',
  'couch',
  'potted_plant',
  'tv',
  'microwave',
  'oven',
  'dining_table',
  'toilet',
};

/// Cross-Class NMS chọn lọc:
/// Không cho phép hộp `person` triệt tiêu hộp phương tiện (`motorcycle`, `bicycle`,
/// `car`...) khi người ngồi trên xe có vùng chồng lấn cao — tránh báo nhầm
/// "Người phía trước" thay vì "Xe máy đang tới rất nhanh".
bool shouldSuppressCrossClassPair(int clsA, int clsB, int numClasses) {
  if (clsA == clsB) return true;
  final keyA = _classKeyFor(clsA, numClasses);
  final keyB = _classKeyFor(clsB, numClasses);
  if (keyA == 'person' && keyB != null && _kVehicleAndCarryKeys.contains(keyB)) {
    return false;
  }
  if (keyB == 'person' && keyA != null && _kVehicleAndCarryKeys.contains(keyA)) {
    return false;
  }
  return true;
}

/// Ngưỡng tin cậy thích ứng theo nhóm lớp dựa trên `baseConf`:
///  * Người / xe di chuyển & đèn giao thông: hạ nhẹ `-0.05` để không sót xe máy/ô tô ở xa.
///  * Đồ vật tĩnh dễ nhầm trong nhà (`tủ lạnh`, `giường`, `chậu cây`...): nâng `+0.08` để giảm báo giả.
double effectiveConfForClass(int cocoId, double baseConf, int numClasses) {
  final key = _classKeyFor(cocoId, numClasses);
  if (key != null && _kHighPriorityTrafficKeys.contains(key)) {
    return (baseConf - 0.05).clamp(0.22, 0.85);
  }
  if (key != null && _kStaticIndoorNoisyKeys.contains(key)) {
    return (baseConf + 0.08).clamp(0.25, 0.90);
  }
  return baseConf;
}

/// Kiểm tra tính hợp lý vật lý của kích thước vật thể so với khung hình.
bool isPhysicallyPlausible(RawDetection det, int imgW, int imgH, int numClasses) {
  final hRatio = det.box.h / imgH;
  final areaRatio = (det.box.w * det.box.h) / (imgW * imgH);
  final key = _classKeyFor(det.cocoId, numClasses);
  if (key == 'refrigerator' && (hRatio < 0.20 || areaRatio < 0.04)) {
    return false;
  }
  if (key == 'bed' && areaRatio < 0.06) {
    return false;
  }
  if (key == 'potted_plant' && det.box.w > det.box.h * 2.5 && areaRatio < 0.03) {
    return false;
  }
  return true;
}

class TemporalTrackState {
  TemporalTrackState({
    required this.id,
    required this.cocoId,
    required this.box,
    required this.firstSeenMs,
    required this.lastSeenMs,
    this.consecutiveFrames = 1,
  });

  final int id;
  final int cocoId;
  Box box;
  final int firstSeenMs;
  int lastSeenMs;
  int consecutiveFrames;
}

/// Bộ lọc ổn định theo thời gian (Multi-Frame Voting + Center-Distance + EMA).
class DetectionStabilizer {
  DetectionStabilizer({
    this.minConfirmedFrames = 2,
    this.instantConfidence = 0.50,
    this.matchIou = 0.25,
    this.maxAgeMs = 1500,
    this.emaAlpha = 0.65,
    this.maxCenterDistNorm = 0.16,
    this.maxCenterMatchGapMs = 700,
  });

  /// Số khung hình liên tiếp cần xuất hiện để xác thực (mặc định 2 khung).
  final int minConfirmedFrames;

  /// Ngưỡng tin cậy cao: thông qua ngay ở khung 1 nhưng vẫn cập nhật track.
  final double instantConfidence;

  final double matchIou;
  final int maxAgeMs;

  /// Hệ số làm mượt hộp EMA (`0..1`): cao hơn = bám nhanh hơn, thấp hơn = mượt hơn.
  final double emaAlpha;

  /// Ngưỡng khoảng cách tâm chuẩn hóa theo đường chéo khung hình cho fallback khi xe đi nhanh.
  final double maxCenterDistNorm;
  final int maxCenterMatchGapMs;

  final List<TemporalTrackState> _tracks = [];
  int _nextTrackId = 1;

  List<RawDetection> filter(
    List<RawDetection> detections,
    int imgW,
    int imgH,
    int tMs,
    int numClasses, {
    double baseConf = 0.0,
  }) {
    // 1. Lọc ngưỡng theo nhóm lớp + tính hợp lý vật lý
    final plausible = <RawDetection>[
      for (final d in detections)
        if ((baseConf <= 0 || d.conf >= effectiveConfForClass(d.cocoId, baseConf, numClasses)) &&
            isPhysicallyPlausible(d, imgW, imgH, numClasses))
          d,
    ];

    // 2. Làm sạch các track quá hạn
    _tracks.removeWhere((tr) => (tMs - tr.lastSeenMs) > maxAgeMs);

    final diag = math.sqrt((imgW * imgW + imgH * imgH).toDouble());
    final confirmed = <RawDetection>[];
    final matchedTracks = <TemporalTrackState>{};

    for (final det in plausible) {
      // 3a. Ưu tiên khớp theo IoU trong cùng lớp
      TemporalTrackState? bestTrack;
      double bestScore = 0.0;
      for (final tr in _tracks) {
        if (tr.cocoId == det.cocoId && !matchedTracks.contains(tr)) {
          final score = tr.box.iou(det.box);
          if (score >= matchIou && score > bestScore) {
            bestScore = score;
            bestTrack = tr;
          }
        }
      }

      // 3b. Fallback theo khoảng cách tâm cho xe/vật đi nhanh khiến IoU < matchIou
      if (bestTrack == null && diag > 0) {
        var bestDist = double.infinity;
        for (final tr in _tracks) {
          if (tr.cocoId != det.cocoId || matchedTracks.contains(tr)) continue;
          if (tMs - tr.lastSeenMs > maxCenterMatchGapMs) continue;
          final maxH = math.max(tr.box.h, det.box.h);
          final minH = math.min(tr.box.h, det.box.h);
          if (maxH <= 0 || minH / maxH < 0.55) continue;
          final dx = tr.box.cx - det.box.cx;
          final dy = 0.5 * (tr.box.y1 + tr.box.y2) - 0.5 * (det.box.y1 + det.box.y2);
          final distNorm = math.sqrt(dx * dx + dy * dy) / diag;
          if (distNorm <= maxCenterDistNorm && distNorm < bestDist) {
            bestDist = distNorm;
            bestTrack = tr;
          }
        }
      }

      if (bestTrack != null) {
        matchedTracks.add(bestTrack);
        bestTrack.lastSeenMs = tMs;
        bestTrack.consecutiveFrames += 1;
        // Làm mượt tọa độ hộp EMA để ổn định chiều cao -> ước lượng mét/tốc độ ít rung
        final a = emaAlpha;
        final inv = 1.0 - a;
        bestTrack.box = Box(
          a * det.box.x1 + inv * bestTrack.box.x1,
          a * det.box.y1 + inv * bestTrack.box.y1,
          a * det.box.x2 + inv * bestTrack.box.x2,
          a * det.box.y2 + inv * bestTrack.box.y2,
        );
        if (det.conf >= instantConfidence || bestTrack.consecutiveFrames >= minConfirmedFrames) {
          confirmed.add(
            RawDetection(
              trackId: bestTrack.id,
              cocoId: det.cocoId,
              conf: det.conf,
              box: bestTrack.box,
            ),
          );
        }
      } else {
        // Khung 1: nếu đã đạt instantConfidence thì tạo sẵn track đã xác nhận
        // để khung 2 dù sụt nhẹ conf vẫn không bị rớt mất dấu.
        final isInstant = det.conf >= instantConfidence;
        final tr = TemporalTrackState(
          id: _nextTrackId++,
          cocoId: det.cocoId,
          box: det.box,
          firstSeenMs: tMs,
          lastSeenMs: tMs,
          consecutiveFrames: isInstant ? minConfirmedFrames : 1,
        );
        _tracks.add(tr);
        matchedTracks.add(tr);
        if (isInstant) {
          confirmed.add(
            RawDetection(
              trackId: tr.id,
              cocoId: det.cocoId,
              conf: det.conf,
              box: det.box,
            ),
          );
        }
      }
    }

    return confirmed;
  }

  void reset() {
    _tracks.clear();
    _nextTrackId = 1;
  }
}
