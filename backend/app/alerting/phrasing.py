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

#: đuôi câu diễn đạt vật đang tiến lại, theo thứ tự ưu tiên (dài -> ngắn)
_MOTION_VI = ("đang tới rất nhanh", "đang tới")
_MOTION_EN = ("approaching fast", "approaching")
#: tên rút gọn cho những lớp có tên dài hơn 3 âm tiết, chỉ dùng khi câu vượt ngân sách
_SHORT_VI = {"skateboard": "ván trượt"}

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
    """Độ dài câu theo đúng đơn vị mà TTS tốn thời gian đọc.

    Tiếng Việt đếm **âm tiết**: mỗi từ viết rời là một âm tiết, riêng "pa-tin"
    là hai. Tiếng Anh đếm số từ.
    """
    words = text.split()
    if (lang or "vi").lower().startswith("en"):
        return len(words)
    return sum(len(w.split("-")) for w in words)


def limit_for(lang: str) -> int:
    return MAX_WORDS_EN if (lang or "vi").lower().startswith("en") else MAX_SYLLABLES_VI


def within_budget(text: str, lang: str = "vi") -> bool:
    return budget_of(text, lang) <= limit_for(lang)


def alert_text(s: Subject, lang: str = "vi") -> str:
    """Một vật cản -> một câu, luôn trọn vẹn, không bao giờ cắt chữ giữa chừng.

    Thứ tự từ cố định: [mào đầu] [dạng vật] [tên] [hướng] [khoảng cách/chuyển động].
    Khi vượt ngân sách lời nói, rút theo thang ưu tiên: đổi tên dài lấy tên ngắn,
    bỏ khoảng cách, rút cụm chỉ dạng vật - không bao giờ bỏ mất hướng, và
    không bao giờ để câu mất chữ cuối như bản cắt cơ học.
    """
    lang = (lang or "vi").lower()
    en = lang.startswith("en")
    lead = (_LEAD_EN if en else _LEAD_VI).get(s.tier, "")
    limit = limit_for(lang)
    bodies = _en_candidates(s) if en else _vi_candidates(s)
    for body in bodies:
        text = _join(lead, _cap(body))
        if budget_of(_ensure_period(text), lang) <= limit:
            return _ensure_period(text)
    # phao cuối: mọi phương án của thang rút đều vẫn dài (chưa từng xảy ra)
    return _trim(_ensure_period(_join(lead, _cap(bodies[-1]))), limit)


def _join(lead: str, body: str) -> str:
    return " ".join(p for p in (lead, body) if p).strip()


def _modifiers_vi(s: Subject) -> list[str]:
    """Cụm chỉ dạng vật, theo thứ tự ưu tiên; rỗng = không có modifier."""
    if s.overhead:
        return ["vật cản trên cao", "trên cao"]
    if s.low and s.band is Band.NEAR:
        return ["vật thấp", ""]
    return [""]


def _tails_vi(s: Subject) -> list[str]:
    if s.tier is Tier.CRITICAL and s.closing:
        return list(_MOTION_VI) + [_BAND_VI[s.band], ""]
    if s.tier is not Tier.INFO and _BAND_VI[s.band]:
        return [_BAND_VI[s.band], ""]
    return [""]


def _tails_en(s: Subject) -> list[str]:
    if s.tier is Tier.CRITICAL and s.closing:
        return list(_MOTION_EN) + [_BAND_EN[s.band], ""]
    if s.tier is not Tier.INFO and _BAND_EN[s.band]:
        return [_BAND_EN[s.band], ""]
    return [""]


def _names(s: Subject, en: bool) -> list[str]:
    name = s.name_en if en else s.name_vi
    short = _SHORT_VI.get(s.key)
    if not en and short and short != name:
        return [name, short]
    return [name]


def _vi_candidates(s: Subject) -> list[str]:
    zone = _ZONE_VI[s.zone]
    out: list[str] = []
    for mod in _modifiers_vi(s):
        for name in _names(s, False):
            for tail in _tails_vi(s):
                head = f"{mod}, {name}" if mod else name
                body = f"{head} {zone}"
                out.append(f"{body}, {tail}" if tail else body)
    return list(dict.fromkeys(out))


def _en_candidates(s: Subject) -> list[str]:
    """Tiếng Anh không dùng dấu phẩy giữa cụm để câu đọc tự nhiên hơn."""
    zone = _ZONE_EN[s.zone]
    mods = ["Overhead"] if s.overhead else (["Low", ""] if (s.low and s.band is Band.NEAR)
                                            else [""])
    out: list[str] = []
    for mod in mods:
        for name in _names(s, True):
            for tail in _tails_en(s):
                head = f"{mod} {name}" if mod else name
                body = f"{head} {zone}"
                out.append(f"{body} {tail}" if tail else body)
    return list(dict.fromkeys(out))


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
