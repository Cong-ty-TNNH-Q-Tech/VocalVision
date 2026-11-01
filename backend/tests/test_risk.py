"""Test chấm điểm rủi ro và phân mức - phần quyết định 'im lặng hay lên tiếng'."""
from __future__ import annotations

import pytest

from app.vision.classes import MotionGroup, get_spec_by_key
from app.vision.geometry import Band, Zone
from app.vision.risk import (TIER_CRITICAL, Tier, evaluate, proximity_term, score_of,
                             tier_of, ttc_seconds, RiskInput)

PERSON = get_spec_by_key("person")
CAR = get_spec_by_key("car")
CHAIR = get_spec_by_key("chair")
LIGHT = get_spec_by_key("traffic_light")


def ri(spec, band=Band.MID, zone=Zone.CENTER, meters=2.0, closing=None,
       age=0.5, conf=0.8, overhead=False) -> RiskInput:
    return RiskInput(spec=spec, band=band, zone=zone, meters=meters, closing_speed=closing,
                     age_s=age, group=spec.group, confidence=conf, overhead=overhead)


# ------------------------------------------------------------------ các thành phần
@pytest.mark.parametrize("meters,expected", [(0.0, 1.0), (3.0, 0.5), (6.0, 0.0), (10.0, 0.0)])
def test_proximity_linear(meters, expected):
    assert proximity_term(meters) == pytest.approx(expected, abs=0.001)


def test_score_stays_in_unit_range():
    s = score_of(ri(CAR, Band.NEAR, Zone.CENTER, 0.9, 3.0, 3.0))
    assert 0.0 <= s <= 1.0


def test_near_car_beats_far_chair():
    near_car = score_of(ri(CAR, Band.NEAR, Zone.CENTER, 1.2))
    far_chair = score_of(ri(CHAIR, Band.FAR, Zone.LEFT, 5.5))
    assert near_car > far_chair + 0.15


def test_approaching_increases_score():
    still = score_of(ri(PERSON, Band.MID, Zone.CENTER, 2.5, None))
    closing = score_of(ri(PERSON, Band.MID, Zone.CENTER, 2.5, 1.2))
    assert closing > still


# ------------------------------------------------------------------ ngưỡng mức
def test_tier_thresholds():
    assert tier_of(TIER_CRITICAL).value == "critical"
    assert tier_of(0.55).value == "warning"
    assert tier_of(0.30).value == "info"
    assert tier_of(0.10).value == "none"


def test_sensitivity_shifts_thresholds():
    """Độ nhạy cao nhân ngưỡng xuống 0.85x -> dễ cảnh báo hơn;
    độ nhạy thấp nhân 1.15x -> nói ít lại, chỉ khi rõ rủi ro."""
    r = 0.45
    assert tier_of(r, "high") is Tier.WARNING        # >= 0.70*0.85=0.595? không -> warning
    assert tier_of(r, "medium") is Tier.WARNING      # >= 0.45
    assert tier_of(r, "low") is Tier.INFO            # < 0.45*1.15=0.5175
    assert tier_of(0.62, "high") is Tier.CRITICAL    # >= 0.595


# ------------------------------------------------------------------ TTC override
def test_ttc_none_when_not_closing():
    assert ttc_seconds(3.0, None) is None
    assert ttc_seconds(3.0, -0.5) is None


def test_ttc_forces_critical_for_vehicle():
    tier, risk, ttc = evaluate(ri(CAR, Band.MID, Zone.CENTER, 4.0, 2.5, 0.2))
    assert ttc == pytest.approx(1.6, abs=0.1)
    assert tier is Tier.CRITICAL


def test_low_confidence_caps_critical_to_warning():
    tier, _risk, _ttc = evaluate(ri(CAR, Band.NEAR, Zone.CENTER, 1.4, 2.0, 0.2, conf=0.4))
    assert tier is Tier.WARNING


def test_ignore_group_never_alerts():
    tier, risk, _ = evaluate(ri(LIGHT, Band.NEAR, Zone.CENTER, 1.0, 3.0))
    assert tier is Tier.NONE and risk == 0.0


def test_band_ignore_never_alerts():
    tier, _risk, _ = evaluate(ri(PERSON, Band.IGNORE, Zone.CENTER, 8.0))
    assert tier is Tier.NONE


def test_very_close_high_danger_at_least_warning():
    """Xe máy sát ngay trước mặt không được phép im lặng chỉ vì thiếu tốc độ."""
    tier, _r, _t = evaluate(ri(CAR, Band.NEAR, Zone.LEFT, 1.2, None, 0.1))
    assert tier.rank >= Tier.WARNING.rank


def test_far_side_chair_is_quiet():
    tier, _r, _t = evaluate(ri(CHAIR, Band.FAR, Zone.RIGHT, 5.8, None, 0.1))
    assert tier.rank <= Tier.INFO.rank
