/// Chấm điểm rủi ro và phân mức cảnh báo.
///
///     R = 0.35*danger + 0.25*proximity + 0.20*approach + 0.15*center + 0.05*persistence
///
/// Ghi đè: TTC < 2.0 s thì ép lên CRITICAL bất kể R. Port từ
/// `vision/risk.py` của oracle Python, đối chiếu bằng `risk.jsonl.gz`.
library;

import 'dart:math' as math;

import 'class_spec.dart';
import 'geometry.dart';
import 'round.dart';

const double wDanger = 0.35;
const double wProximity = 0.25;
const double wApproach = 0.20;
const double wCenter = 0.15;
const double wPersist = 0.05;

const double tierCriticalThreshold = 0.70;
const double tierWarningThreshold = 0.45;
const double tierInfoThreshold = 0.25;

const double ttcCriticalS = 2.0;
const double ttcStopS = 1.5;

/// Tốc độ lại gần tối đa quy chuẩn để chuẩn hoá thành phần approach (m/s).
const double approachNorm = 1.5;

enum Tier {
  none,
  info,
  warning,
  critical;

  /// Thứ tự mức - trùng index nên rank = index (Python dùng map giá trị).
  int get rank => index;

  static Tier parse(String s) => Tier.values.firstWhere(
    (t) => t.name == s,
    orElse: () => Tier.none,
  );
}

const Map<String, double> sensitivityMult = {
  'low': 1.15,
  'medium': 1.0,
  'high': 0.85,
};

/// Một ứng viên cảnh báo trước khi vào debounce.
class RiskInput {
  const RiskInput({
    required this.spec,
    required this.band,
    required this.zone,
    required this.meters,
    required this.closingSpeed,
    required this.ageS,
    required this.group,
    this.confidence = 0.7,
    this.overhead = false,
  });

  final ClassSpec spec;
  final Band band;
  final Zone zone;
  final double meters;

  /// Tốc độ đóng khoảng cách, dương = đang lại gần (m/s); null nếu chưa đủ dữ liệu.
  final double? closingSpeed;
  final double ageS;
  final MotionGroup group;
  final double confidence;
  final bool overhead;
}

class RiskResult {
  const RiskResult(this.tier, this.risk, this.ttc);

  final Tier tier;
  final double risk;
  final double? ttc;
}

double proximityTerm(double meters) {
  if (meters <= 0) return 1.0;
  return math.max(0.0, 1.0 - math.min(meters, maxRangeM) / maxRangeM);
}

double centerWeight(Zone zone) => zone == Zone.center ? 1.0 : 0.6;

Tier tierOf(double risk, {String sensitivity = 'medium'}) {
  final k = sensitivityMult[sensitivity] ?? 1.0;
  if (risk >= tierCriticalThreshold * k) return Tier.critical;
  if (risk >= tierWarningThreshold * k) return Tier.warning;
  if (risk >= tierInfoThreshold * k) return Tier.info;
  return Tier.none;
}

double scoreOf(RiskInput r) {
  var approach = 0.0;
  final speed = r.closingSpeed;
  if (speed != null && speed > 0) {
    approach = math.min(speed / approachNorm, 1.0);
  }
  final persist = math.min(r.ageS / 3.0, 1.0);
  // vật không di chuyển mà mình cũng không tiến lại thì không có "approach"
  final risk =
      wDanger * r.spec.danger +
      wProximity * proximityTerm(r.meters) +
      wApproach * approach +
      wCenter * centerWeight(r.zone) +
      wPersist * persist;
  return round3(math.max(0.0, math.min(risk, 1.0)));
}

double? ttcSeconds(double meters, double? closingSpeed) {
  final v = closingSpeed;
  if (v == null || v <= 0.05) return null;
  return meters / math.max(v, 0.05);
}

/// (tier, risk, ttc) - toàn bộ nhánh ghi đè đều phải khớp Python.
RiskResult evaluate(RiskInput r, {String sensitivity = 'medium'}) {
  if (r.band == Band.ignore) return const RiskResult(Tier.none, 0.0, null);
  // lớp bị tắt hoặc nhóm IGNORE: không có rủi ro
  if (r.group == MotionGroup.ignored || r.spec.danger <= 0.0) {
    return const RiskResult(Tier.none, 0.0, null);
  }
  final risk = scoreOf(r);
  var tier = tierOf(risk, sensitivity: sensitivity);
  final ttc = ttcSeconds(r.meters, r.closingSpeed);
  if (r.group == MotionGroup.moving && ttc != null && ttc < ttcCriticalS) {
    tier = Tier.critical;
    return _finalise(tier, math.max(risk, 0.85), ttc, r);
  }
  return _finalise(tier, risk, ttc, r);
}

RiskResult _finalise(Tier tier, double risk, double? ttc, RiskInput r) {
  // độ tin cậy khoảng cách thấp -> không dám lên CRITICAL
  if (tier == Tier.critical && r.confidence < 0.5) tier = Tier.warning;
  // vật rất gần và nguy hiểm cao luôn phải lên tiếng
  if (r.band == Band.near &&
      r.spec.danger >= 0.9 &&
      tier.rank < Tier.warning.rank) {
    tier = Tier.warning;
  }
  return RiskResult(tier, risk, ttc);
}
