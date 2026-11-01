"""Test ngôn ngữ cảnh báo: độ dài, tính nhất quán, và các cấm kỵ an toàn."""
from __future__ import annotations

import pytest

from app.alerting.phrasing import (CLEAR_VI, DISCLAIMER_VI, DISCLAIMER_EN, Subject,
                                   alert_text, budget_of, clear_text, limit_for, summarize,
                                   within_budget)
from app.vision.classes import MotionGroup, enabled_specs, get_spec_by_key
from app.vision.geometry import Band, Zone
from app.vision.risk import Tier

PERSON = get_spec_by_key("person")
MOTO = get_spec_by_key("motorcycle")
CHAIR = get_spec_by_key("chair")


def subj(spec, zone=Zone.CENTER, band=Band.MID, tier=Tier.WARNING, meters=2.0,
         closing=False, overhead=False) -> Subject:
    return Subject.from_parts(spec, zone, band, tier, meters, closing, overhead)


# ------------------------------------------------------------------ định dạng câu
def test_vietnamese_warning_structure():
    t = alert_text(subj(PERSON), "vi")
    assert t == "Cẩn thận. Người phía trước, cách hai bước."


def test_critical_has_stop_lead():
    t = alert_text(subj(MOTO, Zone.CENTER, Band.NEAR, Tier.CRITICAL, 1.0, closing=True), "vi")
    assert t.startswith("Dừng lại.")
    assert "đang tới rất nhanh" in t


def test_info_omits_distance():
    t = alert_text(subj(CHAIR, Zone.RIGHT, Band.FAR, Tier.INFO, 5.0), "vi")
    assert "phía xa" not in t
    assert "bên phải" in t


def test_english_structure():
    t = alert_text(subj(PERSON, Zone.LEFT, Band.MID, Tier.WARNING), "en")
    assert t == "Careful. Person on your left two steps away."


@pytest.mark.parametrize("spec,zone,band,tier,closing", [
    (PERSON, Zone.CENTER, Band.NEAR, Tier.CRITICAL, True),
    (MOTO, Zone.LEFT, Band.MID, Tier.WARNING, False),
    (CHAIR, Zone.RIGHT, Band.FAR, Tier.INFO, False),
    (PERSON, Zone.CENTER, Band.MID, Tier.WARNING, False),
])
def test_speech_budget_is_respected_in_both_languages(spec, zone, band, tier, closing):
    """Tiếng Việt tính âm tiết, tiếng Anh tính từ - vượt ngân sách là lỗi thiết kế."""
    for lang in ("vi", "en"):
        text = alert_text(subj(spec, zone, band, tier, 2.0, closing), lang)
        assert within_budget(text, lang), f"{lang} {limit_for(lang)}: {text}"


def test_longest_possible_sentence_still_fits():
    """Kịch bản dài nhất: mào đầu + vật trên cao + hướng + khoảng cách."""
    s = Subject("tv_monitor", "tivi", "TV", Zone.LEFT, Band.MID, Tier.CRITICAL, 2.0,
                closing=True, overhead=True, low=False)
    for lang in ("vi", "en"):
        text = alert_text(s, lang)
        assert within_budget(text, lang), text


def test_overhead_prefix():
    t = alert_text(subj(PERSON, Zone.CENTER, Band.MID, Tier.WARNING, overhead=True), "vi")
    assert "trên cao" in t


def test_low_object_near_gets_prefix():
    """Vật thấp sát chân dễ vấp -> phải nói rõ là 'vật thấp'."""
    t = alert_text(subj(CHAIR, Zone.CENTER, Band.NEAR, Tier.WARNING, 1.0), "vi")
    assert "Vật thấp" in t


def test_sentences_end_with_period_for_tts():
    for tier in (Tier.INFO, Tier.WARNING, Tier.CRITICAL):
        t = alert_text(subj(PERSON, Zone.CENTER, Band.MID, tier), "vi")
        assert t.endswith(".")


# ------------------------------------------------------------------ cấm kỵ an toàn
@pytest.mark.parametrize("forbidden", ["an toàn", "không có gì", "yên tâm", "safe", "clear path"])
def test_never_claims_safety(forbidden):
    for spec, tier in [(PERSON, Tier.INFO), (MOTO, Tier.CRITICAL), (CHAIR, Tier.WARNING)]:
        for lang in ("vi", "en"):
            text = alert_text(subj(spec, tier=tier), lang).lower()
            assert forbidden not in text


def test_disclaimer_mentions_cane_and_limits_promise():
    d = DISCLAIMER_VI.lower()
    assert "gậy" in d and "không đảm bảo an toàn" in d


def test_clear_text_is_minimal():
    assert clear_text("vi") == CLEAR_VI == "Đã qua."
    assert len(clear_text("en").split()) <= 2


# ------------------------------------------------------------------ truy vấn tổng hợp
def test_summarize_lists_up_to_three_by_priority():
    items = [subj(PERSON, Zone.CENTER, Band.MID, Tier.CRITICAL, 1.2),
             subj(MOTO, Zone.LEFT, Band.NEAR, Tier.WARNING, 1.0),
             subj(CHAIR, Zone.RIGHT, Band.FAR, Tier.INFO, 5.0),
             subj(PERSON, Zone.RIGHT, Band.FAR, Tier.INFO, 5.5)]
    out = summarize(items, "vi")
    assert out.startswith("Ba vật cản:")
    assert "người" in out and "xe máy" in out and "ghế" in out
    assert "5.5" not in out


def test_summarize_empty_scene_is_explicit():
    assert summarize([], "vi") == "Không thấy vật cản."
    assert summarize([], "en") == "No obstacles found."


def test_summarize_counts_match_item_number():
    assert summarize([subj(PERSON)], "vi").startswith("Một vật cản:")
    assert summarize([subj(PERSON), subj(CHAIR)], "vi").startswith("Hai vật cản:")


def test_unknown_language_falls_back_to_vietnamese():
    t = alert_text(subj(PERSON), "fr")
    assert "phía trước" in t


# ------------------------------------------------------------------ bất biến câu nói
# Máy duyệt toàn bộ không gian câu thay vì vài ví dụ hand-picked: bug cắt chữ
# (_trim ăn mất "nhanh" trong "đang tới rất nhanh") chỉ lộ ra ở tổ hợp hiếm.
_ENDINGS_VI = ("rất nhanh", "đang tới", "rất gần", "hai bước", "phía xa",
               "phía trước", "bên trái", "bên phải")
_ENDINGS_EN = ("fast", "approaching", "close", "away", "ahead", "left", "right")
_ZONE_VI = ("phía trước", "bên trái", "bên phải")
_ZONE_EN = ("ahead", "on your left", "on your right")
_BAND_VI = ("rất gần", "cách hai bước", "phía xa")
_BAND_EN = ("very close", "two steps away", "far ahead")


def _every_combo():
    """Mọi lớp được cảnh báo × mức × hướng × dải × chuyển động × trên cao."""
    for spec in enabled_specs():
        for tier in (Tier.INFO, Tier.WARNING, Tier.CRITICAL):
            for zone in Zone:
                for band in (Band.NEAR, Band.MID, Band.FAR):
                    for closing in (False, True):
                        for overhead in (False, True):
                            meters = {Band.NEAR: 1.0, Band.MID: 2.2, Band.FAR: 5.0}[band]
                            yield Subject(spec.key, spec.vi, spec.en, zone, band, tier,
                                          meters, closing, overhead, spec.low_obstacle)


@pytest.mark.parametrize("lang", ["vi", "en"])
def test_no_sentence_is_cut_or_overlong(lang):
    endings = _ENDINGS_EN if lang == "en" else _ENDINGS_VI
    zones = _ZONE_EN if lang == "en" else _ZONE_VI
    bands = _BAND_EN if lang == "en" else _BAND_VI
    n = 0
    for s in _every_combo():
        t = alert_text(s, lang)
        n += 1
        assert t.endswith("."), t
        assert within_budget(t, lang), f"{lang}: {t}"
        assert any(z in t for z in zones), f"mất hướng: {t}"
        # câu phải kết thúc bằng một cụm trọn nghĩa, không phải chữ bị cắt giữa chừng
        assert any(t.rstrip(".").endswith(e) for e in endings), f"cụt hơi: {t}"
        if s.tier is Tier.CRITICAL:
            assert t.startswith(("Dừng lại.", "Stop.")), t
        if s.overhead:
            assert ("Overhead" if lang == "en" else "trên cao") in t, t
        if s.tier is Tier.INFO:
            assert not any(b in t for b in bands), f"INFO không được nói khoảng cách: {t}"
    assert n > 800, "không gian câu quá nhỏ, tổ hợp duyệt bị thiếu"


def test_vietnamese_sentences_never_leak_english_class_names():
    """Câu tiếng Việt chỉ được dùng tên tiếng Việt của lớp đang bật.

    Bug cũ: id 26 (handbag -> "túi xách") và id 62 (lớp IGNORE, tên "handbag")
    trùng key, nên lọc theo key nhặt luôn lớp IGNORE vào câu tiếng Việt.
    Kiểm ở tầng registry vì "tivi"/"laptop" là từ mượn ASCII hợp lệ.
    """
    loanwords = {"tivi", "laptop", "con voi", "va li"}
    bad = [s.key for s in enabled_specs() if s.vi.isascii() and s.vi not in loanwords]
    assert not bad, f"lớp không có tên tiếng Việt: {bad}"
    assert all(s.group is not MotionGroup.IGNORE for s in enabled_specs())
    t = alert_text(Subject("handbag", "túi xách", "handbag", Zone.CENTER,
                           Band.MID, Tier.WARNING, 2.0), "vi").lower()
    assert "túi xách" in t and "handbag" not in t, t

