"""Test bộ máy cảnh báo: debounce, cooldown, escalation, ngân sách lời nói.

Dùng đồng hồ giả và detection nhân tạo -> chạy trong mili giây, không cần torch.
"""
from __future__ import annotations

import pytest

from app.alerting.engine import (AlertEngine, KIND_ALERT, KIND_CLEAR, KIND_DISCLAIMER,
                                 KIND_SUMMARY)
from app.alerting.phrasing import within_budget
from app.session.models import COOLDOWN_MS, GuardSettings
from app.vision.geometry import CameraModel, Zone
from app.vision.risk import Tier
from tests.conftest import IMG_H, IMG_W, det, make_settings, person_box_at

STEP = 500
CAM = CameraModel(hfov_deg=70.0, pitch_deg=15.0, height_m=1.30, aspect=IMG_W / IMG_H)


def eng(**kw) -> AlertEngine:
    kw.setdefault("camera", CAM)
    settings = make_settings(**kw)
    e = AlertEngine(settings, cooldown=COOLDOWN_MS, clock=lambda: 0)
    e.disclaimer_pending = False
    return e


def person_at(height_px: float, cx: float = 320.0, bottom: float = 440.0, track_id=7):
    x1, y1, x2, y2 = person_box_at(cx, bottom, height_px)
    return det(0, x1, y1, x2, y2, conf=0.92, track_id=track_id)


def feed(e: AlertEngine, dets, t_ms: int, **kw):
    return e.process(list(dets), IMG_W, IMG_H, t_ms=t_ms, **kw)


# ------------------------------------------------------------------ spam control
def test_steady_object_alerts_once_per_cooldown():
    """Một người đứng yên giữa tầm: chỉ được nói lại mỗi 5 s (WARNING)."""
    e = eng()
    out = []
    for i in range(24):                      # 12 s, cách nhau 500 ms
        r = feed(e, [person_at(300)], i * STEP)
        out.extend(r.alerts)
    kinds = [a for a in out if a.kind == KIND_ALERT]
    assert len(kinds) == 3, [a.text for a in kinds]
    assert all(a.tier is Tier.WARNING for a in kinds)


def test_alert_text_fits_speech_budget():
    e = eng()
    r = feed(e, [person_at(300)], 0)
    assert len(r.alerts) == 1
    text = r.alerts[0].text
    assert within_budget(text, "vi"), text
    assert any(w in text for w in ("phía trước", "bên trái", "bên phải"))


def test_speech_budget_one_alert_per_frame_when_not_critical():
    """Hai vật cùng WARNING trong một khung -> chỉ một câu được phát (kênh giọng nối tiếp)."""
    e = eng()
    dets = [person_at(300, cx=320, track_id=1),
            det(2, 40, 250, 150, 420, conf=0.9, track_id=2)]
    r = feed(e, dets, 0)
    assert len([a for a in r.alerts if a.tier is not Tier.CRITICAL]) <= 1


def test_escalation_bypasses_cooldown_and_rate_limit():
    """Vật lớn nhanh (lại gần) trong 250 ms phải vượt qua cooldown 5 s."""
    e = eng()
    heights = [150, 190, 240, 300]
    seen = []
    for i, h in enumerate(heights):
        r = feed(e, [person_at(h)], i * 250)
        seen.extend(r.alerts)
    assert seen, "phải có ít nhất một cảnh báo"
    assert seen[-1].tier.rank >= Tier.WARNING.rank
    assert seen[-1].t_ms - seen[0].t_ms < COOLDOWN_MS[Tier.WARNING]


def test_critical_is_flagged_preempt():
    """Ô tô áp sát nhanh -> CRITICAL và preempt=True để app chen ngang TTS."""
    e = eng()
    dets = [det(2, 250, 150, 400, 430, conf=0.95, track_id=11)]
    first = feed(e, dets, 0)
    dets2 = [det(2, 220, 110, 430, 440, conf=0.95, track_id=11)]
    second = feed(e, dets2, 250)
    alerts = first.alerts + second.alerts
    assert any(a.preempt and a.tier is Tier.CRITICAL for a in alerts), [a.text for a in alerts]


# ------------------------------------------------------------------ heartbeat & clear
def test_heartbeat_only_once_per_eight_seconds():
    e = eng()
    assert feed(e, [], 0).heartbeat is True
    assert feed(e, [], 3000).heartbeat is False
    assert feed(e, [], 9000).heartbeat is True
    assert feed(e, [], 12000).heartbeat is False


def test_clearance_requires_detailed_and_fires_once():
    e = eng(verbosity="detailed")
    feed(e, [person_at(300)], 0)
    # biến mất
    r1 = feed(e, [], 2000)
    r2 = feed(e, [], 4000)
    clears = [a for r in (r1, r2) for a in r.alerts if a.kind == KIND_CLEAR]
    assert len(clears) == 1
    assert clears[0].text == "Đã qua."


def test_no_clearance_in_standard_mode():
    e = eng(verbosity="standard")
    feed(e, [person_at(300)], 0)
    r = feed(e, [], 2000)
    assert not [a for a in r.alerts if a.kind == KIND_CLEAR]


def test_minimal_verbosity_suppresses_warning():
    e = eng(verbosity="minimal")
    alerts = []
    for i in range(8):
        alerts.extend(feed(e, [person_at(300)], i * 1000).alerts)
    assert not [a for a in alerts if a.kind == KIND_ALERT]


# ------------------------------------------------------------------ filters
def test_disabled_class_produces_nothing():
    e = eng(enabled_keys=["chair"])
    r = feed(e, [person_at(300)], 0)
    assert r.alerts == [] and r.objects == []


def test_noise_class_is_never_tracked():
    e = eng()
    r = feed(e, [det(9, 300, 20, 330, 60, conf=0.99, track_id=21)], 0)   # traffic light
    assert r.objects == []


def test_low_confidence_detection_is_dropped():
    e = eng()
    x1, y1, x2, y2 = person_box_at(320, 440, 300)
    r = feed(e, [det(0, x1, y1, x2, y2, conf=0.10, track_id=31)], 0)
    assert r.objects == []


def test_tiny_far_box_is_dropped_and_counted():
    e = eng()
    r = feed(e, [det(0, 315, 200, 320, 208, conf=0.9, track_id=41)], 0)
    assert r.objects == []
    assert r.dropped >= 1


# ------------------------------------------------------------------ state machine
def test_hysteresis_needs_three_frames_to_lower_tier():
    """Một khung thấp hơn không được hạ mức ngay - chống nhấp nháy cảnh báo."""
    e = eng()
    feed(e, [person_at(300)], 0)
    tr = next(iter(e.tracks.values()))
    tr.tier = Tier.WARNING
    tr.below_streak = 0
    e._apply_hysteresis(tr, Tier.INFO)
    assert tr.tier is Tier.WARNING and tr.below_streak == 1
    e._apply_hysteresis(tr, Tier.INFO)
    assert tr.tier is Tier.WARNING
    e._apply_hysteresis(tr, Tier.INFO)
    assert tr.tier is Tier.INFO and tr.below_streak == 0


def test_hysteresis_raises_immediately():
    e = eng()
    feed(e, [person_at(300)], 0)
    tr = next(iter(e.tracks.values()))
    tr.tier = Tier.INFO
    e._apply_hysteresis(tr, Tier.CRITICAL)
    assert tr.tier is Tier.CRITICAL, "nâng mức phải tức thì, hạ mức mới cần hysteresis"


def test_stale_tracks_are_pruned():
    e = eng()
    feed(e, [person_at(300)], 0)
    assert len(e.tracks) == 1
    feed(e, [], 9000)
    assert len(e.tracks) == 0


def test_describe_returns_one_summary():
    e = eng()
    r = feed(e, [person_at(300)], 0, describe=True)
    assert len(r.alerts) == 1
    assert r.alerts[0].kind == KIND_SUMMARY
    assert "vật cản" in r.alerts[0].text


def test_describe_with_empty_scene_is_explicit():
    e = eng()
    r = feed(e, [], 0, describe=True)
    assert r.alerts[0].text == "Không thấy vật cản."


def test_first_frame_can_carry_disclaimer():
    settings = make_settings(camera=CAM, announce_disclaimer=True)
    e = AlertEngine(settings, cooldown=COOLDOWN_MS, clock=lambda: 0)
    r = e.process([person_at(300)], IMG_W, IMG_H, t_ms=0)
    assert r.alerts[0].kind == KIND_DISCLAIMER
    assert "Gậy" in r.alerts[0].text
    r2 = e.process([person_at(300)], IMG_W, IMG_H, t_ms=2000)
    assert not [a for a in r2.alerts if a.kind == KIND_DISCLAIMER]


def test_objects_are_sorted_by_risk_then_distance():
    e = eng(verbosity="detailed")
    dets = [det(56, 60, 380, 120, 440, conf=0.8, track_id=51),      # ghế, xa, bên trái
            det(3, 250, 140, 400, 430, conf=0.95, track_id=52)]     # xe máy, giữa, gần
    r = feed(e, dets, 0)
    assert r.objects[0].spec_key in ("motorcycle", "car") or r.objects[0].meters < r.objects[-1].meters


def test_reset_clears_everything():
    e = eng()
    feed(e, [person_at(300)], 0)
    e.reset()
    assert e.tracks == {}
    assert e.disclaimer_pending is True


def test_zone_assignment_reaches_the_alert():
    e = eng()
    r = feed(e, [person_at(300, cx=80.0)], 0)      # sát mép trái
    assert r.objects[0].zone is Zone.LEFT
    assert "bên trái" in r.alerts[0].text
