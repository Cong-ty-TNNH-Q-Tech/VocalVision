"""Sinh câu cảnh báo bằng giọng nói (tiếng Việt / tiếng Anh).

Nguyên tắc đặc tả §7.1: ngắn - nhất quán - không tạo cảm giác an toàn giả.
Mỗi câu tối đa ``MAX_WORDS`` từ vì TTS là kênh tuần tự (~150 ms/từ).
"""
from __future__ import annotations

from dataclasses import dataclass

from ..vision.classes import ClassSpec
from ..vision.geometry import Band, Zone
from ..vision.risk import Tier

MAX_WORDS = 7
#: Tiếng Việt tính theo âm tiết (TTS đọc mỗi âm tiết ~110-140 ms), tiếng Anh theo từ.
MAX_SYLLABLES_VI = 12
MAX_WORDS_EN = 9

_ZONE_VI = {Zone.LEFT: "bên trái", Zone.RIGHT: "bên phải", Zone.CENTER: "phía trước"}
_ZONE_EN = {Zone.LEFT: "on your left", Zone.RIGHT: "on your right", Zone.CENTER: "ahead"}

#: cách nói khoảng cách theo dải, dùng đơn vị "bước" cho người khiếm thị dễ hình dung
_BAND_VI = {Band.NEAR: "rất gần", Band.MID: "cách hai bước", Band.FAR: "phía xa", Band.IGNORE: ""}
_BAND_EN = {Band.NEAR: "very close", Band.MID: "two steps away", Band.FAR: "far ahead", Band.IGNORE: ""}

#: từ mào đầu cho từng mức - thống nhất để người dùng phản xạ theo
_LEAD_VI = {Tier.CRITICAL: "Dừng lại.", Tier.WARNING: "Cẩn thận.", Tier.INFO: "", Tier.NONE: ""}
_LEAD_EN = {Tier.CRITICAL: "Stop.", Tier.WARNING: "Careful.", Tier.INFO: "", Tier.NONE: ""}

CLEAR_VI = "Đã qua."
CLEAR_EN = "Cleared."
HEARTBEAT_VI = ""          # nhịp tim là âm hiệu, không phải lời nói
NO_VISION_VI = "Không thấy vật cản."
NO_VISION_EN = "No obstacles found."
DISCLAIMER_VI = ("Ứng dụng chỉ hỗ trợ nhận biết, không đảm bảo an toàn. "
                 "Gậy vẫn là công cụ chính.")
DISCLAIMER_EN = "This app only adds awareness. It does not guarantee safety. Keep using your cane."


@dataclass(frozen=True)
class Subject:
    """Một ứng viên cảnh báo, đã qua RiskEngine."""
    key: str
    name_vi: str
    name_en: str
    zone: Zone
    band: Band
    tier: Tier
    meters: float
    closing: bool = False
    overhead: bool = False
    low: bool = False

    @classmethod
    def from_parts(cls, spec: ClassSpec, zone: Zone, band: Band, tier: Tier,
                   meters: float, closing: bool = False, overhead: bool = False) -> "Subject":
        return cls(spec.key, spec.vi, spec.en, zone, band, tier, meters, closing, overhead,
                   spec.low_obstacle)

    @property
    def display_name(self) -> str:
        return self.name_vi


def _cap(word: str) -> str:
    return word[:1].upper() + word[1:] if word else word


def budget_of(text: str, lang: str = "vi") -> int:
    """Độ dài câu theo đúng đơn vị mà TTS tốn thời gian đọc."""
    return len(text.split())


def limit_for(lang: str) -> int:
    return MAX_WORDS_EN if (lang or "vi").lower().startswith("en") else MAX_SYLLABLES_VI


def within_budget(text: str, lang: str = "vi") -> bool:
    return budget_of(text, lang) <= limit_for(lang)


def alert_text(s: Subject, lang: str = "vi") -> str:
    """Một vật cản -> một câu. Thứ tự từ cố định: [mào đầu] [tên] [hướng] [khoảng cách]."""
    lang = (lang or "vi").lower()
    en = lang.startswith("en")
    zone_map, band_map = (_ZONE_EN, _BAND_EN) if en else (_ZONE_VI, _BAND_VI)
    lead = (_LEAD_EN if en else _LEAD_VI).get(s.tier, "")

    name = (s.name_en if en else s.name_vi)
    if s.overhead:
        name = ("Overhead " + name) if en else ("vật cản trên cao, " + name)
    elif s.low and s.band is Band.NEAR:
        name = ("Low " + name) if en else ("vật thấp, " + name)

    parts: list[str] = []
    if lead:
        parts.append(lead)
    if en:
        body = _cap(name) + " " + zone_map[s.zone]
        if s.tier is not Tier.INFO:
            body += " " + band_map[s.band]
        if s.closing and s.tier is Tier.CRITICAL:
            body += " approaching"
        parts.append(body.strip())
    else:
        if s.tier is Tier.CRITICAL and s.closing:
            parts.append(f"{name} {zone_map[s.zone]}, đang tới rất nhanh")
        else:
            chunk = f"{name} {zone_map[s.zone]}"
            if s.tier is not Tier.INFO and band_map[s.band]:
                chunk += f", {band_map[s.band]}"
            parts.append(_cap(chunk))
    text = " ".join(p for p in parts if p).strip()
    return _trim(_ensure_period(text), limit_for(lang))


def _ensure_period(text: str) -> str:
    """Dấu chấm cuối câu giúp TTS ngắt hơi, không đọc liền một mạch."""
    text = text.strip()
    if not text:
        return text
    if text[-1] not in ".!?":
        return text + "."
    return text


def clear_text(lang: str = "vi") -> str:
    return CLEAR_EN if (lang or "").lower().startswith("en") else CLEAR_VI


def summarize(subjects: list[Subject], lang: str = "vi", limit: int = 3) -> str:
    """Trả lời truy vấn 'quanh tôi có gì': tối đa 3 vật, gộp 1 câu."""
    if not subjects:
        return NO_VISION_EN if (lang or "").lower().startswith("en") else NO_VISION_VI
    top = sorted(subjects, key=lambda s: (-s.tier.rank, s.meters))[:limit]
    en = (lang or "vi").lower().startswith("en")
    frags = []
    for s in top:
        zone_map, band_map = (_ZONE_EN, _BAND_EN) if en else (_ZONE_VI, _BAND_VI)
        name = s.name_en if en else s.name_vi
        frags.append(f"{name} {zone_map[s.zone]} {band_map[s.band]}".strip())
    n = len(frags)
    if en:
        text = f"{n} object" + ("s" if n > 1 else "") + ": " + "; ".join(frags)
    else:
        text = f"{_vi_count(n)} vật cản: " + "; ".join(frags)
    return _ensure_period(text)


def _vi_count(n: int) -> str:
    return {1: "Một", 2: "Hai", 3: "Ba"}.get(n, str(n))


def _trim(text: str, limit: int) -> str:
    """Phao cuối: không câu nào được vượt ngân sách lời nói.

    Tiếng Việt cắt theo âm tiết nên chỉ mất phần đuôi (thông tin khoảng cách),
    không bao giờ mất mào đầu hay tên vật.
    """
    words = text.split()
    if len(words) <= limit:
        return text
    return _ensure_period(" ".join(words[:limit]))
