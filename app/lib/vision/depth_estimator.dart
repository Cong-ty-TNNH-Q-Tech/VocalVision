/// Ước lượng bản đồ độ sâu (Depth Anything V2 Small ONNX) chạy hoàn toàn trên máy.
///
/// Hai nhiệm vụ cốt lõi phối hợp cùng YOLO:
///  1. **Hiệu chỉnh khoảng cách chính xác hơn**: cung cấp `depthMeters` cho từng hộp
///     YOLO để bù sai số khi hộp bị che khuất hoặc chiều cao người/vật khác chuẩn.
///  2. **Phát hiện vật cản không nằm trong tập nhãn YOLO**: tường trơn, rào chắn,
///     cửa kính, cột nhỏ gần trong hành lang di chuyển và hố sâu / bậc tụt xuống
///     trên mặt đất ngay phía trước người dùng.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugPrint, defaultTargetPlatform, kIsWeb;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

import '../engine/alert_engine.dart';
import '../engine/class_spec.dart';
import '../engine/detection.dart';
import '../engine/geometry.dart';
import '../engine/risk.dart';
import '../engine/round.dart';
import 'preprocess.dart';

/// Asset model Depth Anything V2 Small ONNX (INT8 quantized, ~26 MB).
const String kDepthAssetKey = 'assets/models/depth_anything_v2_small.onnx';

/// Kích thước đầu vào cố định (bội số của patch size 14: 14 * 18 = 252).
const int kDepthImgSz = 252;

const List<double> _kMean = [0.485, 0.456, 0.406];
const List<double> _kStd = [0.229, 0.224, 0.225];

double _clampDouble(double v, double lo, double hi) {
  if (v < lo) return lo;
  if (v > hi) return hi;
  return v;
}

/// Đưa [frame] vào tensor `[1, 3, size, size]` chuẩn ImageNet cho Depth Anything V2.
///
/// Thuần Dart, tôn trọng góc xoay hiển thị (`frame.rotation`) và hỗ trợ cả
/// `FrameFormat.nv21` (CameraX) lẫn `FrameFormat.rgba8888` (ảnh/replay).
Float32List fillDepthTensor({
  required RawFrame frame,
  required Float32List dst,
  int size = kDepthImgSz,
}) {
  final plane = size * size;
  if (!frame.isUsable || dst.length < 3 * plane) {
    dst.fillRange(0, math.min(dst.length, 3 * plane), 0.0);
    return dst;
  }

  final bw = frame.width;
  final bh = frame.height;
  final dw = frame.displayWidth;
  final dh = frame.displayHeight;
  final sxScale = dw / size;
  final syScale = dh / size;
  final maxBx = (bw - 1).toDouble();
  final maxBy = (bh - 1).toDouble();
  final rot = frame.rotation;
  final p = frame.pixels;

  const inv255 = 1.0 / 255.0;
  final meanR = _kMean[0], meanG = _kMean[1], meanB = _kMean[2];
  final invStdR = 1.0 / _kStd[0], invStdG = 1.0 / _kStd[1], invStdB = 1.0 / _kStd[2];

  if (frame.format == FrameFormat.nv21) {
    final uvPlane = bh * bw;
    for (var dy = 0; dy < size; dy++) {
      final yc = (dy + 0.5) * syScale;
      final rowAt = dy * size;
      for (var dx = 0; dx < size; dx++) {
        final xc = (dx + 0.5) * sxScale;
        double sx, sy;
        if (rot == 90) {
          sx = yc;
          sy = bh - xc;
        } else if (rot == 0) {
          sx = xc;
          sy = yc;
        } else if (rot == 180) {
          sx = bw - xc;
          sy = bh - yc;
        } else {
          sx = bw - yc;
          sy = xc;
        }
        sx = _clampDouble(sx - 0.5, 0.0, maxBx);
        sy = _clampDouble(sy - 0.5, 0.0, maxBy);

        final x0 = sx.floor();
        final y0 = sy.floor();
        final x1 = x0 + 1 < bw ? x0 + 1 : x0;
        final y1 = y0 + 1 < bh ? y0 + 1 : y0;
        final wx = sx - x0;
        final wy = sy - y0;
        final wx1 = 1.0 - wx;
        final wy1 = 1.0 - wy;
        final w00 = wx1 * wy1;
        final w10 = wx * wy1;
        final w01 = wx1 * wy;
        final w11 = wx * wy;

        final rowY0 = y0 * bw;
        final rowY1 = y1 * bw;
        final yVal = p[rowY0 + x0] * w00 +
            p[rowY0 + x1] * w10 +
            p[rowY1 + x0] * w01 +
            p[rowY1 + x1] * w11;

        final uvRow0 = uvPlane + (y0 >> 1) * bw;
        final uvRow1 = uvPlane + (y1 >> 1) * bw;
        final uvCol0 = x0 & ~1;
        final uvCol1 = x1 & ~1;
        final at00 = uvRow0 + uvCol0;
        final at10 = uvRow0 + uvCol1;
        final at01 = uvRow1 + uvCol0;
        final at11 = uvRow1 + uvCol1;

        final vVal = p[at00] * w00 +
            p[at10] * w10 +
            p[at01] * w01 +
            p[at11] * w11;
        final uVal = p[at00 + 1] * w00 +
            p[at10 + 1] * w10 +
            p[at01 + 1] * w01 +
            p[at11 + 1] * w11;

        final cb = uVal - 128.0;
        final cr = vVal - 128.0;
        final r = _clampDouble(yVal + 1.402 * cr, 0.0, 255.0) * inv255;
        final g = _clampDouble(yVal - 0.714136 * cr - 0.344136 * cb, 0.0, 255.0) * inv255;
        final b = _clampDouble(yVal + 1.772 * cb, 0.0, 255.0) * inv255;

        final at = rowAt + dx;
        dst[at] = (r - meanR) * invStdR;
        dst[plane + at] = (g - meanG) * invStdG;
        dst[2 * plane + at] = (b - meanB) * invStdB;
      }
    }
  } else {
    for (var dy = 0; dy < size; dy++) {
      final yc = (dy + 0.5) * syScale;
      final rowAt = dy * size;
      for (var dx = 0; dx < size; dx++) {
        final xc = (dx + 0.5) * sxScale;
        double sx, sy;
        if (rot == 90) {
          sx = yc;
          sy = bh - xc;
        } else if (rot == 0) {
          sx = xc;
          sy = yc;
        } else if (rot == 180) {
          sx = bw - xc;
          sy = bh - yc;
        } else {
          sx = bw - yc;
          sy = xc;
        }
        sx = _clampDouble(sx - 0.5, 0.0, maxBx);
        sy = _clampDouble(sy - 0.5, 0.0, maxBy);

        final x0 = sx.floor();
        final y0 = sy.floor();
        final x1 = x0 + 1 < bw ? x0 + 1 : x0;
        final y1 = y0 + 1 < bh ? y0 + 1 : y0;
        final wx = sx - x0;
        final wy = sy - y0;

        final i00 = (y0 * bw + x0) * 4;
        final i10 = (y0 * bw + x1) * 4;
        final i01 = (y1 * bw + x0) * 4;
        final i11 = (y1 * bw + x1) * 4;

        final rByte = (p[i00] * (1 - wx) + p[i10] * wx) * (1 - wy) +
            (p[i01] * (1 - wx) + p[i11] * wx) * wy;
        final gByte = (p[i00 + 1] * (1 - wx) + p[i10 + 1] * wx) * (1 - wy) +
            (p[i01 + 1] * (1 - wx) + p[i11 + 1] * wx) * wy;
        final bByte = (p[i00 + 2] * (1 - wx) + p[i10 + 2] * wx) * (1 - wy) +
            (p[i01 + 2] * (1 - wx) + p[i11 + 2] * wx) * wy;

        final at = rowAt + dx;
        dst[at] = (rByte * inv255 - meanR) * invStdR;
        dst[plane + at] = (gByte * inv255 - meanG) * invStdG;
        dst[2 * plane + at] = (bByte * inv255 - meanB) * invStdB;
      }
    }
  }
  return dst;
}

/// Bản đồ độ sâu nghịch đảo (disparity: giá trị càng LỚN = vật càng GẦN).
class DepthMap {
  DepthMap._({
    required this.width,
    required this.height,
    required this.values,
    required this.p05,
    required this.p50,
    required this.p95,
  });

  factory DepthMap.fromRaw(int width, int height, Float32List values) {
    final total = width * height;
    if (width <= 0 || height <= 0 || values.length < total) {
      return DepthMap._(
        width: width,
        height: height,
        values: Float32List(0),
        p05: 0.0,
        p50: 0.5,
        p95: 1.0,
      );
    }
    final step = math.max(1, total ~/ 1024);
    final samples = <double>[];
    for (var i = 0; i < total; i += step) {
      final v = values[i];
      if (v.isFinite) samples.add(v);
    }
    if (samples.isEmpty) {
      return DepthMap._(
        width: width,
        height: height,
        values: values,
        p05: 0.0,
        p50: 0.5,
        p95: 1.0,
      );
    }
    samples.sort();
    final n = samples.length;
    final p05 = samples[((n - 1) * 0.05).round()];
    final p50 = samples[((n - 1) * 0.50).round()];
    final p95 = samples[((n - 1) * 0.95).round()];
    return DepthMap._(
      width: width,
      height: height,
      values: values,
      p05: p05,
      p50: p50,
      p95: math.max(p95, p05 + 1e-4),
    );
  }

  final int width;
  final int height;
  final Float32List values;
  final double p05;
  final double p50;
  final double p95;

  double get range => math.max(1e-4, p95 - p05);

  /// Bách phân vị độ sâu trong một vùng chuẩn hóa (`nx1..nx2`, `ny1..ny2` in `0..1`).
  double regionPercentile(
    double nx1,
    double ny1,
    double nx2,
    double ny2, {
    double p = 0.75,
  }) {
    if (width <= 0 || height <= 0 || values.isEmpty) return p50;
    final x1 = _clampDouble(nx1, 0.0, 1.0);
    final y1 = _clampDouble(ny1, 0.0, 1.0);
    final x2 = _clampDouble(nx2, x1, 1.0);
    final y2 = _clampDouble(ny2, y1, 1.0);

    final px1 = math.min(width - 1, math.max(0, (x1 * width).floor()));
    final px2 = math.min(width, math.max(px1 + 1, (x2 * width).ceil()));
    final py1 = math.min(height - 1, math.max(0, (y1 * height).floor()));
    final py2 = math.min(height, math.max(py1 + 1, (y2 * height).ceil()));

    final spanX = px2 - px1;
    final spanY = py2 - py1;
    final stepX = math.max(1, spanX ~/ 16);
    final stepY = math.max(1, spanY ~/ 16);

    final samples = <double>[];
    for (var y = py1; y < py2; y += stepY) {
      final row = y * width;
      for (var x = px1; x < px2; x += stepX) {
        final v = values[row + x];
        if (v.isFinite) samples.add(v);
      }
    }
    if (samples.isEmpty) return p50;
    samples.sort();
    final idx = _clampDouble(p, 0.0, 1.0) * (samples.length - 1);
    return samples[idx.round()];
  }

  /// Độ gần chuẩn hóa `0..1` (0 = nền xa nhất p05, 1 = tiền cảnh gần nhất p95).
  double normalizedCloseness(double rawVal) =>
      _clampDouble((rawVal - p05) / range, 0.0, 1.0);
}

/// Bộ hiệu chuẩn tỷ lệ từ disparity tương đối -> khoảng cách mét `Z = k / s`.
class DepthScaleCalibrator {
  DepthScaleCalibrator({this.initialScaleK = 3.6});

  final double initialScaleK;
  double _scaleK = 3.6;
  bool _hasAnchor = false;

  double get scaleK => _scaleK;
  bool get hasAnchor => _hasAnchor;

  void reset() {
    _scaleK = initialScaleK;
    _hasAnchor = false;
  }

  /// Hiệu chỉnh hệ số `k` từ các hộp YOLO tin cậy cao (chiều cao thật đã biết),
  /// hoặc dùng mặt đất phía chân người dùng (~1.8 m) làm neo sơ cấp nếu chưa có hộp.
  void updateFromAnchors(
    DepthMap map,
    List<RawDetection> dets,
    int imgW,
    int imgH,
    CameraModel cam,
  ) {
    if (imgW <= 0 || imgH <= 0 || map.values.isEmpty) return;

    final kSamples = <double>[];
    for (final d in dets) {
      if (d.conf < 0.45) continue;
      final spec = getSpec(d.cocoId);
      if (spec.cocoId < 0 || spec.heightM < 0.4) continue;
      // Bỏ hộp bị cắt nặng ở mép trên/dưới vì chiều cao hình học bị thiếu.
      if (d.box.y1 <= 0.02 * imgH && d.box.y2 >= 0.96 * imgH) continue;
      final geom = estimateDistance(d.box, spec, cam, imgW, imgH);
      if (geom.method == Method.none || geom.meters < 0.6 || geom.meters > 6.0) {
        continue;
      }
      final disp = _boxDisparity(map, d.box, imgW, imgH);
      final s = math.max(0.05, disp - map.p05);
      final k = geom.meters * s;
      if (k >= 0.6 && k <= 18.0) {
        kSamples.add(k);
      }
    }

    if (kSamples.isNotEmpty) {
      kSamples.sort();
      final medK = kSamples[kSamples.length ~/ 2];
      _scaleK = _hasAnchor ? (0.25 * medK + 0.75 * _scaleK) : medK;
      _scaleK = _clampDouble(_scaleK, 0.8, 16.0);
      _hasAnchor = true;
      return;
    }

    // Nếu chưa từng có anchor YOLO nào, ước lượng k nhẹ từ dải mặt đất sát chân (~1.8m).
    if (!_hasAnchor) {
      final floorDisp = map.regionPercentile(0.30, 0.80, 0.70, 0.95, p: 0.50);
      final s = math.max(0.10, floorDisp - map.p05);
      _scaleK = _clampDouble(1.8 * s, 1.2, 12.0);
    }
  }

  double estimateMeters(DepthMap map, double rawDisparity) {
    final s = math.max(0.05, rawDisparity - map.p05);
    return _clampDouble(_scaleK / s, 0.25, 10.0);
  }

  /// Hiệu chỉnh theo [dets] rồi gắn `depthMeters` vào từng detection để đưa vào `AlertEngine`.
  List<RawDetection> attachDepthToDetections(
    DepthMap map,
    List<RawDetection> dets,
    int imgW,
    int imgH,
    CameraModel cam,
  ) {
    updateFromAnchors(map, dets, imgW, imgH, cam);
    if (dets.isEmpty || imgW <= 0 || imgH <= 0 || map.values.isEmpty) {
      return dets;
    }
    return [
      for (final d in dets)
        RawDetection(
          trackId: d.trackId,
          cocoId: d.cocoId,
          conf: d.conf,
          box: d.box,
          depthMeters: round2(estimateMeters(map, _boxDisparity(map, d.box, imgW, imgH))),
        ),
    ];
  }

  static double _boxDisparity(DepthMap map, Box box, int imgW, int imgH) {
    // Lấy 50% vùng lõi hộp để tránh lọt nền phía sau quanh viền bbox.
    final cx = box.cx / imgW;
    final cy = (box.y1 + box.y2) * 0.5 / imgH;
    final hw = (box.w / imgW) * 0.25;
    final hh = (box.h / imgH) * 0.25;
    return map.regionPercentile(cx - hw, cy - hh, cx + hw, cy + hh, p: 0.70);
  }
}

enum DepthHazardType { unknownObstacle, dropOff }

class DepthHazard {
  const DepthHazard({
    required this.type,
    required this.zone,
    required this.meters,
    required this.tier,
    required this.closeness,
    required this.confidence,
    this.regionNorm = const [0.33, 0.22, 0.34, 0.50],
  });

  final DepthHazardType type;
  final Zone zone;
  final double meters;
  final Tier tier;
  final double closeness;
  final double confidence;

  /// `[nx, ny, nw, nh]` để vẽ khung gợi ý lên HUD/Web Tester.
  final List<double> regionNorm;
}

class DepthAnalysis {
  const DepthAnalysis({
    required this.corridorMeters,
    required this.hazards,
    required this.dropOffScore,
    required this.inferenceMs,
  });

  final Map<Zone, double> corridorMeters;
  final List<DepthHazard> hazards;
  final double dropOffScore;
  final int inferenceMs;
}

const Map<Zone, (double, double)> _kCorridorBounds = {
  Zone.left: (0.08, 0.33),
  Zone.center: (0.33, 0.67),
  Zone.right: (0.67, 0.92),
};

double _rectOverlapRatio(
  double ax1,
  double ay1,
  double ax2,
  double ay2,
  double bx1,
  double by1,
  double bx2,
  double by2,
) {
  final ix1 = math.max(ax1, bx1);
  final iy1 = math.max(ay1, by1);
  final ix2 = math.min(ax2, bx2);
  final iy2 = math.min(ay2, by2);
  final iw = math.max(0.0, ix2 - ix1);
  final ih = math.max(0.0, iy2 - iy1);
  final inter = iw * ih;
  final areaA = math.max(1e-6, (ax2 - ax1) * (ay2 - ay1));
  return inter / areaA;
}

/// Phân tích 3 hành lang phía trước và mặt đất sát chân từ bản đồ độ sâu.
DepthAnalysis analyzeDepthMap(
  DepthMap map,
  DepthScaleCalibrator cal,
  List<RawDetection> dets,
  int imgW,
  int imgH, {
  int inferenceMs = 0,
}) {
  if (map.values.isEmpty || imgW <= 0 || imgH <= 0) {
    return DepthAnalysis(
      corridorMeters: const {Zone.left: 6.0, Zone.center: 6.0, Zone.right: 6.0},
      hazards: const [],
      dropOffScore: 0.0,
      inferenceMs: inferenceMs,
    );
  }

  final corridors = <Zone, double>{};
  final hazards = <DepthHazard>[];

  const y1 = 0.22;
  const y2 = 0.72;
  for (final entry in _kCorridorBounds.entries) {
    final zone = entry.key;
    final (x1, x2) = entry.value;
    final disp = map.regionPercentile(x1, y1, x2, y2, p: 0.80);
    final closeness = map.normalizedCloseness(disp);
    final meters = round2(cal.estimateMeters(map, disp));
    corridors[zone] = meters;

    // Bỏ qua nếu đã có hộp YOLO che >= 35% hành lang này (tránh báo lặp vật YOLO đã biết).
    var coveredByYolo = false;
    for (final d in dets) {
      final bx1 = d.box.x1 / imgW;
      final by1 = d.box.y1 / imgH;
      final bx2 = d.box.x2 / imgW;
      final by2 = d.box.y2 / imgH;
      if (_rectOverlapRatio(x1, y1, x2, y2, bx1, by1, bx2, by2) >= 0.35) {
        coveredByYolo = true;
        break;
      }
    }

    if (!coveredByYolo && closeness >= 0.74 && meters <= 2.2) {
      final tier = (meters <= 1.25 && zone == Zone.center)
          ? Tier.critical
          : (meters <= 1.85 ? Tier.warning : Tier.info);
      hazards.add(
        DepthHazard(
          type: DepthHazardType.unknownObstacle,
          zone: zone,
          meters: meters,
          tier: tier,
          closeness: round2(closeness),
          confidence: round2(_clampDouble(0.55 + (closeness - 0.74), 0.55, 0.92)),
          regionNorm: [x1, y1, x2 - x1, y2 - y1],
        ),
      );
    }
  }

  // Phát hiện hố sâu / bậc tụt xuống ở vùng chân bước tới (x: 0.28..0.72).
  final nearFloor = map.regionPercentile(0.28, 0.82, 0.72, 0.95, p: 0.50);
  final midFloor = map.regionPercentile(0.28, 0.68, 0.72, 0.82, p: 0.50);
  final farFloor = map.regionPercentile(0.28, 0.56, 0.72, 0.68, p: 0.50);
  final nearNorm = map.normalizedCloseness(nearFloor);
  final dropRatio = (nearFloor - midFloor) / map.range;

  if (nearNorm >= 0.55 &&
      dropRatio >= 0.36 &&
      midFloor < nearFloor - 0.15 * map.range &&
      farFloor <= midFloor + 0.08 * map.range) {
    hazards.add(
      DepthHazard(
        type: DepthHazardType.dropOff,
        zone: Zone.center,
        meters: round2(_clampDouble(cal.estimateMeters(map, nearFloor), 0.7, 2.0)),
        tier: Tier.warning,
        closeness: round2(nearNorm),
        confidence: round2(_clampDouble(dropRatio, 0.5, 0.95)),
        regionNorm: const [0.28, 0.68, 0.44, 0.27],
      ),
    );
  }

  return DepthAnalysis(
    corridorMeters: corridors,
    hazards: hazards,
    dropOffScore: round2(math.max(0.0, dropRatio)),
    inferenceMs: inferenceMs,
  );
}

/// Xác nhận theo thời gian & chống lặp cho cảnh báo từ Depth Map.
class DepthHazardTracker {
  final Map<String, int> _streak = {};
  final Map<String, int> _lastSeenMs = {};
  final Map<String, int> _lastSpokenMs = {};

  static const int _confirmWindowMs = 1800;

  void reset() {
    _streak.clear();
    _lastSeenMs.clear();
    _lastSpokenMs.clear();
  }

  List<Alert> update(
    DepthAnalysis analysis,
    int tMs, {
    String language = 'vi',
    Tier minTier = Tier.warning,
  }) {
    final activeKeys = <String>{};
    final out = <Alert>[];

    for (final h in analysis.hazards) {
      final key = 'depth_${h.type.name}_${h.zone.name}';
      activeKeys.add(key);

      final prevSeen = _lastSeenMs[key];
      final count = (prevSeen != null && (tMs - prevSeen) <= _confirmWindowMs)
          ? ((_streak[key] ?? 0) + 1)
          : 1;
      _streak[key] = count;
      _lastSeenMs[key] = tMs;

      if (count < 2) continue;
      if (h.tier.rank < minTier.rank) continue;

      final cd = switch (h.tier) {
        Tier.critical => 2500,
        Tier.warning => 4500,
        Tier.info => 7000,
        Tier.none => 999999,
      };
      final lastSpoken = _lastSpokenMs[key] ?? -1000000;
      if ((tMs - lastSpoken) < cd) continue;
      _lastSpokenMs[key] = tMs;

      out.add(
        Alert(
          key: key,
          kind: kindDepth,
          text: _depthAlertText(h, language),
          tier: h.tier,
          zone: h.zone,
          band: bandOf(h.meters),
          meters: h.meters,
          risk: h.tier == Tier.critical ? 0.85 : 0.62,
          preempt: h.tier == Tier.critical,
          tMs: tMs,
        ),
      );
    }

    _streak.removeWhere((k, _) => !activeKeys.contains(k));
    return out;
  }

  static String _depthAlertText(DepthHazard h, String language) {
    final isEn = language.toLowerCase().startsWith('en');
    if (h.type == DepthHazardType.dropOff) {
      return isEn
          ? 'Careful. Drop-off or stairs ahead.'
          : 'Cẩn thận. Có bậc xuống hoặc hố sâu phía trước.';
    }
    if (isEn) {
      final z = switch (h.zone) {
        Zone.left => 'on your left',
        Zone.right => 'on your right',
        Zone.center => 'ahead',
      };
      return h.tier == Tier.critical
          ? 'Stop. Obstacle very close $z.'
          : 'Careful. Obstacle close $z.';
    }
    final z = switch (h.zone) {
      Zone.left => 'bên trái',
      Zone.right => 'bên phải',
      Zone.center => 'phía trước',
    };
    return h.tier == Tier.critical
        ? 'Dừng lại. Có vật cản rất gần $z.'
        : 'Cẩn thận. Có vật cản gần $z.';
  }
}

/// Phiên ONNX Runtime chạy Depth Anything V2 Small ngoại tuyến trên thiết bị.
class DepthEstimator {
  DepthEstimator._({
    required OrtSession session,
    required String inputName,
    required String outputName,
    required this.activeProvider,
    this.inputSize = kDepthImgSz,
  }) : _session = session,
       _inputName = inputName,
       _outputName = outputName,
       _buf = Float32List(3 * inputSize * inputSize);

  final OrtSession _session;
  final String _inputName;
  final String _outputName;
  final String activeProvider;
  final int inputSize;
  final Float32List _buf;
  bool _disposed = false;

  static Future<List<OrtProvider>> _pickProviders(OnnxRuntime ort) async {
    var availableUpper = <String>{};
    try {
      final raw = await ort.getAvailableProviders();
      availableUpper = raw.map((e) => e.name.toUpperCase()).toSet();
    } catch (_) {}
    bool has(String needle) =>
        availableUpper.isEmpty || availableUpper.any((p) => p.contains(needle));

    final chosen = <OrtProvider>[];
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      if (has('XNNPACK')) chosen.add(OrtProvider.XNNPACK);
    } else if (!kIsWeb) {
      if (has('XNNPACK')) chosen.add(OrtProvider.XNNPACK);
    }
    if (!chosen.contains(OrtProvider.CPU)) {
      chosen.add(OrtProvider.CPU);
    }
    return chosen;
  }

  /// Nạp model từ asset. Trả về `null` an toàn nếu thiếu file hoặc thiết bị không hỗ trợ.
  static Future<DepthEstimator?> load({
    String assetKey = kDepthAssetKey,
    int threads = 2,
    int inputSize = kDepthImgSz,
  }) async {
    if (kIsWeb) return null;
    try {
      final ort = OnnxRuntime();
      final providers = await _pickProviders(ort);
      OrtSession session;
      String activeProv;
      try {
        session = await ort.createSessionFromAsset(
          assetKey,
          options: OrtSessionOptions(
            intraOpNumThreads: threads,
            interOpNumThreads: 1,
            providers: providers,
            useArena: true,
          ),
        );
        activeProv = providers.map((p) => p.name).join(',');
      } catch (e) {
        if (providers.length == 1 && providers.first == OrtProvider.CPU) {
          rethrow;
        }
        debugPrint('DepthEstimator: fallback CPU ($e)');
        session = await ort.createSessionFromAsset(
          assetKey,
          options: OrtSessionOptions(
            intraOpNumThreads: threads,
            interOpNumThreads: 1,
            providers: const [OrtProvider.CPU],
            useArena: true,
          ),
        );
        activeProv = 'CPU';
      }
      if (session.inputNames.isEmpty || session.outputNames.isEmpty) {
        await session.close();
        return null;
      }
      return DepthEstimator._(
        session: session,
        inputName: session.inputNames.first,
        outputName: session.outputNames.first,
        activeProvider: activeProv,
        inputSize: inputSize,
      );
    } catch (e) {
      debugPrint('DepthEstimator unavailable ($assetKey): $e');
      return null;
    }
  }

  Future<DepthMap> estimate(RawFrame frame) async {
    if (_disposed) throw StateError('DepthEstimator đã đóng');
    fillDepthTensor(frame: frame, dst: _buf, size: inputSize);
    final value = await OrtValue.fromList(_buf, [1, 3, inputSize, inputSize]);
    Map<String, OrtValue>? outputs;
    try {
      outputs = await _session.run({_inputName: value});
      final out = outputs[_outputName];
      if (out == null) {
        throw StateError('depth model không trả về output "$_outputName"');
      }
      final shape = out.shape;
      final flat = await out.asFlattenedList();
      final data = flat is Float32List
          ? flat
          : Float32List.fromList(flat.cast<num>().map((v) => v.toDouble()).toList());

      int outH = inputSize;
      int outW = inputSize;
      if (shape.length == 3 && shape[1] > 0 && shape[2] > 0) {
        outH = shape[1];
        outW = shape[2];
      } else if (shape.length == 4 && shape[2] > 0 && shape[3] > 0) {
        outH = shape[2];
        outW = shape[3];
      } else if (data.isNotEmpty) {
        final side = math.sqrt(data.length.toDouble()).round();
        if (side * side == data.length) {
          outH = side;
          outW = side;
        }
      }
      return DepthMap.fromRaw(outW, outH, data);
    } finally {
      try {
        await value.dispose();
      } catch (_) {}
      for (final o in outputs?.values ?? const <OrtValue>[]) {
        try {
          await o.dispose();
        } catch (_) {}
      }
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _session.close();
  }
}
