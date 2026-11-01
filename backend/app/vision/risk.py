"""Chấm điểm rủi ro và phân mức cảnh báo.

Công thức (khớp đặc tả §5.8):

    R = 0.35*danger + 0.25*proximity + 0.20*approach + 0.15*center + 0.05*persistence

Ghi đè: nếu TTC < 2.0 s thì ép lên CRITICAL bất kể R.
Tất cả hàm ở đây thuần tuý, không I/O, để unit test bao phủ được.
"""
from __future__ import annotations

from dataclasses import dataclass
from enum import Enum

from .classes import MAX_RANGE_M, MotionGroup, ClassSpec
from .geometry import Band, Zone

W_DANGER = 0.35
W_PROXIMITY = 0.25
W_APPROACH = 0.20
W_CENTER = 0.15
W_PERSIST = 0.05

TIER_CRITICAL = 0.70
TIER_WARNING = 0.45
TIER_INFO = 0.25

TTC_CRITICAL_S = 2.0
TTC_STOP_S = 1.5
#: tốc độ lại gần tối đa quy chuẩn để chuẩn hoá thành phần approach (m/s)
APPROACH_NORM = 1.5


class Tier(str, Enum):
    NONE = "none"
    INFO = "info"
    WARNING = "warning"
    CRITICAL = "critical"

    @property
    def rank(self) -> int:
        return {"none": 0, "info": 1, "warning": 2, "critical": 3}[self.value]


TIER_ORDER = (Tier.NONE, Tier.INFO, Tier.WARNING, Tier.CRITICAL)

SENSITIVITY_MULT = {"low": 1.15, "medium": 1.0, "high": 0.85}


@dataclass(frozen=True)
class RiskInput:
    spec: ClassSpec
    band: Band
    zone: Zone
    meters: float
    #: tốc độ đóng khoảng cách, dương = đang lại gần (m/s); None nếu chưa đủ dữ liệu
    closing_speed: float | None
    age_s: float
    group: MotionGroup
    confidence: float = 0.7
    overhead: bool = False


def proximity_term(meters: float) -> float:
    if meters <= 0:
        return 1.0
    return max(0.0, 1.0 - min(meters, MAX_RANGE_M) / MAX_RANGE_M)


def center_weight(zone: Zone) -> float:
    return 1.0 if zone is Zone.CENTER else 0.6


def tier_of(risk: float, sensitivity: str = "medium") -> Tier:
    k = SENSITIVITY_MULT.get(sensitivity, 1.0)
    if risk >= TIER_CRITICAL * k:
        return Tier.CRITICAL
    if risk >= TIER_WARNING * k:
        return Tier.WARNING
    if risk >= TIER_INFO * k:
        return Tier.INFO
    return Tier.NONE


def score_of(r: RiskInput) -> float:
    approach = 0.0
    if r.closing_speed and r.closing_speed > 0:
        approach = min(r.closing_speed / APPROACH_NORM, 1.0)
    persist = min(r.age_s / 3.0, 1.0)
    # vật không di chuyển mà mình cũng không tiến lại thì không có "approach"
    risk = (W_DANGER * r.spec.danger
            + W_PROXIMITY * proximity_term(r.meters)
            + W_APPROACH * approach
            + W_CENTER * center_weight(r.zone)
            + W_PERSIST * persist)
    return round(max(0.0, min(risk, 1.0)), 3)


def ttc_seconds(meters: float, closing_speed: float | None) -> float | None:
    if not closing_speed or closing_speed <= 0.05:
        return None
    return meters / max(closing_speed, 0.05)


def evaluate(r: RiskInput, sensitivity: str = "medium") -> tuple[Tier, float, float | None]:
    """Trả về (tier, risk, ttc)."""
    if r.band is Band.IGNORE:
        return Tier.NONE, 0.0, None
    # lớp bị tắt hoặc nhóm IGNORE: không có rủi ro
    if r.group is MotionGroup.IGNORE or r.spec.danger <= 0.0:
        return Tier.NONE, 0.0, None
    risk = score_of(r)
    tier = tier_of(risk, sensitivity)
    ttc = ttc_seconds(r.meters, r.closing_speed)
    if r.group is MotionGroup.DYNAMIC and ttc is not None and ttc < TTC_CRITICAL_S:
        tier = Tier.CRITICAL
        risk = max(risk, 0.85)
    # độ tin cậy khoảng cách thấp -> không dám lên CRITICAL
    if tier is Tier.CRITICAL and r.confidence < 0.5:
        tier = Tier.WARNING
    # vật rất gần và nguy hiểm cao luôn phải lên tiếng
    if r.band is Band.NEAR and r.spec.danger >= 0.9 and tier.rank < Tier.WARNING.rank:
        tier = Tier.WARNING
    return tier, risk, ttc
