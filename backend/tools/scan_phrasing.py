"""Liệt kê toàn bộ không gian câu cảnh báo và tìm câu bị cắt/cụt.

Chạy:  python tools/scan_phrasing.py
Ra:    tools/phrasing_scan.txt  (báo cáo UTF-8, vì console PowerShell không in được tiếng Việt)

Dùng làm "machine check" cho logic câu trước khi port sang Dart: nếu còn câu
cụt hơi hoặc vượt ngân sách thì voice pack / TTS on-device sẽ đọc lỗi.
"""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from app.alerting.phrasing import Subject, alert_text, limit_for, within_budget
from app.vision.classes import enabled_specs
from app.vision.geometry import Band, Zone
from app.vision.risk import Tier

ENDINGS_VI = ("rất nhanh", "đang tới", "rất gần", "hai bước", "phía xa",
              "phía trước", "bên trái", "bên phải")
ENDINGS_EN = ("fast", "approaching", "close", "away", "ahead", "left", "right")


def combos():
    for spec in enabled_specs():
        for tier in (Tier.INFO, Tier.WARNING, Tier.CRITICAL):
            for zone in (Zone.CENTER, Zone.LEFT, Zone.RIGHT):
                for band in (Band.NEAR, Band.MID, Band.FAR):
                    for closing in (False, True):
                        for overhead in (False, True):
                            yield Subject.from_parts(spec, zone, band, tier,
                                                    meters={Band.NEAR: 1.0, Band.MID: 2.2,
                                                            Band.FAR: 5.0}[band],
                                                    closing=closing, overhead=overhead)


def main() -> int:
    out: list[str] = []
    seen: dict[str, None] = {}
    bad_over = []
    bad_cut = []
    bad_ascii = []
    total = 0
    for s in combos():
        text = alert_text(s, "vi")
        total += 1
        if text not in seen:
            seen[text] = None
        if not within_budget(text, "vi"):
            bad_over.append(text)
        if not any(text.rstrip(".").endswith(e) for e in ENDINGS_VI):
            bad_cut.append(text)
        # tên lớp tiếng Anh lọt vào câu tiếng Việt = bug registry (trùng key)
        tail = text.rstrip(".")
        if tail.endswith(ENDINGS_VI) is False and tail.isascii():
            bad_ascii.append(text)
    longest = max(seen, key=lambda t: len(t.split())) if seen else ""

    out.append(f"tổ hợp đã duyệt : {total}")
    out.append(f"câu duy nhất    : {len(seen)}")
    out.append(f"ngân sách VI     : {limit_for('vi')} (âm tiết), trung bình "
               f"{sum(len(t.split()) for t in seen) / max(1, len(seen)):.1f}")
    out.append(f"câu dài nhất    : {longest!r} ({len(longest.split())} âm tiết)")
    out.append(f"vượt ngân sách  : {len(bad_over)}")
    out.append(f"câu cụt hơi     : {len(bad_cut)}")
    out.append("")
    out.append("--- 25 câu cụt hơi đầu tiên ---")
    for t in list(dict.fromkeys(bad_cut))[:25]:
        out.append(f"  {t!r}  ({len(t.split())} âm tiết)")
    out.append("")
    out.append("--- 15 câu vượt ngân sách đầu tiên ---")
    for t in bad_over[:15]:
        out.append(f"  {t!r}")

    report = Path(__file__).with_name("phrasing_scan.txt")
    report.write_text("\n".join(out) + "\n", encoding="utf-8")
    print(f"total={total} unique={len(seen)} over_budget={len(bad_over)} cut={len(bad_cut)}")
    print(f"report: {report}")
    return 0 if not bad_cut and not bad_over else 1


if __name__ == "__main__":
    raise SystemExit(main())
