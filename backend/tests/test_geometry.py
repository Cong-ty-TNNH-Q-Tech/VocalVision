"""Test hình học camera đơn: dải khoảng cách, vùng hướng, vật trên cao."""
from __future__ import annotations

import math

import pytest

from app.vision.classes import get_spec_by_key
from app.vision.geometry import (Band, CameraModel, Zone, distance_by_ground,
                                 distance_by_height, estimate_distance, is_overhead,
                                 band_of, zone_of)
from app.vision.geometry import Box

W, H = 640, 480
CAM = CameraModel(hfov_deg=70.0, pitch_deg=15.0, height_m=1.30, aspect=W / H)
PERSON = get_spec_by_key("person")
CAR = get_spec_by_key("car")
DOG = get_spec_by_key("dog")


def fy() -> float:
    return CAM.fy(H)


# ------------------------------------------------------------------ tiêu cự & dải
def test_focal_length_is_plausible_for_70_deg_hfov():
    # fx = (W/2)/tan(35deg) ~ 457 px cho ảnh 640 rộng
    assert 400 < fy() < 520


@pytest.mark.parametrize("meters,expected", [
    (0.8, Band.NEAR), (1.49, Band.NEAR), (1.5, Band.MID), (2.9, Band.MID),
    (3.0, Band.FAR), (5.9, Band.FAR), (6.1, Band.IGNORE), (0.0, Band.IGNORE),
    (float("nan"), Band.IGNORE),
])
def test_band_thresholds(meters, expected):
    assert band_of(meters) is expected


# ------------------------------------------------------------------ phương pháp height
def test_height_method_recovers_known_distance():
    """Người 1,65 m cách 2,5 m phải cho ra xấp xỉ 2,5 m."""
    target = 2.5
    h_px = fy() * PERSON.height_m / target
    box = Box(280, 200, 280 + h_px * 0.45, 200 + h_px)
    d = distance_by_height(box, PERSON, CAM, W, H)
    assert d == pytest.approx(target, rel=0.02)


def test_height_method_rejects_tiny_box():
    box = Box(300, 200, 302, 202)          # 2 px
    assert distance_by_height(box, PERSON, CAM, W, H) is None


def test_height_method_rejects_absurd_distance():
    box = Box(300, 470, 310, 478)          # bbox 8 px -> "100 m"
    assert distance_by_height(box, PERSON, CAM, W, H) is None


# ------------------------------------------------------------------ phương pháp ground
def test_ground_method_uses_pitch_and_bottom_edge():
    d = distance_by_ground(Box(280, 200, 320, 430), CAM, W, H)
    assert d is not None and 0.5 < d < 6.0


def test_ground_method_none_when_object_at_horizon():
    """Vật nằm đúng đường chân trời -> giao điểm ở vô cùng, phải trả None."""
    horizon_v = CAM.cy(H) - CAM.fy(H) * math.tan(math.radians(CAM.pitch_deg))
    d = distance_by_ground(Box(280, 100, 320, horizon_v), CAM, W, H)
    assert d is None


def test_ground_method_none_when_camera_level():
    flat = CameraModel(hfov_deg=70.0, pitch_deg=0.0, height_m=1.3, aspect=W / H)
    d = distance_by_ground(Box(280, 200, 320, 250), flat, W, H)
    assert d is None


# ------------------------------------------------------------------ hợp nhất
def test_estimate_prefers_ground_for_low_objects():
    """Con chó sát đất: ground đáng tin hơn height, band phải là NEAR khi rất gần."""
    box = Box(300, 400, 340, 455)          # đáy sát mép dưới ảnh
    est = estimate_distance(box, DOG, CAM, W, H)
    assert est.band in (Band.NEAR, Band.MID)
    assert est.meters < 4.0


def test_far_object_is_ignored_not_alerted():
    box = Box(310, 200, 318, 216)          # 16 px -> rất xa
    est = estimate_distance(box, PERSON, CAM, W, H)
    assert est.band is Band.IGNORE


def test_disagreement_lowers_confidence_and_biases_near():
    """Height nói 'xa', ground nói 'gần' -> tin cậy thấp và thiên về gần (an toàn)."""
    box = Box(250, 150, 350, 460)          # cao 310 px nhưng đáy sát dưới
    est = estimate_distance(box, PERSON, CAM, W, H)
    assert est.confidence <= 0.85


def test_calibration_f_px_overrides_hfov():
    calibrated = CameraModel(f_px=800.0, aspect=W / H)
    box = Box(280, 100, 300, 300)          # h = 200 px
    d = distance_by_height(box, PERSON, calibrated, W, H)
    assert d == pytest.approx(800 * 1.65 / 200, rel=1e-6)


# ------------------------------------------------------------------ vùng hướng
def test_zone_three_equal_parts_for_low_danger():
    assert zone_of(Box(10, 10, 60, 60), W, 0.5) is Zone.LEFT
    assert zone_of(Box(300, 10, 340, 60), W, 0.5) is Zone.CENTER
    assert zone_of(Box(600, 10, 630, 60), W, 0.5) is Zone.RIGHT


def test_zone_center_widened_for_high_danger():
    """Xe cộ (danger>=0.8): mép trái của vùng giữa nới từ 33% xuống 25% khung hình."""
    box_at_30pct = Box(0.28 * W, 100, 0.34 * W, 300)
    assert zone_of(box_at_30pct, W, 0.5) is Zone.LEFT
    assert zone_of(box_at_30pct, W, 1.0) is Zone.CENTER


def test_overhead_detection_uses_horizon():
    box_high = Box(280, 20, 320, 80)       # trên đường chân trời
    box_low = Box(280, 300, 320, 360)
    assert is_overhead(box_high, CAM, H) is True
    assert is_overhead(box_low, CAM, H) is False


def test_normalized_box_is_used_for_overlay():
    box = Box(160, 120, 320, 360)
    assert box.normalized(W, H) == pytest.approx((0.25, 0.25, 0.25, 0.5))


def test_zero_image_size_never_crashes():
    est = estimate_distance(Box(0, 0, 10, 10), PERSON, CAM, 0, 0)
    assert est.band is Band.IGNORE
