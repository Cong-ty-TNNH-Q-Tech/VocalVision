"""Export and verify YOLO26 ONNX models (FP32, opset 17, End-to-End NMS-free),
and synchronize app/lib/engine/classes_o365.dart with yolo26s-objv1-150.pt.

Models exported into app/assets/models/:
  - yolo26m.onnx      (from yolo26m.pt, 80 COCO classes, default accurate model)
  - yolo26s_o365.onnx (from yolo26s-objv1-150.pt, 365 Objects365 classes)

Weights (.pt) are downloaded into a temporary directory so the repo root stays clean.
"""
from __future__ import annotations

import os
import re
import shutil
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path

import cv2
import numpy as np
import onnx
import onnxruntime as ort
from ultralytics import YOLO

ROOT = Path(__file__).resolve().parents[1]
OUT_DIR = ROOT / "app" / "assets" / "models"
SAMPLES_DIR = ROOT / "app" / "assets" / "samples"
O365_DART = ROOT / "app" / "lib" / "engine" / "classes_o365.dart"


@dataclass
class SpecEntry:
    key: str
    vi: str
    en: str
    height_m: float
    danger: float
    group: str  # "MotionGroup.moving" | "MotionGroup.stationary" | "MotionGroup.ignored"
    min_conf: float
    enabled: bool
    low_obstacle: bool
    overhead: bool


# Aliases from Objects365-v1 names (lowercase) -> existing v2 normalized English name in classes_o365.dart
V1_TO_V2_ALIAS: dict[str, str] = {
    "handbag": "handbag/satchel",
    "glove": "gloves",
    "tv": "monitor/tv",
    "bowl": "bowl/basin",
    "trash bin/can": "trash bin can",
    "towel/napkin": "towel",
    "toy": "stuffed toy",
    "fish": "other fish",
    "teddy bear": "stuffed toy",
    "pot/pan": "pot",
    "hockey": "hockey stick",
    "orange": "orange/tangerine",
    "skis": "skiboard",
    "life saver": "lifesaver",
    "washing machine": "washing machine/drying machine",
    "suitcase": "luggage",
    "grapes": "grape",
    "tennis ball": "tennis",
    "electronic stove and gas stove": "gas stove",
    "cigar": "cigar/cigarette",
    "hamimelon": "hami melon",
    "meat balls": "meatball",
    "hair drier": "hair dryer",
    "bread/bun": "bread",
    "hotair balloon": "hot-air balloon",
    "pine apple": "pineapple",
}

# Explicit Vietnamese specs for Objects365-v1 classes without a direct v2 equivalent
V1_CUSTOM_SPECS: dict[str, tuple[str, str, float, float, str, float, bool, bool, bool]] = {
    # en_lower: (key, vi, heightM, danger, group, minConf, enabled, lowObstacle, overhead)
    "paper towel": ("paper_towel", "khăn giấy", 0.15, 0.0, "MotionGroup.ignored", 0.40, False, False, False),
    "shampoo/shower gel": ("shampoo_shower_gel", "dầu gội sữa tắm", 0.25, 0.20, "MotionGroup.stationary", 0.35, True, False, False),
    "tangerine": ("tangerine", "quả quýt", 0.07, 0.0, "MotionGroup.ignored", 0.40, False, False, False),
    "toiletries": ("toiletries", "đồ vệ sinh cá nhân", 0.20, 0.20, "MotionGroup.stationary", 0.35, True, False, False),
    "liquid soap": ("liquid_soap", "nước rửa tay", 0.20, 0.20, "MotionGroup.stationary", 0.35, True, False, False),
    "vent": ("vent", "lỗ thông gió", 0.40, 0.30, "MotionGroup.stationary", 0.35, True, False, True),
    "facial mask": ("facial_mask", "mặt nạ", 0.15, 0.0, "MotionGroup.ignored", 0.40, False, False, False),
    "clutch": ("clutch", "ví cầm tay", 0.20, 0.25, "MotionGroup.stationary", 0.35, True, True, False),
    "facial cleanser": ("facial_cleanser", "sữa rửa mặt", 0.18, 0.20, "MotionGroup.stationary", 0.35, True, False, False),
    "bar soap": ("bar_soap", "xà phòng bánh", 0.08, 0.15, "MotionGroup.stationary", 0.35, True, False, False),
    "radio": ("radio", "đài radio", 0.25, 0.25, "MotionGroup.stationary", 0.35, True, False, False),
    "horn": ("horn", "cái còi", 0.25, 0.20, "MotionGroup.stationary", 0.35, True, False, False),
    "dates": ("dates", "quả chà là", 0.05, 0.0, "MotionGroup.ignored", 0.40, False, False, False),
    "toothpaste": ("toothpaste", "kem đánh răng", 0.18, 0.15, "MotionGroup.stationary", 0.35, True, False, False),
    "pomelo": ("pomelo", "quả bưởi", 0.18, 0.0, "MotionGroup.ignored", 0.40, False, False, False),
    "race car": ("race_car", "xe đua", 1.2, 1.0, "MotionGroup.moving", 0.25, True, False, False),
    "tortoise/turtle": ("tortoise_turtle", "con rùa", 0.25, 0.40, "MotionGroup.moving", 0.35, True, True, False),
    "measuring cup": ("measuring_cup", "ca đong", 0.15, 0.20, "MotionGroup.stationary", 0.35, True, False, False),
    "shark": ("shark", "cá mập", 1.5, 0.40, "MotionGroup.moving", 0.35, True, False, False),
    "llama": ("llama", "lạc đà không bướu", 1.5, 0.60, "MotionGroup.moving", 0.35, True, False, False),
    "noodles": ("noodles", "mì sợi", 0.12, 0.0, "MotionGroup.ignored", 0.40, False, False, False),
    "microscope": ("microscope", "kính hiển vi", 0.35, 0.30, "MotionGroup.stationary", 0.35, True, False, False),
    "polar bear": ("polar_bear", "gấu bắc cực", 1.6, 0.80, "MotionGroup.moving", 0.35, True, False, False),
    "mangosteen": ("mangosteen", "quả măng cụt", 0.08, 0.0, "MotionGroup.ignored", 0.40, False, False, False),
    "pitaya": ("pitaya", "quả thanh long", 0.12, 0.0, "MotionGroup.ignored", 0.40, False, False, False),
    "saw": ("saw", "cái cưa", 0.45, 0.55, "MotionGroup.stationary", 0.32, True, False, False),
    "starfish": ("starfish", "sao biển", 0.15, 0.15, "MotionGroup.stationary", 0.35, True, True, False),
    "eagle": ("eagle", "chim đại bàng", 0.6, 0.35, "MotionGroup.moving", 0.35, True, False, False),
    "french horn": ("french_horn", "kèn cor", 0.45, 0.30, "MotionGroup.stationary", 0.35, True, False, False),
    "iron": ("iron", "bàn là", 0.20, 0.40, "MotionGroup.stationary", 0.35, True, False, False),
    "flashlight": ("flashlight", "đèn pin", 0.20, 0.20, "MotionGroup.stationary", 0.35, True, False, False),
}

# Tiny accessories / small clutter / non-obstacle items to disable by default in Objects365
DISABLE_BY_DEFAULT_EN: set[str] = {
    "ring",
    "necklace",
    "bracelet",
    "tie",
    "belt",
    "glove",
    "gloves",
    "watch",
    "glasses",
    "hat",
    "napkin",
    "towel/napkin",
    "paper towel",
    "facial mask",
    "earrings",
    "bow tie",
    "sneakers",
    "other shoes",
    "leather shoes",
    "high heels",
    "sandals",
    "slippers",
    "picture/frame",
    "flag",
    "flower",
    "pen/pencil",
    "cymbal",
    "apple",
    "orange",
    "orange/tangerine",
    "tangerine",
    "pomelo",
    "dates",
    "grapes",
    "mangosteen",
    "pitaya",
    "cake",
    "bread",
    "bread/bun",
    "meat balls",
    "noodles",
    "cigar",
}

# Keep these keys always enabled because they are core obstacles or verified by o365_test.dart
FORCE_ENABLED_KEYS: set[str] = {
    "person",
    "chair",
    "car",
    "bottle",
    "desk",
    "cup",
    "potted_plant",
    "traffic_light",
    "bus",
    "motorcycle",
    "cell_phone",
    "laptop",
    "keyboard",
    "mouse",
    "refrigerator",
    "key",
    "bed",
}


def parse_existing_o365_specs() -> dict[str, SpecEntry]:
    text = O365_DART.read_text(encoding="utf-8")
    pattern = re.compile(
        r"ClassSpec\(cocoId:\s*(-?\d+),\s*key:\s*'([^']+)',\s*vi:\s*'([^']+)',\s*en:\s*'([^']+)',\s*"
        r"heightM:\s*([0-9.]+),\s*danger:\s*([0-9.]+),\s*group:\s*(MotionGroup\.\w+),\s*"
        r"minConf:\s*([0-9.]+),\s*enabled:\s*(true|false),\s*lowObstacle:\s*(true|false),\s*overhead:\s*(true|false)\)"
    )
    by_en: dict[str, SpecEntry] = {}
    for m in pattern.finditer(text):
        cid = int(m.group(1))
        if cid < 0:
            continue
        entry = SpecEntry(
            key=m.group(2),
            vi=m.group(3),
            en=m.group(4),
            height_m=float(m.group(5)),
            danger=float(m.group(6)),
            group=m.group(7),
            min_conf=float(m.group(8)),
            enabled=m.group(9) == "true",
            low_obstacle=m.group(10) == "true",
            overhead=m.group(11) == "true",
        )
        by_en[entry.en.lower().strip()] = entry
    return by_en


def snake_key(name: str) -> str:
    k = re.sub(r"[^a-z0-9]+", "_", name.lower().strip()).strip("_")
    return k or "object"


def title_en(name: str) -> str:
    return " ".join(w.capitalize() if "/" not in w else "/".join(p.capitalize() for p in w.split("/")) for w in name.split())


def sync_classes_o365(o365_names: dict[int, str]) -> None:
    existing = parse_existing_o365_specs()
    used_keys: set[str] = set()
    lines: list[str] = [
        "// Tu dong dong bo voi model Objects365 (yolo26s-objv1-150.pt, 365 lop).",
        "// Khop tung chi so lop 0..364 voi model.names cua yolo26s_o365.onnx.",
        "",
        "import 'class_spec.dart';",
        "",
        "/// Bang 365 lop Objects365 day du voi ten tieng Viet va dac tinh vat ly.",
        "const List<ClassSpec> kObjects365Registry = [",
    ]

    unmatched: list[tuple[int, str]] = []
    for cid in range(365):
        raw_name = o365_names[cid]
        norm = raw_name.lower().strip()
        base: SpecEntry | None = existing.get(norm)
        if base is None and norm in V1_TO_V2_ALIAS:
            base = existing.get(V1_TO_V2_ALIAS[norm])

        if base is not None:
            key = base.key
            vi = base.vi
            en = title_en(raw_name)
            height_m = base.height_m
            danger = base.danger
            group = base.group
            min_conf = base.min_conf
            enabled = base.enabled
            low_obs = base.low_obstacle
            overhead = base.overhead
        elif norm in V1_CUSTOM_SPECS:
            c = V1_CUSTOM_SPECS[norm]
            key, vi, height_m, danger, group, min_conf, enabled, low_obs, overhead = c
            en = title_en(raw_name)
        else:
            unmatched.append((cid, raw_name))
            key = snake_key(raw_name)
            vi = raw_name.lower()
            en = title_en(raw_name)
            height_m = 0.5
            danger = 0.3
            group = "MotionGroup.stationary"
            min_conf = 0.35
            enabled = True
            low_obs = False
            overhead = False

        # Ensure key uniqueness
        if key in used_keys:
            key = f"{key}_{cid}"
        used_keys.add(key)

        if norm in DISABLE_BY_DEFAULT_EN and key not in FORCE_ENABLED_KEYS:
            enabled = False
            group = "MotionGroup.ignored"
        if key in FORCE_ENABLED_KEYS:
            enabled = True
            if group == "MotionGroup.ignored":
                group = "MotionGroup.stationary"

        lines.append(
            f"  ClassSpec(cocoId: {cid}, key: '{key}', vi: '{vi}', en: '{en}', "
            f"heightM: {height_m}, danger: {danger}, group: {group}, "
            f"minConf: {min_conf}, enabled: {'true' if enabled else 'false'}, "
            f"lowObstacle: {'true' if low_obs else 'false'}, overhead: {'true' if overhead else 'false'}),"
        )

    assert not unmatched, f"Unmatched Objects365 classes without Vietnamese mapping: {unmatched}"
    lines.append(
        "  ClassSpec(cocoId: -1, key: 'object', vi: 'vật cản', en: 'object', "
        "heightM: 0.8, danger: 0.4, group: MotionGroup.stationary, minConf: 0.4, "
        "enabled: true, lowObstacle: false, overhead: false),"
    )
    lines.append("];")
    O365_DART.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"Synced {O365_DART} with 365 Objects365 classes + fallback (0 unmatched).")


def letterbox_bgr(img: np.ndarray, size: int = 640) -> np.ndarray:
    h, w = img.shape[:2]
    r = min(size / h, size / w)
    nw, nh = round(w * r), round(h * r)
    pl, pt = (size - nw) // 2, (size - nh) // 2
    resized = cv2.resize(img, (nw, nh), interpolation=cv2.INTER_LINEAR)
    canvas = np.full((size, size, 3), 114, dtype=np.uint8)
    canvas[pt : pt + nh, pl : pl + nw] = resized
    rgb = canvas[:, :, ::-1].astype(np.float32) / 255.0
    return np.transpose(rgb, (2, 0, 1))[None]


def export_one(pt_name: str, out_name: str, tmp_dir: Path) -> tuple[Path, dict[int, str]]:
    prev_cwd = os.getcwd()
    os.chdir(tmp_dir)
    try:
        model = YOLO(pt_name)
        names = {int(k): str(v) for k, v in model.names.items()}
        exported = model.export(
            format="onnx",
            imgsz=640,
            opset=17,
            simplify=True,
            dynamic=False,
            half=False,
            nms=False,
        )
        exported_path = Path(exported).resolve()
    finally:
        os.chdir(prev_cwd)

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    dst = OUT_DIR / out_name
    shutil.copyfile(exported_path, dst)
    return dst, names


def verify_onnx(onnx_path: Path, names: dict[int, str]) -> None:
    m = onnx.load(str(onnx_path), load_external_data=False)
    ops: dict[str, int] = {}
    for n in m.graph.node:
        ops[n.op_type] = ops.get(n.op_type, 0) + 1
    quant_ops = [op for op in ("DynamicQuantizeLinear", "ConvInteger", "QLinearConv") if op in ops]
    assert not quant_ops, f"Unexpected quantized ops in {onnx_path.name}: {quant_ops}"

    sess = ort.InferenceSession(str(onnx_path), providers=["CPUExecutionProvider"])
    inps = [(i.name, i.shape, i.type) for i in sess.get_inputs()]
    outs = [(o.name, o.shape, o.type) for o in sess.get_outputs()]
    opsets = [o.version for o in m.opset_import]
    size_mb = onnx_path.stat().st_size / (1024 * 1024)
    print(f"\n=== VERIFIED {onnx_path.name} ({size_mb:.2f} MB) ===")
    print(f"  IR={m.ir_version}, opsets={opsets}, inputs={inps}, outputs={outs}")
    print(f"  num_classes={len(names)}, top_ops={sorted(ops.items(), key=lambda x: -x[1])[:6]}")
    assert outs[0][1] == [1, 300, 6], f"Expected output shape [1, 300, 6], got {outs[0][1]}"

    inp_name = sess.get_inputs()[0].name
    for sample in ("bus.jpg", "zidane.jpg"):
        img = cv2.imread(str(SAMPLES_DIR / sample))
        assert img is not None, f"Missing sample {sample}"
        tensor = letterbox_bgr(img, 640)
        _ = sess.run(None, {inp_name: tensor})
        t0 = time.perf_counter()
        runs = 3
        for _ in range(runs):
            out = sess.run(None, {inp_name: tensor})[0]
        ms = (time.perf_counter() - t0) * 1000 / runs
        arr = out[0]
        valid = arr[arr[:, 4] >= 0.35]
        print(f"  {sample}: output.shape={out.shape}, avg_cpu_ms={ms:.1f}, detections>=0.35: {len(valid)}")
        for row in valid[:10]:
            x1, y1, x2, y2, score, cls_id = row
            cid = int(round(float(cls_id)))
            print(
                f"      cls={cid} ({names.get(cid, '?')}) score={score:.3f} "
                f"xyxy=[{x1:.1f}, {y1:.1f}, {x2:.1f}, {y2:.1f}]"
            )


def main() -> int:
    tmp_dir = Path(tempfile.gettempdir()) / "vocalvision_yolo_export"
    tmp_dir.mkdir(parents=True, exist_ok=True)
    print(f"Using temp dir for .pt weights: {tmp_dir}")

    # 1. Export yolo26m (COCO 80 classes - Default)
    m_path, m_names = export_one("yolo26m.pt", "yolo26m.onnx", tmp_dir)
    assert len(m_names) == 80, f"Expected 80 COCO classes, got {len(m_names)}"
    verify_onnx(m_path, m_names)

    # 2. Export yolo26s-objv1-150 (Objects365 365 classes - Extended)
    o365_path, o365_names = export_one("yolo26s-objv1-150.pt", "yolo26s_o365.onnx", tmp_dir)
    assert len(o365_names) == 365, f"Expected 365 Objects365 classes, got {len(o365_names)}"
    sync_classes_o365(o365_names)
    verify_onnx(o365_path, o365_names)

    # 3. Verify zero mismatches after syncing classes_o365.dart
    synced = parse_existing_o365_specs()
    assert len(synced) == 365, f"Expected 365 synced entries, got {len(synced)}"
    print("Verification complete: yolo26m.onnx + yolo26s_o365.onnx + classes_o365.dart ready.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
