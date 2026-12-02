/// Nhận biết cảnh phố: màu đèn giao thông và vạch qua đường.
///
/// YOLOv8n (COCO) có lớp "traffic light" nhưng KHÔNG cho biết đèn màu gì, và không
/// có lớp vạch qua đường. Hai việc đó làm bằng phân tích điểm ảnh thuần Dart, không
/// thêm model nào (không tốn thêm RAM, pin hay dung lượng app):
///  * Màu đèn: lấy mẫu điểm ảnh sáng và bão hòa trong hộp YOLO rồi đếm theo sắc độ.
///  * Vạch qua đường: dò các dải sáng-tối xen kẽ đều đặn theo phương dọc ở nửa dưới
///    khung hình (người đứng trước vạch nhìn thấy các dải nằm ngang).
///
/// Cả hai chỉ là gợi ý, không phải bằng chứng an toàn. Vì vậy:
///  * Phải thấy kết quả ổn định qua nhiều khung liên tiếp mới được nói.
///  * Câu nói không bao giờ khẳng định "được phép qua" - đèn xanh cũng nhắc nghe xe.
///  * Vạch qua đường luôn dùng từ "có thể".
library;

import 'dart:math' as math;
import 'dart:typed_data';

import '../engine/alert_engine.dart';
import '../engine/class_spec.dart';
import '../engine/detection.dart';
import '../engine/geometry.dart';
import '../engine/risk.dart';
import 'preprocess.dart';

/// Id COCO của đèn giao thông.
const int kCocoTrafficLight = 9;

enum TrafficLightColor { red, yellow, green }

/// Câu nói cố định - có trong gói giọng VieNeu (`build_vieneu_voicepack.py`).
const String kRedLightVi = 'Đèn đỏ phía trước. Hãy chờ.';
const String kYellowLightVi = 'Đèn vàng phía trước. Hãy chờ.';
const String kGreenLightVi = 'Đèn xanh phía trước. Hãy nghe xe trước khi qua.';
const String kCrosswalkVi = 'Có thể có vạch qua đường phía trước.';

const String kRedLightEn = 'Red light ahead. Wait.';
const String kYellowLightEn = 'Yellow light ahead. Wait.';
const String kGreenLightEn = 'Green light ahead. Listen for cars before crossing.';
const String kCrosswalkEn = 'There may be a crosswalk ahead.';

/// Mọi câu tiếng Việt của cảnh phố, để gói giọng và test dùng chung một danh sách.
const List<String> kStreetSentencesVi = [
  kRedLightVi,
  kYellowLightVi,
  kGreenLightVi,
  kCrosswalkVi,
];

String trafficLightText(TrafficLightColor c, [String lang = 'vi']) {
  final en = lang.toLowerCase().startsWith('en');
  return switch (c) {
    TrafficLightColor.red => en ? kRedLightEn : kRedLightVi,
    TrafficLightColor.yellow => en ? kYellowLightEn : kYellowLightVi,
    TrafficLightColor.green => en ? kGreenLightEn : kGreenLightVi,
  };
}

/// Sắc độ (0..360), bão hòa và độ sáng (0..1) từ RGB 0..255.
({double h, double s, double v}) _hsv(double r, double g, double b) {
  final mx = math.max(r, math.max(g, b));
  final mn = math.min(r, math.min(g, b));
  final d = mx - mn;
  final v = mx / 255.0;
  final s = mx <= 0 ? 0.0 : d / mx;
  double h;
  if (d <= 1e-6) {
    h = 0;
  } else if (mx == r) {
    h = 60.0 * (((g - b) / d) % 6);
  } else if (mx == g) {
    h = 60.0 * (((b - r) / d) + 2);
  } else {
    h = 60.0 * (((r - g) / d) + 4);
  }
  if (h < 0) h += 360;
  return (h: h, s: s, v: v);
}

/// Đèn trong [box] (tọa độ hiển thị, pixel) đang màu gì, hoặc `null` nếu không chắc.
///
/// Chỉ tính điểm ảnh đang SÁNG và RỰC (đèn phát sáng, khác thân đèn tối và nền trời);
/// màu thắng phải có số điểm tối thiểu và gấp đôi màu đứng sau để tránh đoán bừa.
TrafficLightColor? classifyTrafficLight(RawFrame frame, Box box) {
  if (!frame.isUsable || box.w < 4 || box.h < 8) return null;
  const cols = 14;
  const rows = 24;
  final x0 = box.x1 + box.w * 0.10;
  final y0 = box.y1 + box.h * 0.08;
  final w = box.w * 0.80;
  final h = box.h * 0.84;
  final rgb = Float64List(3);
  var red = 0;
  var yellow = 0;
  var green = 0;
  for (var j = 0; j < rows; j++) {
    for (var i = 0; i < cols; i++) {
      final px = x0 + w * (i + 0.5) / cols;
      final py = y0 + h * (j + 0.5) / rows;
      sampleDisplayPixel(frame, px, py, rgb);
      final c = _hsv(rgb[0], rgb[1], rgb[2]);
      if (c.v < 0.55 || c.s < 0.35) continue;
      if (c.h <= 18 || c.h >= 340) {
        red++;
      } else if (c.h <= 65) {
        yellow++;
      } else if (c.h >= 80 && c.h <= 185) {
        green++;
      }
    }
  }
  final counts = <(TrafficLightColor, int)>[
    (TrafficLightColor.red, red),
    (TrafficLightColor.yellow, yellow),
    (TrafficLightColor.green, green),
  ]..sort((a, b) => b.$2.compareTo(a.$2));
  final best = counts[0];
  final second = counts[1];
  if (best.$2 < 4 || best.$2 < second.$2 * 2) return null;
  return best.$1;
}

/// Khung hình có dải sáng-tối xen kẽ đều đặn theo phương dọc (giống vạch qua đường)?
///
/// Quét 7 cột ở nửa dưới khung hình. Một cột đạt khi có ít nhất 3 dải sáng xen 3 dải
/// tối rõ nét (độ tương phản >= 50/255) và độ dài các dải liền nhau không chênh quá
/// ~2.8 lần (phép chiếu phối cảnh làm dải xa hẹp dần chứ không đổi đột ngột). Cần ít
/// nhất 4/7 cột đạt. Cầu thang, gạch kẻ sọc hay hàng rào vẫn có thể đánh lừa, nên
/// kết quả chỉ dùng để nói "có thể".
bool looksLikeCrosswalk(RawFrame frame) {
  if (!frame.isUsable) return false;
  final dw = frame.displayWidth.toDouble();
  final dh = frame.displayHeight.toDouble();
  if (dw < 64 || dh < 64) return false;
  const samples = 96;
  const columnFractions = [0.20, 0.30, 0.40, 0.50, 0.60, 0.70, 0.80];
  final rgb = Float64List(3);
  final luma = Float64List(samples);
  var passing = 0;
  for (final fx in columnFractions) {
    final x = dw * fx;
    for (var k = 0; k < samples; k++) {
      final y = dh * (0.50 + 0.47 * (k + 0.5) / samples);
      sampleDisplayPixel(frame, x, y, rgb);
      luma[k] = 0.299 * rgb[0] + 0.587 * rgb[1] + 0.114 * rgb[2];
    }
    if (_columnHasStripes(luma)) passing++;
  }
  return passing >= 4;
}

bool _columnHasStripes(Float64List luma) {
  var mean = 0.0;
  for (final v in luma) {
    mean += v;
  }
  mean /= luma.length;

  // Nhị phân hóa có trễ (hysteresis) 12 mức để nhiễu nhỏ không cắt vụn một dải.
  final state = <bool>[];
  var current = luma[0] > mean;
  var brightSum = 0.0;
  var darkSum = 0.0;
  var brightN = 0;
  var darkN = 0;
  for (final v in luma) {
    if (v > mean + 12) {
      current = true;
    } else if (v < mean - 12) {
      current = false;
    }
    state.add(current);
    if (current) {
      brightSum += v;
      brightN++;
    } else {
      darkSum += v;
      darkN++;
    }
  }
  if (brightN == 0 || darkN == 0) return false;
  if (brightSum / brightN - darkSum / darkN < 50) return false;

  final runs = <int>[];
  var len = 1;
  for (var i = 1; i < state.length; i++) {
    if (state[i] == state[i - 1]) {
      len++;
    } else {
      runs.add(len);
      len = 1;
    }
  }
  runs.add(len);
  // Bỏ dải đầu và cuối vì bị khung hình cắt dở.
  if (runs.length < 8) return false;
  final inner = runs.sublist(1, runs.length - 1);
  var regular = 0;
  for (var i = 1; i < inner.length; i++) {
    final ratio = inner[i] / inner[i - 1];
    if (ratio >= 0.35 && ratio <= 2.8) regular++;
  }
  return inner.length >= 6 && regular >= (inner.length - 1) * 0.8;
}

/// Theo dõi cảnh phố xuyên khung hình và quyết định khi nào nói.
///
/// Mỗi sự kiện đi qua ba lớp chống nói oan: bỏ phiếu nhiều khung, cooldown, và
/// bộ lọc mức độ chi tiết giống engine vật cản.
class StreetSceneTracker {
  StreetSceneTracker({
    this.language = 'vi',
    this.voteWindow = 4,
    this.votesNeeded = 2,
    this.repeatLightMs = 12000,
    this.crosswalkCooldownMs = 20000,
    this.lostAfterMs = 3000,
  });

  String language;
  final int voteWindow;
  final int votesNeeded;
  final int repeatLightMs;
  final int crosswalkCooldownMs;
  final int lostAfterMs;

  final List<TrafficLightColor?> _votes = [];
  TrafficLightColor? _lastSpoken;
  int _lastLightSpokenMs = -1 << 30;
  int _lastLightSeenMs = -1 << 30;
  int _crosswalkStreak = 0;
  int _lastCrosswalkMs = -1 << 30;

  /// Quên trạng thái (đầu ca trực mới).
  void reset() {
    _votes.clear();
    _lastSpoken = null;
    _lastLightSpokenMs = -1 << 30;
    _lastLightSeenMs = -1 << 30;
    _crosswalkStreak = 0;
    _lastCrosswalkMs = -1 << 30;
  }

  /// Xử lý một khung hình. `minTier` lấy từ độ chi tiết người dùng chọn.
  List<Alert> update({
    required RawFrame frame,
    required List<RawDetection> detections,
    required int tMs,
    Tier minTier = Tier.warning,
  }) {
    final out = <Alert>[];
    final light = _updateLight(frame, detections, tMs);
    if (light != null && Tier.warning.rank >= minTier.rank) out.add(light);
    final walk = _updateCrosswalk(frame, tMs);
    if (walk != null && Tier.warning.rank >= minTier.rank) out.add(walk);
    return out;
  }

  Alert? _updateLight(RawFrame frame, List<RawDetection> detections, int tMs) {
    RawDetection? best;
    for (final d in detections) {
      if (getSpec(d.cocoId).key != 'traffic_light' || d.conf < 0.4) continue;
      if (best == null || d.box.h > best.box.h) best = d;
    }
    if (best == null) {
      if (tMs - _lastLightSeenMs > lostAfterMs) {
        // đèn đã ra khỏi khung: lần sau thấy lại phải được báo như mới
        _votes.clear();
        _lastSpoken = null;
      }
      return null;
    }
    _lastLightSeenMs = tMs;
    _votes.add(classifyTrafficLight(frame, best.box));
    while (_votes.length > voteWindow) {
      _votes.removeAt(0);
    }

    // Ưu tiên màu của phiếu MỚI NHẤT: đèn vừa đổi thì phải báo ngay khi màu mới đủ
    // phiếu, không chờ màu cũ trôi hết khỏi cửa sổ bỏ phiếu.
    TrafficLightColor? stable;
    final latest = _votes.lastWhere((v) => v != null, orElse: () => null);
    final order = <TrafficLightColor>[
      ?latest,
      ...TrafficLightColor.values.where((c) => c != latest),
    ];
    for (final c in order) {
      final n = _votes.where((v) => v == c).length;
      if (n >= votesNeeded) {
        stable = c;
        break;
      }
    }
    if (stable == null) return null;

    final changed = stable != _lastSpoken;
    final repeat = tMs - _lastLightSpokenMs >= repeatLightMs;
    if (!changed && !repeat) return null;
    _lastSpoken = stable;
    _lastLightSpokenMs = tMs;
    return Alert(
      key: 'street_light',
      kind: kindStreet,
      text: trafficLightText(stable, language),
      tier: Tier.warning,
      zone: Zone.center,
      band: Band.ignore,
      meters: 3.0,
      risk: 0.0,
      preempt: false,
      tMs: tMs,
    );
  }

  Alert? _updateCrosswalk(RawFrame frame, int tMs) {
    if (tMs - _lastCrosswalkMs < crosswalkCooldownMs) {
      _crosswalkStreak = 0;
      return null;
    }
    if (looksLikeCrosswalk(frame)) {
      _crosswalkStreak++;
    } else {
      _crosswalkStreak = 0;
    }
    if (_crosswalkStreak < 3) return null;
    _crosswalkStreak = 0;
    _lastCrosswalkMs = tMs;
    return Alert(
      key: 'street_crosswalk',
      kind: kindStreet,
      text: language.toLowerCase().startsWith('en') ? kCrosswalkEn : kCrosswalkVi,
      tier: Tier.warning,
      zone: Zone.center,
      band: Band.ignore,
      meters: 3.0,
      risk: 0.0,
      preempt: false,
      tMs: tMs,
    );
  }
}
