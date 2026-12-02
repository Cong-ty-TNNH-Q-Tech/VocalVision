/// Giải mã tensor đầu ra của YOLOv8 và chạy NMS - phần nhìn chạy hoàn toàn trên máy.
///
/// Bố cục tensor `[1, 84, 8400]` của bản xuất ultralytics 8.4 (đã kiểm chứng
/// bằng oracle Python, xem `docs/PROGRESS.md`): 4 dòng đầu là **cx, cy, w, h tính bằng pixel
/// của ảnh letterbox 640**, 80 dòng sau là điểm từng lớp COCO. Không còn khoảng
/// cách thô tới anchor nên client không cần geometry anchor.
///
/// Hành vi đối chiếu bằng `test/fixtures/golden_detector.json` (sinh từ
/// onnxruntime + numpy trong Python). Xem `test/detector_test.dart`.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import '../engine/detection.dart';
import '../engine/geometry.dart';

/// Ảnh đưa vào mô hình là 640x640.
const int kImgSz = 640;

/// Ngưỡng điểm giữ lại một ứng viên.
const double kConfThr = 0.25;

/// Ngưỡng điểm khuyến nghị cho độ chính xác cao (tránh báo nhầm trên mobile).
const double kHighAccuracyConfThr = 0.45;

/// Ngưỡng IoU triệt tiêu trong NMS (class-wise).
const double kIouThr = 0.7;

/// Số hộp tối đa trả về.
const int kMaxDet = 300;

const int kNumClasses = 80;

/// 4 dòng toạ độ + 80 lớp.
const int kRows = 4 + kNumClasses;

const int kAnchors = 8400;

/// Nền padding của letterbox - giống hệt ultralytics.
const int kPadValue = 114;

/// Tham số letterbox giữ tỉ lệ, padding đối xứng.
class Letterbox {
  const Letterbox({
    required this.ratio,
    required this.padLeft,
    required this.padTop,
    required this.dstW,
    required this.dstH,
    this.size = kImgSz,
  });

  /// Tỉ lệ phóng (pixel ảnh gốc -> pixel ảnh 640).
  final double ratio;
  final int padLeft;
  final int padTop;

  /// Kích thước vùng ảnh thật đã dán vào canvas vuông.
  final int dstW;
  final int dstH;
  final int size;

  double get padX => padLeft.toDouble();
  double get padY => padTop.toDouble();
}

/// `int(round(x))` của Python: đúng giữa thì làm tròn về số chẵn.
///
/// Dart `.round()` làm tròn nửa ra xa số 0, lệch Python ở các mốc 0.5; khác biệt
/// này chỉ dịch padding nửa pixel nhưng vẫn sửa cho khớp để fixture có nghĩa.
int _pyRound(double x) {
  final floor = x.floor();
  final diff = x - floor;
  if (diff > 0.5) return floor + 1;
  if (diff < 0.5) return floor;
  return floor.isEven ? floor : floor + 1;
}

/// Tính letterbox y hệt `letterbox()` trong công cụ export của oracle.
///
/// Hàm phải **tổng**: không input nào đẩy được nó ra ngoài. Với `srcW = 0` thì
/// `size / 0` = Infinity, `_pyRound(0 * Infinity)` = NaN, và `double.floor()` của
/// NaN ném `Unsupported operation: Infinity or NaN toInt` - tức một khung hình
/// thoái hóa làm chết cả pipeline ngay trong `detect`. Clip về 1 ở đây là lớp
/// phòng thủ thứ hai; lớp thứ nhất là `RawFrame.isUsable`.
Letterbox letterboxParams(int srcW, int srcH, {int size = kImgSz}) {
  final w = srcW < 1 ? 1 : srcW;
  final h = srcH < 1 ? 1 : srcH;
  final r = math.min(size / h, size / w);
  final nw = _pyRound(w * r);
  final nh = _pyRound(h * r);
  return Letterbox(
    ratio: r,
    padLeft: (size - nw) ~/ 2,
    padTop: (size - nh) ~/ 2,
    dstW: nw,
    dstH: nh,
    size: size,
  );
}

double _clip(double v, double limit) => math.min(math.max(v, 0.0), limit);

/// IoU giữa hai hộp xyxy.
double iou(Box a, Box b) {
  if (a.x1 >= b.x2 || a.x2 <= b.x1 || a.y1 >= b.y2 || a.y2 <= b.y1) return 0.0;
  final ix1 = a.x1 > b.x1 ? a.x1 : b.x1;
  final iy1 = a.y1 > b.y1 ? a.y1 : b.y1;
  final ix2 = a.x2 < b.x2 ? a.x2 : b.x2;
  final iy2 = a.y2 < b.y2 ? a.y2 : b.y2;
  final iw = ix2 - ix1;
  final ih = iy2 - iy1;
  if (iw <= 0.0 || ih <= 0.0) return 0.0;
  final inter = iw * ih;
  final ua = a.w * a.h + b.w * b.h - inter;
  return ua > 0 ? inter / ua : 0.0;
}

/// NMS theo từng lớp, giống `nms()` trong công cụ export của oracle.
///
/// Python sắp theo `-score` bằng stable sort; `List.sort` của Dart KHÔNG ổn định
/// nên phải phân hạng thêm bằng chỉ số gốc để hai bên cùng thứ tự trả về.
List<RawDetection> nms(
  List<RawDetection> input, {
  double thr = kIouThr,
  int keep = kMaxDet,
  double? crossClassThr,
  bool Function(int classA, int classB)? canCrossSuppress,
}) {
  final order = [for (var i = 0; i < input.length; i++) i];
  order.sort((a, b) {
    final byScore = input[b].conf.compareTo(input[a].conf);
    return byScore != 0 ? byScore : a.compareTo(b);
  });
  final suppressed = List<bool>.filled(input.length, false);
  final out = <RawDetection>[];
  for (final i in order) {
    if (suppressed[i] || out.length >= keep) continue;
    final c = input[i];
    out.add(c);
    for (var j = 0; j < input.length; j++) {
      if (j == i || suppressed[j]) continue;
      final o = input[j];
      final overlap = iou(c.box, o.box);
      if (o.cocoId == c.cocoId) {
        if (overlap > thr) suppressed[j] = true;
      } else if (crossClassThr != null &&
          overlap > crossClassThr &&
          (canCrossSuppress == null || canCrossSuppress(c.cocoId, o.cocoId))) {
        // Khử trùng lặp liên lớp có chọn lọc: cùng một vị trí vật thể,
        // hộp điểm cao hơn triệt tiêu hộp điểm thấp hơn (trừ cặp hợp lệ như người + xe máy).
        suppressed[j] = true;
      }
    }
  }
  return out;
}

/// Tensor [1,84,8400] (row-major: kênh trước, anchor sau) -> danh sách hộp pixel
/// trong ảnh gốc `imgW x imgH`, đã letterbox ngược và clip vào biên.
List<RawDetection> decodeYolo(
  Float32List out, {
  required Letterbox lb,
  required int imgW,
  required int imgH,
  double conf = kConfThr,
  double iouThr = kIouThr,
  double? crossClassIouThr,
  bool Function(int classA, int classB)? canCrossSuppress,
  int maxDet = kMaxDet,
  int anchors = kAnchors,
  int numClasses = kNumClasses,
}) {
  final candidates = <RawDetection>[];
  for (var a = 0; a < anchors; a++) {
    // argmax trên numClasses lớp; numpy trả chỉ số nhỏ nhất khi hoà điểm -> dùng >
    var bestClass = 0;
    var bestScore = out[4 * anchors + a];
    var classOffset = 5 * anchors + a;
    for (var c = 1; c < numClasses; c++) {
      final s = out[classOffset];
      if (s > bestScore) {
        bestScore = s;
        bestClass = c;
      }
      classOffset += anchors;
    }
    if (bestScore < conf) continue;
    final cx = out[a];
    final cy = out[anchors + a];
    final bw = out[2 * anchors + a];
    final bh = out[3 * anchors + a];
    final r = lb.ratio;
    candidates.add(
      RawDetection(
        trackId: null,
        cocoId: bestClass,
        conf: bestScore,
        box: Box(
          _clip((cx - bw / 2.0 - lb.padX) / r, imgW.toDouble()),
          _clip((cy - bh / 2.0 - lb.padY) / r, imgH.toDouble()),
          _clip((cx + bw / 2.0 - lb.padX) / r, imgW.toDouble()),
          _clip((cy + bh / 2.0 - lb.padY) / r, imgH.toDouble()),
        ),
      ),
    );
  }
  return nms(
    candidates,
    thr: iouThr,
    keep: maxDet,
    crossClassThr: crossClassIouThr,
    canCrossSuppress: canCrossSuppress,
  );
}

/// Giải mã tensor đầu ra End-to-End NMS-free `[1, N, 6]` của YOLO26.
///
/// Mỗi hàng gồm 6 giá trị `[x1, y1, x2, y2, score, class_id]` tính bằng pixel
/// trong không gian letterbox 640×640. Quy đổi ngược letterbox về pixel ảnh gốc
/// `imgW x imgH`, lọc theo `conf`, bỏ hộp lỗi/ngoài biên lớp, và chạy `nms`
/// (chủ yếu để sắp xếp giảm dần theo `conf` và lọc chồng lấn chéo khác lớp).
List<RawDetection> decodeYoloEnd2End(
  Float32List out, {
  required Letterbox lb,
  required int imgW,
  required int imgH,
  double conf = kConfThr,
  double iouThr = kIouThr,
  double? crossClassIouThr,
  bool Function(int classA, int classB)? canCrossSuppress,
  int maxDet = kMaxDet,
  int? numClasses,
}) {
  if (out.length < 6 || imgW <= 0 || imgH <= 0 || lb.ratio <= 0) {
    return const [];
  }
  final n = out.length ~/ 6;
  final r = lb.ratio;
  final limW = imgW.toDouble();
  final limH = imgH.toDouble();
  final candidates = <RawDetection>[];

  for (var i = 0; i < n; i++) {
    final base = i * 6;
    final rx1 = out[base];
    final ry1 = out[base + 1];
    final rx2 = out[base + 2];
    final ry2 = out[base + 3];
    final score = out[base + 4];
    final rawCls = out[base + 5];

    if (score.isNaN || !score.isFinite || score < conf) continue;
    if (rawCls.isNaN || !rawCls.isFinite) continue;
    if (rx1.isNaN || ry1.isNaN || rx2.isNaN || ry2.isNaN) continue;

    final cls = rawCls.round();
    if (cls < 0 || (numClasses != null && cls >= numClasses)) continue;

    final x1 = _clip((rx1 - lb.padX) / r, limW);
    final y1 = _clip((ry1 - lb.padY) / r, limH);
    final x2 = _clip((rx2 - lb.padX) / r, limW);
    final y2 = _clip((ry2 - lb.padY) / r, limH);
    if (x2 <= x1 || y2 <= y1) continue;

    candidates.add(
      RawDetection(
        trackId: null,
        cocoId: cls,
        conf: score,
        box: Box(x1, y1, x2, y2),
      ),
    );
  }

  return nms(
    candidates,
    thr: iouThr,
    keep: maxDet,
    crossClassThr: crossClassIouThr,
    canCrossSuppress: canCrossSuppress,
  );
}
