/// Bộ lọc ổn định nhận diện: Kiểm tra tính hợp lý vật lý và xác thực đa khung hình.
///
/// Giúp triệt tiêu hoàn toàn các lỗi:
/// 1. Báo nhầm vật khổng lồ (tủ lạnh, giường, sofa) khi hộp nhận diện quá nhỏ trên bàn.
/// 2. Báo nhầm chớp tắt 1 khung hình (1-frame glitch) do rung lắc tay hoặc chuyển góc camera.
library;

import '../engine/detection.dart';
import '../engine/geometry.dart';

/// Kiểm tra tính hợp lý vật lý của kích thước vật thể so với khung hình.
///
/// Một số vật thể khổng lồ ngoài đời thực (tủ lạnh 1.8m, giường 2m...)
/// nếu chỉ chiếm kích thước quá nhỏ (< 18% chiều cao hoặc < 4% diện tích ảnh)
/// thì trên thực tế là đồ vật nhỏ (điện thoại, sách, chuột) bị mô hình nhận nhầm.
bool isPhysicallyPlausible(RawDetection det, int imgW, int imgH, int numClasses) {
  final hRatio = det.box.h / imgH;
  final areaRatio = (det.box.w * det.box.h) / (imgW * imgH);

  if (numClasses == 365) {
    // Objects365 v2:
    // cocoId 133 = refrigerator (tủ lạnh)
    if (det.cocoId == 133 && (hRatio < 0.20 || areaRatio < 0.04)) {
      return false; // Hộp quá nhỏ, không thể là tủ lạnh thật
    }
    // cocoId 59 = bed (cái giường)
    if (det.cocoId == 59 && areaRatio < 0.06) {
      return false;
    }
    // cocoId 25 = potted_plant (chậu cây lớn), nếu quá dẹt/ngang thì là chuột máy tính bị nhầm
    if (det.cocoId == 25 && det.box.w > det.box.h * 2.5 && areaRatio < 0.03) {
      return false;
    }
  } else if (numClasses == 80) {
    // COCO 80 lớp:
    // cocoId 72 = refrigerator
    if (det.cocoId == 72 && (hRatio < 0.20 || areaRatio < 0.04)) {
      return false;
    }
    // cocoId 59 = bed
    if (det.cocoId == 59 && areaRatio < 0.06) {
      return false;
    }
  }
  return true;
}

class TemporalTrackState {
  TemporalTrackState({
    required this.cocoId,
    required this.box,
    required this.firstSeenMs,
    required this.lastSeenMs,
    this.consecutiveFrames = 1,
  });

  final int cocoId;
  Box box;
  final int firstSeenMs;
  int lastSeenMs;
  int consecutiveFrames;
}

/// Bộ lọc ổn định theo thời gian (Temporal Multi-Frame Voting).
class DetectionStabilizer {
  DetectionStabilizer({
    this.minConfirmedFrames = 2,
    this.instantConfidence = 0.60,
    this.matchIou = 0.35,
    this.maxAgeMs = 700,
  });

  /// Số khung hình liên tiếp cần xuất hiện để xác thực (mặc định 2 khung).
  final int minConfirmedFrames;

  /// Ngưỡng tin cậy rất cao (>= 0.60): cho qua ngay lập tức để không có độ trễ cho vật cản rõ ràng.
  final double instantConfidence;

  final double matchIou;
  final int maxAgeMs;

  final List<TemporalTrackState> _tracks = [];

  List<RawDetection> filter(
    List<RawDetection> detections,
    int imgW,
    int imgH,
    int tMs,
    int numClasses,
  ) {
    // 1. Lọc tính hợp lý vật lý (Physical Sanity Check)
    final plausible = detections.where(
      (d) => isPhysicallyPlausible(d, imgW, imgH, numClasses),
    ).toList();

    // 2. Làm sạch các track cũ quá thời gian
    _tracks.removeWhere((tr) => (tMs - tr.lastSeenMs) > maxAgeMs);

    final confirmed = <RawDetection>[];
    final matchedTracks = <TemporalTrackState>{};

    for (final det in plausible) {
      // Nếu độ tin cậy rất cao (>= 0.60): chấp nhận tức thì
      if (det.conf >= instantConfidence) {
        confirmed.add(det);
        continue;
      }

      // Tìm track khớp nhất (cùng lớp và IoU >= matchIou)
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

      if (bestTrack != null) {
        matchedTracks.add(bestTrack);
        bestTrack.lastSeenMs = tMs;
        bestTrack.consecutiveFrames += 1;
        bestTrack.box = det.box;

        // Đã xuất hiện ít nhất 2 khung hình liên tiếp -> xác nhận
        if (bestTrack.consecutiveFrames >= minConfirmedFrames) {
          confirmed.add(det);
        }
      } else {
        // Khung hình đầu tiên thấy vật: bắt đầu theo dõi
        _tracks.add(
          TemporalTrackState(
            cocoId: det.cocoId,
            box: det.box,
            firstSeenMs: tMs,
            lastSeenMs: tMs,
            consecutiveFrames: 1,
          ),
        );
      }
    }

    return confirmed;
  }

  void reset() {
    _tracks.clear();
  }
}
