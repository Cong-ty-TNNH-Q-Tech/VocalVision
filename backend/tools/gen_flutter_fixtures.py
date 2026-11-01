"""Sinh fixture cho bộ test Dart (app/test/fixtures).

Kiến trúc mới: mọi logic chạy trên điện thoại, Python chỉ còn là **oracle** -
chạy file này để đóng băng hành vi đã kiểm chứng thành JSON, rồi `flutter test`
replay và so sánh từng con số/chuỗi. Sửa logic ở một bên là test bên kia đỏ.

Chạy:  python tools/gen_flutter_fixtures.py
"""
from __future__ import annotations

import gzip
import json
import random
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from app.alerting.engine import AlertEngine
from app.alerting.phrasing import Subject, alert_text
from app.session.models import COOLDOWN_MS, GuardSettings
from app.vision.classes import UNKNOWN_SPEC, all_specs, enabled_specs
from app.vision.detector import RawDetection
from app.vision.geometry import (Band, Box, CameraModel, Zone, estimate_distance,
                                 is_overhead, zone_of)
from app.vision.risk import (APPROACH_NORM, Tier, RiskInput, center_weight, evaluate,
                             proximity_term, W_APPROACH, W_CENTER, W_DANGER, W_PERSIST,
                             W_PROXIMITY)

APP = Path(__file__).resolve().parents[2] / "app"
OUT = APP / "test" / "fixtures"
RNG = random.Random(20261101)

BANDS = (Band.NEAR, Band.MID, Band.FAR)
ZONES = (Zone.CENTER, Zone.LEFT, Zone.RIGHT)


def _safe_to_round(x: float, ndigits: int) -> bool:
    """True nếu giá trị không nằm sát ranh giới .5 của bước làm tròn.

    Python dùng banker's rounding, Dart làm tròn số học - ở đúng ranh giới thì
    hai bên có thể ra khác nhau, nên input loại này bị loại khỏi fixture.
    """
    scaled = abs(x) * (10 ** ndigits)
    return abs((scaled % 1.0) - 0.5) > 1e-3


def _raw_score(r: RiskInput) -> float:
    """Công thức risk tính thô (chưa round) để soi ranh giới làm tròn."""
    approach = 0.0
    if r.closing_speed and r.closing_speed > 0:
        approach = min(r.closing_speed / APPROACH_NORM, 1.0)
    return (W_DANGER * r.spec.danger + W_PROXIMITY * proximity_term(r.meters)
            + W_APPROACH * approach + W_CENTER * center_weight(r.zone)
            + W_PERSIST * min(r.age_s / 3.0, 1.0))


def write(name: str, rows: list[dict]) -> None:
    """Ghi fixture dạng .jsonl.gz - file phrasing nén được ~90% so với plaintext."""
    OUT.mkdir(parents=True, exist_ok=True)
    path = OUT / (name + ".gz")
    with gzip.open(path, "wt", encoding="utf-8") as fh:
        for r in rows:
            fh.write(json.dumps(r, ensure_ascii=False, sort_keys=True) + "\n")
    print(f"{name:20s} rows={len(rows):6d} size={path.stat().st_size / 1024:8.1f} KB")


GROUP_DART = {"dynamic": "MotionGroup.moving", "static": "MotionGroup.stationary",
              "ignore": "MotionGroup.ignored"}


def emit_dart_registry(rows: list[dict]) -> None:
    """Sinh app/lib/engine/classes_generated.dart từ registry Python.

    De Dart khong phai chep tay 81 dong bang lop - registry la nguồn sự thật duy nhất,
    va co test doi chieu file nay voi classes.jsonl.gz.
    """
    lines = [
        "// Sinh tự động từ backend/app/vision/classes.py bằng",
        "//   python backend/tools/gen_flutter_fixtures.py",
        "// KHÔNG sửa tay: đổi registry trong Python rồi chạy lại generator.",
        "",
        "import 'class_spec.dart';",
        "",
        "/// Toàn bộ bảng lớp, kể cả UNKNOWN_SPEC (cocoId = -1).",
        "const List<ClassSpec> kClassRegistry = [",
    ]
    for r in rows:
        lines.append(
            "  ClassSpec(cocoId: {coco_id}, key: '{key}', vi: '{vi}', en: '{en}', "
            "heightM: {height_m}, danger: {danger}, group: {group}, minConf: {min_conf}, "
            "enabled: {enabled}, lowObstacle: {low_obstacle}, overhead: {overhead}),".format(
                coco_id=r["coco_id"], key=r["key"], vi=r["vi"], en=r["en"],
                height_m=_f(r["height_m"]), danger=_f(r["danger"]),
                group=GROUP_DART[r["group"]], min_conf=_f(r["min_conf"]),
                enabled=_b(r["enabled"]), low_obstacle=_b(r["low_obstacle"]),
                overhead=_b(r["overhead"])))
    lines += ["];", "", "/// Spec dự phòng cho id COCO không có trong danh mục.",
              "ClassSpec get unknownSpec => kClassRegistry.last;", ""]
    dest = APP / "lib" / "engine" / "classes_generated.dart"
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_text("\n".join(lines), encoding="utf-8")
    print(f"{'classes_generated.dart':20s} rows={len(rows):6d} "
          f"size={dest.stat().st_size / 1024:8.1f} KB")


def _f(v) -> str:
    """repr() luôn có dấu thập phân nên Dart hiểu là double, không phải ép kiểu."""
    return repr(float(v))


def _b(v) -> str:
    return "true" if v else "false"


# ------------------------------------------------------------------ geometry
def geometry_rows() -> list[dict]:
    rows: list[dict] = []
    specs = enabled_specs()
    for _ in range(1200):
        spec = RNG.choice(specs)
        img_w = RNG.choice([640, 1280, 1920, 720])
        img_h = int(img_w * RNG.choice([0.75, 0.5625, 1.0]))
        cam = CameraModel(hfov_deg=round(RNG.uniform(50, 95), 3),
                          pitch_deg=round(RNG.uniform(-6, 38), 3),
                          height_m=round(RNG.uniform(0.85, 1.65), 3),
                          f_px=None if RNG.random() < 0.7 else round(RNG.uniform(400, 1600), 3),
                          aspect=RNG.choice([1.3333, 1.7778, 1.0]))
        cx = RNG.uniform(0.05, 0.95) * img_w
        h = RNG.uniform(0.01, 0.9) * img_h
        w = h * RNG.uniform(0.3, 1.6)
        y2 = RNG.uniform(0.15, 1.0) * img_h
        box = Box(cx - w / 2, max(0.0, y2 - h), cx + w / 2, y2)
        est = estimate_distance(box, spec, cam, img_w, img_h)
        rows.append({
            "box": [box.x1, box.y1, box.x2, box.y2],
            "spec": {"coco_id": spec.coco_id, "key": spec.key,
                     "height_m": spec.height_m, "danger": spec.danger},
            "cam": {"hfov": cam.hfov_deg, "pitch": cam.pitch_deg, "height_m": cam.height_m,
                    "f_px": cam.f_px, "aspect": cam.aspect},
            "img": [img_w, img_h],
            "expect": {
                "meters": est.meters, "band": est.band.value, "method": est.method.value,
                "confidence": est.confidence,
                "zone": zone_of(box, img_w, spec.danger).value,
                "overhead": is_overhead(box, cam, img_h),
            },
        })
    return rows


# ------------------------------------------------------------------ risk
def risk_rows() -> list[dict]:
    rows: list[dict] = []
    specs = enabled_specs()
    guard = 0
    while len(rows) < 1200 and guard < 6000:
        guard += 1
        spec = RNG.choice(specs)
        group = spec.group
        r = RiskInput(
            spec=spec, band=RNG.choice(BANDS), zone=RNG.choice(ZONES),
            meters=round(RNG.uniform(0.1, 8.0), 3),
            closing_speed=None if RNG.random() < 0.25 else round(RNG.uniform(-1.0, 3.5), 3),
            age_s=round(RNG.uniform(0, 6), 3), group=group,
            confidence=round(RNG.uniform(0.2, 1.0), 2),
            overhead=RNG.random() < 0.3)
        sensitivity = RNG.choice(["low", "medium", "high"])
        tier, risk, ttc = evaluate(r, sensitivity)
        if not _safe_to_round(_raw_score(r), 3):
            continue
        rows.append({
            "spec": {"coco_id": spec.coco_id, "key": spec.key, "danger": spec.danger},
            "group": group.value, "band": r.band.value, "zone": r.zone.value,
            "meters": r.meters, "closing_speed": r.closing_speed, "age_s": r.age_s,
            "confidence": r.confidence, "overhead": r.overhead, "sensitivity": sensitivity,
            "expect": {"tier": tier.value, "risk": risk,
                       "ttc": None if ttc is None else round(ttc, 6)},
        })
    return rows


# ------------------------------------------------------------------ phrasing
def phrasing_rows() -> list[dict]:
    rows: list[dict] = []
    for spec in enabled_specs():
        for tier_name in ("info", "warning", "critical"):
            for zone in ZONES:
                for band in BANDS:
                    for closing in (False, True):
                        for overhead in (False, True):
                            for low in ((False, True) if spec.low_obstacle else (False,)):
                                s = Subject(spec.key, spec.vi, spec.en, zone, band,
                                            Tier(tier_name),
                                            {Band.NEAR: 1.0, Band.MID: 2.2, Band.FAR: 5.0}[band],
                                            closing, overhead, low)
                                for lang in ("vi", "en"):
                                    rows.append({
                                        "spec_key": spec.key, "name_vi": spec.vi,
                                        "name_en": spec.en, "zone": zone.value,
                                        "band": band.value, "tier": tier_name,
                                        "meters": s.meters, "closing": closing,
                                        "overhead": overhead, "low": low, "lang": lang,
                                        "expect": alert_text(s, lang),
                                    })
    return rows


# ------------------------------------------------------------------ engine
def _det(track_id: int | None, coco_id: int, conf: float, x1: float, y1: float,
         x2: float, y2: float) -> RawDetection:
    return RawDetection(track_id, coco_id, conf, Box(x1, y1, x2, y2))


def _scenario_approaching_car(img_w: int, img_h: int) -> list[tuple[int, list[RawDetection]]]:
    frames = []
    for i in range(14):
        t = i * 300
        scale = 0.12 + 0.055 * i
        h = img_h * scale
        cx = img_w * 0.5
        frames.append((t, [_det(1, 2, 0.9, cx - h * 0.9, img_h * 0.92 - h, cx + h * 0.9, img_h * 0.92)]))
    return frames


def _scenario_dog_crossing(img_w: int, img_h: int) -> list[tuple[int, list[RawDetection]]]:
    frames = []
    for i in range(12):
        t = i * 320
        cx = img_w * (0.2 + 0.05 * i)
        h = img_h * (0.20 + 0.012 * i)
        frames.append((t, [_det(7, 16, 0.72, cx - h, img_h * 0.95 - h, cx + h, img_h * 0.95)]))
    return frames


def _scenario_flicker(img_w: int, img_h: int) -> list[tuple[int, list[RawDetection]]]:
    """Xe máy chập chờn biên WARNING: debounce + hysteresis phải chặn spam."""
    frames = []
    for i in range(24):
        t = i * 400
        if i % 3 == 2:
            frames.append((t, []))          # mất track một khung
            continue
        h = img_h * (0.30 + 0.004 * (i % 5))
        cx = img_w * 0.62
        frames.append((t, [_det(3, 3, 0.55 if i % 2 else 0.95,
                               cx - h * 0.4, img_h * 0.9 - h, cx + h * 0.4, img_h * 0.9)]))
    return frames


def _scenario_indoor_chair(img_w: int, img_h: int) -> list[tuple[int, list[RawDetection]]]:
    frames = []
    for i in range(10):
        t = i * 500
        h = img_h * (0.35 + 0.03 * i)
        cx = img_w * (0.30 - 0.02 * i)
        dets = [_det(11, 56, 0.6, cx - h * 0.5, img_h * 0.98 - h, cx + h * 0.5, img_h * 0.98)]
        if i >= 4:
            dets.append(_det(12, 0, 0.8, img_w * 0.5, img_h * 0.20, img_w * 0.75, img_h * 0.85))
        frames.append((t, dets))
    return frames


def _scenario_noise_and_off(img_w: int, img_h: int) -> list[tuple[int, list[RawDetection]]]:
    """Lớp IGNORE / dưới ngưỡng conf / bbox quá nhỏ: engine phải im lặng tuyệt đối."""
    frames = []
    for i in range(6):
        t = i * 300
        frames.append((t, [
            _det(21, 4, 0.95, 100, 100, 300, 400),                     # airplane: IGNORE
            _det(22, 41, 0.95, 400, 200, 520, 300),                    # cup: IGNORE
            _det(23, 2, 0.10, 100, 100, 300, 400),                     # dưới min_conf của car
            _det(24, 16, 0.9, 500, img_h - 6, 560, img_h),             # bbox quá nhỏ -> dropped
        ]))
    return frames


def _scenario_class_disabled(img_w: int, img_h: int) -> list[tuple[int, list[RawDetection]]]:
    """User tắt lớp 'dog' trong settings -> con chó phải bị bỏ qua hoàn toàn."""
    frames = []
    for i in range(8):
        t = i * 300
        h = img_h * (0.25 + 0.02 * i)
        frames.append((t, [
            _det(41, 16, 0.9, img_w * 0.5 - h, img_h * 0.95 - h, img_w * 0.5 + h, img_h * 0.95),
            _det(42, 2, 0.9, img_w * 0.1 - h, img_h * 0.9 - h, img_w * 0.1 + h, img_h * 0.9),
        ]))
    return frames


def _scenario_two_objects(img_w: int, img_h: int) -> list[tuple[int, list[RawDetection]]]:
    frames = []
    for i in range(10):
        t = i * 350
        h1 = img_h * (0.30 + 0.03 * i)
        h2 = img_h * (0.22 + 0.02 * i)
        frames.append((t, [
            _det(31, 5, 0.9, img_w * 0.2 - h2, img_h * 0.9 - h2, img_w * 0.2 + h2, img_h * 0.9),
            _det(32, 0, 0.85, img_w * 0.8 - h1, img_h * 0.95 - h1, img_w * 0.8 + h1, img_h * 0.95),
        ]))
    return frames


SCENARIOS = {
    # name: (builder, verbosity, sensitivity, language, describe, enabled_keys)
    "approaching_car": (_scenario_approaching_car, "standard", "medium", "vi", False, None),
    "dog_crossing": (_scenario_dog_crossing, "detailed", "high", "vi", False, None),
    "flicker_moto": (_scenario_flicker, "standard", "medium", "vi", False, None),
    "indoor_chair": (_scenario_indoor_chair, "detailed", "low", "vi", False, None),
    "noise_and_off": (_scenario_noise_and_off, "minimal", "medium", "vi", False, None),
    "two_objects": (_scenario_two_objects, "standard", "high", "en", False, None),
    "query_scene": (_scenario_two_objects, "detailed", "medium", "vi", True, None),
    "class_disabled": (_scenario_class_disabled, "detailed", "medium", "vi", False,
                       ["person", "car", "chair"]),
}


def engine_rows() -> list[dict]:
    rows: list[dict] = []
    for name, (builder, verbosity, sensitivity, language, describe, keys) in SCENARIOS.items():
        img_w, img_h = 640, 480
        settings = GuardSettings(language=language, verbosity=verbosity, sensitivity=sensitivity,
                                 announce_disclaimer=False, camera=CameraModel())
        if keys is not None:
            settings.enabled_keys = list(keys)
        engine = AlertEngine(settings, cooldown=dict(COOLDOWN_MS))
        frames = builder(img_w, img_h)
        per_frame = []
        for t, dets in frames:
            res = engine.process(dets, img_w, img_h, t_ms=t, describe=describe)
            per_frame.append({
                "t_ms": t,
                "alerts": [{"key": a.key, "kind": a.kind, "text": a.text, "tier": a.tier.value,
                            "zone": a.zone.value, "band": a.band.value, "preempt": a.preempt,
                            "risk": round(a.risk, 3), "meters": round(a.meters, 2)}
                           for a in res.alerts],
                "objects": [{"key": o.key, "coco_id": o.coco_id, "class_key": o.spec_key,
                             "zone": o.zone.value, "band": o.band.value, "tier": o.tier.value,
                             "meters": round(o.meters, 2), "risk": round(o.risk, 3),
                             "conf": round(o.conf, 3), "overhead": o.overhead,
                             "closing": None if o.closing_speed is None else round(o.closing_speed, 3),
                             "age_s": round(o.age_s, 2),
                             "box": [round(v, 4) for v in o.box_norm]}
                            for o in res.objects],
                "heartbeat": res.heartbeat, "dropped": res.dropped,
            })
        rows.append({"name": name, "img": [img_w, img_h],
                     "settings": {"language": language, "verbosity": verbosity,
                                  "sensitivity": sensitivity, "announce_disclaimer": False,
                                  "enabled_keys": settings.enabled_keys,
                                  "camera": {"hfov": settings.camera.hfov_deg,
                                             "pitch": settings.camera.pitch_deg,
                                             "height_m": settings.camera.height_m}},
                     "frames": [{"t_ms": t, "dets": [{"track_id": d.track_id, "coco_id": d.coco_id,
                                                      "conf": d.conf, "box": [d.box.x1, d.box.y1,
                                                                              d.box.x2, d.box.y2]}
                                                     for d in dets]} for t, dets in frames],
                     "expect": per_frame})
    return rows


def classes_rows() -> list[dict]:
    """Toàn bộ registry để Dart dựng bảng lớp giống hệt Python (kèm spec dự phòng)."""
    rows = [{"coco_id": s.coco_id, "key": s.key, "vi": s.vi, "en": s.en,
             "height_m": s.height_m, "danger": s.danger, "group": s.group.value,
             "min_conf": s.min_conf, "enabled": s.enabled,
             "low_obstacle": s.low_obstacle, "overhead": s.overhead}
            for s in all_specs()]
    u = UNKNOWN_SPEC
    rows.append({"coco_id": u.coco_id, "key": u.key, "vi": u.vi, "en": u.en,
                 "height_m": u.height_m, "danger": u.danger, "group": u.group.value,
                 "min_conf": u.min_conf, "enabled": u.enabled,
                 "low_obstacle": u.low_obstacle, "overhead": u.overhead})
    return rows


def main() -> int:
    classes = classes_rows()
    write("classes.jsonl", classes)
    emit_dart_registry(classes)
    write("geometry.jsonl", geometry_rows())
    write("risk.jsonl", risk_rows())
    write("phrasing.jsonl", phrasing_rows())
    write("engine.jsonl", engine_rows())
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
