"""VocalVision Web Demo — Live Webcam & Image Tester for YOLO26m & YOLO26s_o365.

Run:
  python tool/web_demo.py
Then open: http://127.0.0.1:8765
"""
from __future__ import annotations

import base64
import math
import re
import threading
import time
from dataclasses import dataclass
from pathlib import Path

import cv2
import numpy as np
import onnxruntime as ort
import uvicorn
from fastapi import FastAPI, File, HTTPException, Query, UploadFile
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse

ROOT = Path(__file__).resolve().parents[1]
MODELS_DIR = ROOT / "app" / "assets" / "models"
SAMPLES_DIR = ROOT / "app" / "assets" / "samples"
COCO_DART = ROOT / "app" / "lib" / "engine" / "classes_generated.dart"
O365_DART = ROOT / "app" / "lib" / "engine" / "classes_o365.dart"
VN_DART = ROOT / "app" / "lib" / "engine" / "classes_vn_street.dart"
DEPTH_MODEL_FILE = MODELS_DIR / "depth_anything_v2_small.onnx"
DEPTH_IMG_SZ = 252
IMAGENET_MEAN = np.array([0.485, 0.456, 0.406], dtype=np.float32)
IMAGENET_STD = np.array([0.229, 0.224, 0.225], dtype=np.float32)


@dataclass
class ClassSpec:
    cid: int
    key: str
    vi: str
    en: str
    height_m: float
    danger: float
    group: str
    min_conf: float
    enabled: bool
    low_obstacle: bool
    overhead: bool


def parse_dart_classes(path: Path) -> dict[int, ClassSpec]:
    text = path.read_text(encoding="utf-8")
    pattern = re.compile(
        r"ClassSpec\(cocoId:\s*(-?\d+),\s*key:\s*'([^']+)',\s*vi:\s*'([^']+)',\s*en:\s*'([^']+)',\s*"
        r"heightM:\s*([0-9.]+),\s*danger:\s*([0-9.]+),\s*group:\s*MotionGroup\.(\w+),\s*"
        r"minConf:\s*([0-9.]+),\s*enabled:\s*(true|false),\s*lowObstacle:\s*(true|false),\s*overhead:\s*(true|false)\)"
    )
    out: dict[int, ClassSpec] = {}
    for m in pattern.finditer(text):
        cid = int(m.group(1))
        out[cid] = ClassSpec(
            cid=cid,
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
    return out


COCO_SPECS = parse_dart_classes(COCO_DART)
O365_SPECS = parse_dart_classes(O365_DART)
VN_SPECS = {**COCO_SPECS, **(parse_dart_classes(VN_DART) if VN_DART.is_file() else {})}

MODEL_FILES = {
    "coco": MODELS_DIR / "yolo26m.onnx",
    "o365": MODELS_DIR / "yolo26s_o365.onnx",
    "vn": MODELS_DIR / "yolo26m_vn.onnx",
}

_sessions: dict[str, ort.InferenceSession] = {}
_depth_session: ort.InferenceSession | None = None
_session_lock = threading.Lock()


def get_session(model_key: str) -> ort.InferenceSession:
    if model_key not in MODEL_FILES:
        raise HTTPException(status_code=400, detail=f"Unknown model: {model_key}")
    with _session_lock:
        if model_key not in _sessions:
            path = MODEL_FILES[model_key]
            if not path.is_file():
                raise HTTPException(
                    status_code=400 if model_key == "vn" else 500,
                    detail=f"Chưa có model file: {path.name}. Hãy fine-tune bằng tool/vn_street_finetune/train_yolo26m_vn.py.",
                )
            opts = ort.SessionOptions()
            opts.intra_op_num_threads = 4
            opts.inter_op_num_threads = 1
            _sessions[model_key] = ort.InferenceSession(
                str(path),
                sess_options=opts,
                providers=["CPUExecutionProvider"],
            )
        return _sessions[model_key]


def get_depth_session() -> ort.InferenceSession | None:
    global _depth_session
    if not DEPTH_MODEL_FILE.is_file():
        return None
    with _session_lock:
        if _depth_session is None:
            opts = ort.SessionOptions()
            opts.intra_op_num_threads = 4
            opts.inter_op_num_threads = 1
            _depth_session = ort.InferenceSession(
                str(DEPTH_MODEL_FILE),
                sess_options=opts,
                providers=["CPUExecutionProvider"],
            )
        return _depth_session


VEHICLE_AND_CARRY_KEYS = {
    "motorcycle", "bicycle", "car", "bus", "truck", "train",
    "scooter", "tricycle", "van", "suv", "pickup_truck", "rickshaw",
    "ambulance", "fire_truck", "stroller", "wheelchair",
    "backpack", "handbag", "suitcase", "dog",
    "stairs", "pothole", "utility_pole", "traffic_cone", "barrier", "glass_door",
}

HIGH_PRIORITY_TRAFFIC_KEYS = VEHICLE_AND_CARRY_KEYS | {"person", "traffic_light", "stop_sign"}

STATIC_INDOOR_NOISY_KEYS = {
    "refrigerator", "bed", "couch", "potted_plant",
    "tv", "microwave", "oven", "dining_table", "toilet",
}


def should_suppress_cross_class(spec_a: ClassSpec, spec_b: ClassSpec) -> bool:
    if spec_a.cid == spec_b.cid:
        return True
    ka, kb = spec_a.key, spec_b.key
    if ka == "person" and kb in VEHICLE_AND_CARRY_KEYS:
        return False
    if kb == "person" and ka in VEHICLE_AND_CARRY_KEYS:
        return False
    return True


def effective_conf_for_spec(spec: ClassSpec, base_conf: float) -> float:
    if spec.key in HIGH_PRIORITY_TRAFFIC_KEYS:
        return min(0.85, max(0.22, base_conf - 0.05))
    if spec.key in STATIC_INDOOR_NOISY_KEYS:
        return min(0.90, max(0.25, base_conf + 0.08))
    return base_conf


def letterbox_bgr(img: np.ndarray, size: int = 640) -> tuple[np.ndarray, float, int, int]:
    h, w = img.shape[:2]
    r = min(size / max(h, 1), size / max(w, 1))
    nw, nh = round(w * r), round(h * r)
    pl, pt = (size - nw) // 2, (size - nh) // 2
    resized = cv2.resize(img, (nw, nh), interpolation=cv2.INTER_LINEAR)
    canvas = np.full((size, size, 3), 114, dtype=np.uint8)
    canvas[pt : pt + nh, pl : pl + nw] = resized
    rgb = canvas[:, :, ::-1].astype(np.float32) / 255.0
    mean_luma = float(np.mean(cv2.cvtColor(resized, cv2.COLOR_BGR2GRAY)))
    if mean_luma < 55.0:
        blend = max(0.0, min(1.0, (55.0 - mean_luma) / 30.0))
        lifted = np.power(np.clip(rgb, 0.0, 1.0), 0.65)
        rgb = (1.0 - blend) * rgb + blend * lifted
    tensor = np.transpose(rgb, (2, 0, 1))[None]
    return tensor, r, pl, pt


def iou_xyxy(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> float:
    ix1 = max(a[0], b[0])
    iy1 = max(a[1], b[1])
    ix2 = min(a[2], b[2])
    iy2 = min(a[3], b[3])
    iw = max(0.0, ix2 - ix1)
    ih = max(0.0, iy2 - iy1)
    inter = iw * ih
    if inter <= 0.0:
        return 0.0
    area_a = max(0.0, a[2] - a[0]) * max(0.0, a[3] - a[1])
    area_b = max(0.0, b[2] - b[0]) * max(0.0, b[3] - b[1])
    ua = area_a + area_b - inter
    return inter / ua if ua > 0.0 else 0.0


def estimate_distance_and_tier(
    box: tuple[float, float, float, float],
    img_w: int,
    img_h: int,
    spec: ClassSpec,
) -> tuple[str, float, str, str]:
    x1, y1, x2, y2 = box
    cx = (x1 + x2) / 2.0 / max(img_w, 1)
    if cx < 1.0 / 3.0:
        zone = "left"
    elif cx > 2.0 / 3.0:
        zone = "right"
    else:
        zone = "center"

    # Pinhole camera height estimate (matching CameraModel defaults: hfov=70deg, aspect=4/3)
    aspect = img_w / max(img_h, 1)
    fy = (img_h * aspect) / 2.0 / math.tan(math.radians(70.0) / 2.0)
    bh = max(y2 - y1, 1.0)
    meters_h = (spec.height_m * fy) / bh
    meters = round(max(0.4, min(meters_h, 12.0)), 2)

    if meters < 1.5:
        band = "near"
    elif meters < 3.0:
        band = "mid"
    elif meters <= 6.0:
        band = "far"
    else:
        band = "ignore"

    prox = max(0.0, 1.0 - min(meters, 6.0) / 6.0)
    cw = 1.0 if zone == "center" else 0.6
    risk = 0.35 * spec.danger + 0.25 * prox + 0.15 * cw + 0.05 * 0.5
    if risk >= 0.70 or (band == "near" and spec.danger >= 0.7 and zone == "center"):
        tier = "critical"
    elif risk >= 0.45 or band == "near":
        tier = "warning"
    elif risk >= 0.25 or band == "mid":
        tier = "info"
    else:
        tier = "none"

    return zone, meters, band, tier


def band_of(meters: float) -> str:
    if meters < 1.5:
        return "near"
    if meters < 3.0:
        return "mid"
    if meters <= 6.0:
        return "far"
    return "ignore"


def fuse_meters_with_depth(yolo_m: float, depth_m: float) -> tuple[float, str]:
    blended = 0.55 * depth_m + 0.45 * yolo_m
    band_y = band_of(yolo_m)
    band_d = band_of(depth_m)
    if band_y != band_d:
        closer = min(depth_m, yolo_m)
        fused = min(blended, 0.45 * closer + 0.55 * blended)
    else:
        fused = blended
    fused = round(max(0.25, min(fused, 12.0)), 2)
    return fused, band_of(fused)


def infer_depth_and_fuse(
    img: np.ndarray,
    detections: list[dict],
    img_w: int,
    img_h: int,
    *,
    show_heatmap: bool,
) -> tuple[dict | None, float]:
    sess = get_depth_session()
    if sess is None:
        return None, 0.0

    resized = cv2.resize(img, (DEPTH_IMG_SZ, DEPTH_IMG_SZ), interpolation=cv2.INTER_LINEAR)
    rgb = resized[:, :, ::-1].astype(np.float32) / 255.0
    norm = (rgb - IMAGENET_MEAN) / IMAGENET_STD
    tensor = np.transpose(norm, (2, 0, 1))[None].astype(np.float32)

    inp_name = sess.get_inputs()[0].name
    t0 = time.perf_counter()
    raw_out = sess.run(None, {inp_name: tensor})[0]
    depth_ms = round((time.perf_counter() - t0) * 1000.0, 1)

    dmap = np.squeeze(raw_out).astype(np.float32)
    dh, dw = dmap.shape[:2]
    p05 = float(np.percentile(dmap, 5))
    p95 = max(p05 + 1e-4, float(np.percentile(dmap, 95)))
    drange = max(1e-4, p95 - p05)

    def box_disp(box: list[float]) -> float:
        x1, y1, x2, y2 = box
        cx = (x1 + x2) * 0.5 / max(img_w, 1)
        cy = (y1 + y2) * 0.5 / max(img_h, 1)
        hw = (x2 - x1) / max(img_w, 1) * 0.25
        hh = (y2 - y1) / max(img_h, 1) * 0.25
        px1 = max(0, min(dw - 1, int((cx - hw) * dw)))
        px2 = max(px1 + 1, min(dw, int((cx + hw) * dw)))
        py1 = max(0, min(dh - 1, int((cy - hh) * dh)))
        py2 = max(py1 + 1, min(dh, int((cy + hh) * dh)))
        roi = dmap[py1:py2, px1:px2]
        return float(np.percentile(roi, 70)) if roi.size else p05

    k_samples = []
    for d in detections:
        if d["conf"] < 0.45:
            continue
        if not (0.6 <= d["meters"] <= 6.0):
            continue
        disp = box_disp(d["box"])
        k_samples.append(d["meters"] * max(0.05, disp - p05))

    if k_samples:
        scale_k = max(0.8, min(16.0, float(np.median(k_samples))))
    else:
        floor_roi = dmap[int(dh * 0.80) : int(dh * 0.95), int(dw * 0.30) : int(dw * 0.70)]
        floor_disp = float(np.median(floor_roi)) if floor_roi.size else p05 + 0.5
        scale_k = max(1.2, min(12.0, 1.8 * max(0.10, floor_disp - p05)))

    for d in detections:
        disp = box_disp(d["box"])
        depth_m = round(max(0.25, min(10.0, scale_k / max(0.05, disp - p05))), 2)
        d["yolo_meters"] = d["meters"]
        d["depth_meters"] = depth_m
        fused_m, fused_band = fuse_meters_with_depth(d["meters"], depth_m)
        d["meters"] = fused_m
        d["band"] = fused_band

    def reg_pct(nx1: float, ny1: float, nx2: float, ny2: float, pct: float) -> float:
        px1, px2 = max(0, int(nx1 * dw)), max(1, min(dw, int(nx2 * dw)))
        py1, py2 = max(0, int(ny1 * dh)), max(1, min(dh, int(ny2 * dh)))
        roi = dmap[py1:py2, px1:px2]
        return float(np.percentile(roi, pct)) if roi.size else p05

    def norm_close(v: float) -> float:
        return max(0.0, min(1.0, (v - p05) / drange))

    def overlap_ratio(ax1: float, ay1: float, ax2: float, ay2: float, bnorm: list[float]) -> float:
        bx1, by1, bw, bh = bnorm
        bx2, by2 = bx1 + bw, by1 + bh
        iw = max(0.0, min(ax2, bx2) - max(ax1, bx1))
        ih = max(0.0, min(ay2, by2) - max(ay1, by1))
        return (iw * ih) / max(1e-6, (ax2 - ax1) * (ay2 - ay1))

    corridors = {}
    hazards = []
    for z, (x1, x2) in (("left", (0.08, 0.33)), ("center", (0.33, 0.67)), ("right", (0.67, 0.92))):
        disp = reg_pct(x1, 0.22, x2, 0.72, 80)
        closeness = norm_close(disp)
        meters = round(max(0.25, min(10.0, scale_k / max(0.05, disp - p05))), 2)
        corridors[z] = meters
        covered = any(overlap_ratio(x1, 0.22, x2, 0.72, d["box_norm"]) >= 0.35 for d in detections)
        if not covered and closeness >= 0.74 and meters <= 2.2:
            tier = "critical" if (meters <= 1.25 and z == "center") else ("warning" if meters <= 1.85 else "info")
            z_vi = {"left": "bên trái", "right": "bên phải", "center": "phía trước"}[z]
            msg = f"Dừng lại. Vật cản lạ rất gần {z_vi}." if tier == "critical" else f"Cẩn thận. Vật cản lạ gần {z_vi}."
            hazards.append(
                {
                    "type": "unknown_obstacle",
                    "zone": z,
                    "meters": meters,
                    "tier": tier,
                    "closeness": round(closeness, 2),
                    "text": msg,
                    "box_norm": [x1, 0.22, x2 - x1, 0.50],
                }
            )

    near_f = reg_pct(0.28, 0.82, 0.72, 0.95, 50)
    mid_f = reg_pct(0.28, 0.68, 0.72, 0.82, 50)
    far_f = reg_pct(0.28, 0.56, 0.72, 0.68, 50)
    drop_ratio = (near_f - mid_f) / drange
    if norm_close(near_f) >= 0.55 and drop_ratio >= 0.36 and mid_f < near_f - 0.15 * drange and far_f <= mid_f + 0.08 * drange:
        hazards.append(
            {
                "type": "drop_off",
                "zone": "center",
                "meters": round(max(0.7, min(2.0, scale_k / max(0.05, near_f - p05))), 2),
                "tier": "warning",
                "closeness": round(norm_close(near_f), 2),
                "text": "Cẩn thận. Có bậc xuống hoặc hố sâu phía trước.",
                "box_norm": [0.28, 0.68, 0.44, 0.27],
            }
        )

    heatmap_uri = None
    if show_heatmap:
        norm_u8 = np.clip((dmap - p05) / drange * 255.0, 0, 255).astype(np.uint8)
        colored = cv2.applyColorMap(norm_u8, cv2.COLORMAP_INFERNO)
        target_w = 360
        target_h = max(120, round(target_w * img_h / max(img_w, 1)))
        resized_hm = cv2.resize(colored, (target_w, target_h), interpolation=cv2.INTER_LINEAR)
        ok_enc, buf = cv2.imencode(".jpg", resized_hm, [int(cv2.IMWRITE_JPEG_QUALITY), 85])
        if ok_enc:
            heatmap_uri = "data:image/jpeg;base64," + base64.b64encode(buf.tobytes()).decode("ascii")

    return {
        "inference_ms": depth_ms,
        "corridors": corridors,
        "hazards": hazards,
        "drop_off_score": round(max(0.0, drop_ratio), 2),
        "heatmap_data_uri": heatmap_uri,
    }, depth_ms


def build_alert_text(dets: list[dict], depth_hazards: list[dict] | None = None) -> str:
    rank = {"critical": 3, "warning": 2, "info": 1, "none": 0}
    candidates: list[tuple[int, float, float, str]] = []
    for d in dets:
        lead = "Dừng lại." if d["tier"] == "critical" else ("Cẩn thận." if d["tier"] == "warning" else "")
        zone_vi = {"left": "bên trái", "right": "bên phải", "center": "phía trước"}[d["zone"]]
        if d["band"] == "near":
            dist_vi = "rất gần"
        elif d["band"] == "mid":
            dist_vi = "cách hai bước"
        else:
            dist_vi = f"cách {d['meters']:.1f} mét"
        text = f"{lead} {d['vi'].capitalize()} {zone_vi}, {dist_vi}.".strip()
        candidates.append((rank.get(d["tier"], 0), -d["meters"], d["conf"], text))
    for h in (depth_hazards or []):
        candidates.append((rank.get(h["tier"], 0), -h["meters"], h["closeness"], h["text"]))
    if not candidates:
        return "Đường thoáng — chưa thấy vật cản."
    return max(candidates, key=lambda x: (x[0], x[1], x[2]))[3]


app = FastAPI(title="VocalVision Web Tester")


@app.on_event("startup")
def _warmup() -> None:
    get_session("coco")
    get_depth_session()


@app.get("/api/health")
def health() -> JSONResponse:
    return JSONResponse(
        {
            "ok": True,
            "loaded_models": list(_sessions.keys()),
            "available_models": {k: v.name for k, v in MODEL_FILES.items() if v.is_file()},
            "depth_available": DEPTH_MODEL_FILE.is_file(),
            "depth_model": DEPTH_MODEL_FILE.name if DEPTH_MODEL_FILE.is_file() else None,
        }
    )


@app.get("/api/sample/{name}")
def get_sample(name: str) -> FileResponse:
    if name not in ("bus.jpg", "zidane.jpg"):
        raise HTTPException(status_code=404, detail="Sample not found")
    path = SAMPLES_DIR / name
    if not path.is_file():
        raise HTTPException(status_code=404, detail="Sample missing on disk")
    return FileResponse(path, media_type="image/jpeg")


@app.post("/api/detect")
async def detect(
    file: UploadFile = File(...),
    model: str = Query("coco", pattern="^(coco|o365|vn)$"),
    conf: float = Query(0.35, ge=0.10, le=0.95),
    show_all: bool = Query(False),
    use_depth: bool = Query(True),
    show_heatmap: bool = Query(True),
) -> JSONResponse:
    t_start = time.perf_counter()
    raw = await file.read()
    arr = np.frombuffer(raw, dtype=np.uint8)
    img = cv2.imdecode(arr, cv2.IMREAD_COLOR)
    if img is None:
        raise HTTPException(status_code=400, detail="Không giải mã được ảnh")

    img_h, img_w = img.shape[:2]
    tensor, ratio, pad_l, pad_t = letterbox_bgr(img, 640)

    sess = get_session(model)
    inp_name = sess.get_inputs()[0].name
    t_inf0 = time.perf_counter()
    out = sess.run(None, {inp_name: tensor})[0]
    inference_ms = round((time.perf_counter() - t_inf0) * 1000.0, 1)

    specs = COCO_SPECS if model == "coco" else (VN_SPECS if model == "vn" else O365_SPECS)
    fallback = specs.get(-1) or ClassSpec(-1, "object", "vật cản", "object", 0.8, 0.4, "stationary", 0.4, True, False, False)
    num_classes = 80 if model == "coco" else (86 if model == "vn" else 365)

    rows = out[0]  # [300, 6] -> x1, y1, x2, y2, score, cls
    candidates = []
    min_decode_conf = conf if show_all else max(0.20, min(0.85, conf - 0.05))
    for row in rows:
        rx1, ry1, rx2, ry2, score, raw_cls = [float(v) for v in row]
        if not math.isfinite(score) or score < min_decode_conf or not math.isfinite(raw_cls):
            continue
        cid = int(round(raw_cls))
        if cid < 0 or cid >= num_classes:
            continue
        spec = specs.get(cid, fallback)
        if not show_all:
            if spec.group == "ignored" or not spec.enabled:
                continue
            if score < effective_conf_for_spec(spec, conf):
                continue
        x1 = max(0.0, min((rx1 - pad_l) / ratio, float(img_w)))
        y1 = max(0.0, min((ry1 - pad_t) / ratio, float(img_h)))
        x2 = max(0.0, min((rx2 - pad_l) / ratio, float(img_w)))
        y2 = max(0.0, min((ry2 - pad_t) / ratio, float(img_h)))
        if x2 <= x1 or y2 <= y1:
            continue
        if (y2 - y1) < 0.02 * img_h and not show_all:
            continue
        candidates.append((cid, score, (x1, y1, x2, y2), spec))

    candidates.sort(key=lambda item: -item[1])
    kept = []
    for cand in candidates:
        cid, score, box, spec = cand
        if any(
            (k[0] == cid and iou_xyxy(k[2], box) > 0.70)
            or (k[0] != cid and iou_xyxy(k[2], box) > 0.65 and should_suppress_cross_class(k[3], spec))
            for k in kept
        ):
            continue
        kept.append(cand)

    detections = []
    for cid, score, box, spec in kept:
        zone, meters, band, tier = estimate_distance_and_tier(box, img_w, img_h, spec)
        detections.append(
            {
                "id": cid,
                "key": spec.key,
                "vi": spec.vi,
                "en": spec.en,
                "conf": round(score, 3),
                "box": [round(v, 1) for v in box],
                "box_norm": [
                    round(box[0] / img_w, 4),
                    round(box[1] / img_h, 4),
                    round((box[2] - box[0]) / img_w, 4),
                    round((box[3] - box[1]) / img_h, 4),
                ],
                "zone": zone,
                "meters": meters,
                "band": band,
                "tier": tier,
            }
        )

    depth_info = None
    depth_ms = 0.0
    if use_depth:
        depth_info, depth_ms = infer_depth_and_fuse(
            img,
            detections,
            img_w,
            img_h,
            show_heatmap=show_heatmap,
        )

    total_ms = round((time.perf_counter() - t_start) * 1000.0, 1)
    return JSONResponse(
        {
            "model": model,
            "model_file": MODEL_FILES[model].name,
            "img_w": img_w,
            "img_h": img_h,
            "inference_ms": inference_ms,
            "depth_ms": depth_ms,
            "total_ms": total_ms,
            "alert_text": build_alert_text(detections, depth_info["hazards"] if depth_info else None),
            "detections": detections,
            "depth": depth_info,
        }
    )


HTML_PAGE = r"""<!doctype html>
<html lang="vi">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>VocalVision Web Tester — YOLO26m & YOLO26s</title>
  <style>
    :root {
      --bg: #0B0F19;
      --surface: #151B2B;
      --raised: #1E2638;
      --border: #26324A;
      --fg: #FFFFFF;
      --dim: #C4C9D4;
      --accent: #FFD60A;
      --cyan: #00E5FF;
      --info: #32D74B;
      --warn: #FF9F0A;
      --crit: #FF6B73;
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      font-family: system-ui, -apple-system, Segoe UI, Roboto, sans-serif;
      background: var(--bg);
      color: var(--fg);
      min-height: 100vh;
      display: flex;
      flex-direction: column;
    }
    header {
      padding: 14px 20px;
      background: var(--surface);
      border-bottom: 1px solid var(--border);
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: space-between;
      gap: 12px;
    }
    .brand { display: flex; align-items: center; gap: 10px; font-weight: 800; font-size: 20px; }
    .badge {
      font-size: 12px; font-weight: 700; padding: 4px 10px; border-radius: 999px;
      background: rgba(0, 229, 255, 0.14); color: var(--cyan); border: 1px solid rgba(0, 229, 255, 0.4);
    }
    .stats { display: flex; gap: 10px; flex-wrap: wrap; font-size: 13px; color: var(--dim); }
    .stat-pill {
      background: var(--raised); border: 1px solid var(--border);
      padding: 6px 12px; border-radius: 10px; font-weight: 600;
    }
    main {
      flex: 1;
      display: grid;
      grid-template-columns: minmax(0, 1.55fr) minmax(320px, 1fr);
      gap: 16px;
      padding: 16px 20px;
      max-width: 1440px;
      width: 100%;
      margin: 0 auto;
    }
    @media (max-width: 960px) {
      main { grid-template-columns: 1fr; }
    }
    .panel {
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 18px;
      padding: 14px;
      display: flex;
      flex-direction: column;
      gap: 12px;
    }
    .stage {
      position: relative;
      background: #060910;
      border-radius: 14px;
      border: 2px solid var(--border);
      overflow: hidden;
      min-height: 420px;
      display: flex;
      align-items: center;
      justify-content: center;
    }
    #canvas {
      max-width: 100%;
      max-height: 70vh;
      display: block;
    }
    #video { display: none; }
    .placeholder {
      position: absolute;
      inset: 0;
      display: flex;
      flex-direction: column;
      align-items: center;
      justify-content: center;
      gap: 10px;
      color: var(--dim);
      text-align: center;
      padding: 24px;
      pointer-events: none;
    }
    .alert-bar {
      padding: 14px 16px;
      border-radius: 14px;
      background: var(--raised);
      border: 2px solid var(--cyan);
      font-size: 19px;
      font-weight: 800;
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 10px;
    }
    .alert-bar.critical { border-color: var(--crit); color: var(--crit); }
    .alert-bar.warning { border-color: var(--warn); color: var(--warn); }
    .alert-bar.info { border-color: var(--info); color: var(--info); }
    .btn-row { display: flex; flex-wrap: wrap; gap: 10px; }
    button, .file-btn {
      cursor: pointer;
      border: 1px solid var(--border);
      background: var(--raised);
      color: var(--fg);
      font-weight: 700;
      font-size: 14px;
      padding: 11px 16px;
      border-radius: 12px;
      transition: transform 0.08s ease, border-color 0.15s ease;
      display: inline-flex;
      align-items: center;
      gap: 8px;
    }
    button:hover, .file-btn:hover { border-color: var(--cyan); }
    button:active { transform: scale(0.98); }
    button.primary {
      background: var(--accent);
      color: #0B0F19;
      border-color: var(--accent);
    }
    button.danger {
      background: var(--crit);
      color: #0B0F19;
      border-color: var(--crit);
    }
    .control-group {
      background: var(--raised);
      border: 1px solid var(--border);
      border-radius: 14px;
      padding: 12px 14px;
      display: flex;
      flex-direction: column;
      gap: 10px;
    }
    .control-title { font-size: 13px; color: var(--dim); font-weight: 700; text-transform: uppercase; letter-spacing: 0.4px; }
    .seg { display: grid; grid-template-columns: repeat(3, 1fr); gap: 8px; }
    .seg button { justify-content: center; padding: 10px 8px; font-size: 13px; }
    .seg button:disabled { opacity: 0.45; cursor: not-allowed; }
    .seg button.active {
      background: rgba(0, 229, 255, 0.16);
      border-color: var(--cyan);
      color: var(--cyan);
    }
    .depth-box {
      display: none;
      background: var(--raised);
      border: 1px solid var(--border);
      border-radius: 14px;
      padding: 10px 12px;
      gap: 10px;
      align-items: center;
      flex-wrap: wrap;
    }
    .depth-box.show { display: flex; }
    .depth-img {
      width: 220px;
      max-width: 100%;
      border-radius: 10px;
      border: 1px solid var(--border);
      display: block;
    }
    .depth-meta { flex: 1; min-width: 180px; display: flex; flex-direction: column; gap: 6px; font-size: 13px; }
    .corridor-row { display: flex; gap: 8px; flex-wrap: wrap; }
    .corridor-chip {
      background: var(--surface); border: 1px solid var(--border);
      border-radius: 8px; padding: 4px 9px; font-weight: 700;
    }
    label.row {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 12px;
      font-size: 14px;
      font-weight: 600;
      cursor: pointer;
    }
    input[type="range"] { width: 100%; accent-color: var(--accent); }
    input[type="checkbox"] { width: 18px; height: 18px; accent-color: var(--cyan); }
    .det-list {
      display: flex;
      flex-direction: column;
      gap: 8px;
      max-height: 360px;
      overflow-y: auto;
    }
    .det-item {
      background: var(--raised);
      border: 1px solid var(--border);
      border-left: 4px solid var(--info);
      border-radius: 10px;
      padding: 10px 12px;
      display: flex;
      justify-content: space-between;
      align-items: center;
      gap: 8px;
      font-size: 14px;
    }
    .det-item.critical { border-left-color: var(--crit); }
    .det-item.warning { border-left-color: var(--warn); }
    .det-sub { font-size: 12px; color: var(--dim); margin-top: 2px; }
  </style>
</head>
<body>
  <header>
    <div class="brand">
      <span>🛡️ VocalVision Web Tester</span>
      <span class="badge" id="modelBadge">YOLO26m · COCO 80 lớp</span>
    </div>
    <div class="stats">
      <div class="stat-pill">YOLO: <span id="statInf">—</span></div>
      <div class="stat-pill">Depth: <span id="statDepth">—</span></div>
      <div class="stat-pill">Tổng: <span id="statTotal">—</span></div>
      <div class="stat-pill">FPS: <span id="statFps">—</span></div>
      <div class="stat-pill">Vật thể: <span id="statCount">0</span></div>
    </div>
  </header>

  <main>
    <section class="panel">
      <div class="btn-row">
        <button class="primary" id="btnCam">📷 Bật Webcam</button>
        <label class="file-btn">🖼️ Chọn ảnh từ máy<input id="fileInput" type="file" accept="image/*" hidden /></label>
        <button id="btnSampleBus">🚌 Ảnh mẫu bus.jpg</button>
        <button id="btnSampleZidane">🧑 Ảnh mẫu zidane.jpg</button>
      </div>

      <div class="stage" id="dropZone">
        <video id="video" playsinline muted></video>
        <canvas id="canvas" width="640" height="480"></canvas>
        <div class="placeholder" id="placeholder">
          <div style="font-size: 20px; font-weight: 800; color: var(--fg);">Bấm "Bật Webcam" hoặc chọn / kéo thả ảnh vào đây</div>
          <div>Chạy trực tiếp <b>YOLO26</b> + <b>Depth Anything V2 Small</b> qua ONNX Runtime CPU</div>
        </div>
      </div>

      <div class="depth-box" id="depthBox">
        <img class="depth-img" id="depthImg" alt="Depth Anything V2 Heatmap" />
        <div class="depth-meta">
          <div style="font-weight:800; color:var(--cyan);">🗺️ Bản đồ độ sâu (Depth Anything V2 Small ONNX)</div>
          <div class="corridor-row" id="corridorRow"></div>
          <div id="depthHazardNote" style="color:var(--dim);">Đang chờ phân tích độ sâu...</div>
        </div>
      </div>

      <div class="alert-bar" id="alertBar">
        <span id="alertText">Sẵn sàng kiểm thử.</span>
      </div>
    </section>

    <aside class="panel">
      <div class="control-group">
        <div class="control-title">Mô hình nhận diện</div>
        <div class="seg">
          <button id="btnCoco" class="active">YOLO26m (80)</button>
          <button id="btnO365">YOLO26s (365)</button>
          <button id="btnVn">YOLO26m-VN (86)</button>
        </div>
      </div>

      <div class="control-group">
        <div class="control-title">Ngưỡng tin cậy: <span id="confVal" style="color:var(--accent)">0.35</span></div>
        <input id="confRange" type="range" min="0.15" max="0.85" step="0.05" value="0.35" />
        <label class="row">
          <span>Kết hợp Depth Anything V2 (đo sâu &amp; vật cản lạ)</span>
          <input id="chkDepth" type="checkbox" checked />
        </label>
        <label class="row">
          <span>Hiện bản đồ độ sâu (Heatmap)</span>
          <input id="chkHeatmap" type="checkbox" checked />
        </label>
        <label class="row">
          <span>Hiện tất cả lớp (kể cả vật nhỏ)</span>
          <input id="chkAll" type="checkbox" />
        </label>
        <label class="row">
          <span>Đọc cảnh báo bằng giọng nói</span>
          <input id="chkSpeak" type="checkbox" />
        </label>
      </div>

      <div class="control-group" style="flex:1">
        <div class="control-title">Danh sách vật thể phát hiện</div>
        <div class="det-list" id="detList">
          <div style="color:var(--dim); font-size:13px;">Chưa có dữ liệu.</div>
        </div>
      </div>
    </aside>
  </main>

  <script>
    const video = document.getElementById('video');
    const canvas = document.getElementById('canvas');
    const ctx = canvas.getContext('2d');
    const placeholder = document.getElementById('placeholder');
    const btnCam = document.getElementById('btnCam');
    const fileInput = document.getElementById('fileInput');
    const btnSampleBus = document.getElementById('btnSampleBus');
    const btnSampleZidane = document.getElementById('btnSampleZidane');
    const btnCoco = document.getElementById('btnCoco');
    const btnO365 = document.getElementById('btnO365');
    const btnVn = document.getElementById('btnVn');
    const confRange = document.getElementById('confRange');
    const confVal = document.getElementById('confVal');
    const chkDepth = document.getElementById('chkDepth');
    const chkHeatmap = document.getElementById('chkHeatmap');
    const chkAll = document.getElementById('chkAll');
    const chkSpeak = document.getElementById('chkSpeak');
    const modelBadge = document.getElementById('modelBadge');
    const alertBar = document.getElementById('alertBar');
    const alertText = document.getElementById('alertText');
    const detList = document.getElementById('detList');
    const statInf = document.getElementById('statInf');
    const statDepth = document.getElementById('statDepth');
    const statTotal = document.getElementById('statTotal');
    const statFps = document.getElementById('statFps');
    const statCount = document.getElementById('statCount');
    const depthBox = document.getElementById('depthBox');
    const depthImg = document.getElementById('depthImg');
    const corridorRow = document.getElementById('corridorRow');
    const depthHazardNote = document.getElementById('depthHazardNote');

    fetch('/api/health').then(r => r.json()).then(h => {
      if (!h.available_models || !h.available_models.vn) {
        btnVn.disabled = true;
        btnVn.title = 'Chưa có yolo26m_vn.onnx (cần fine-tune bằng tool/vn_street_finetune)';
      }
      if (!h.depth_available) {
        chkDepth.checked = false;
        chkDepth.disabled = true;
      }
    }).catch(() => {});

    let currentModel = 'coco';
    let camStream = null;
    let camActive = false;
    let busy = false;
    let lastImageBlob = null;
    let lastSpokenAt = 0;
    let lastSpokenText = '';
    let frameTimes = [];

    const offscreen = document.createElement('canvas');
    const offCtx = offscreen.getContext('2d');

    function tierColor(tier) {
      if (tier === 'critical') return '#FF6B73';
      if (tier === 'warning') return '#FF9F0A';
      if (tier === 'info') return '#32D74B';
      return '#00E5FF';
    }

    function zoneVi(z) {
      return z === 'left' ? 'Trái' : (z === 'right' ? 'Phải' : 'Chính diện');
    }

    function maybeSpeak(text) {
      if (!chkSpeak.checked || !window.speechSynthesis) return;
      if (!text || text === 'Chưa thấy vật cản.') return;
      const now = performance.now();
      if (text === lastSpokenText && now - lastSpokenAt < 4000) return;
      if (now - lastSpokenAt < 2500) return;
      lastSpokenAt = now;
      lastSpokenText = text;
      const u = new SpeechSynthesisUtterance(text);
      u.lang = 'vi-VN';
      u.rate = 1.0;
      window.speechSynthesis.cancel();
      window.speechSynthesis.speak(u);
    }

    function drawOverlay(imgSource, data) {
      const w = data.img_w;
      const h = data.img_h;
      if (canvas.width !== w || canvas.height !== h) {
        canvas.width = w;
        canvas.height = h;
      }
      placeholder.style.display = 'none';
      ctx.drawImage(imgSource, 0, 0, w, h);

      // 3 radar lanes
      ctx.save();
      ctx.strokeStyle = 'rgba(255,255,255,0.22)';
      ctx.lineWidth = Math.max(1, w / 500);
      ctx.setLineDash([8, 6]);
      for (const fx of [1 / 3, 2 / 3]) {
        ctx.beginPath();
        ctx.moveTo(w * fx, 0);
        ctx.lineTo(w * fx, h);
        ctx.stroke();
      }
      ctx.restore();

      const fontSize = Math.max(14, Math.round(w / 40));
      ctx.font = `800 ${fontSize}px system-ui, sans-serif`;
      for (const d of data.detections) {
        const [x1, y1, x2, y2] = d.box;
        const color = tierColor(d.tier);
        ctx.strokeStyle = color;
        ctx.lineWidth = d.tier === 'critical' ? 4 : 2.5;
        ctx.strokeRect(x1, y1, x2 - x1, y2 - y1);

        ctx.fillStyle = color + '22';
        ctx.fillRect(x1, y1, x2 - x1, y2 - y1);

        const label = `${d.vi.toUpperCase()} ${(d.conf * 100).toFixed(0)}% · ${d.meters.toFixed(1)}m`;
        const tw = ctx.measureText(label).width;
        const padX = 8;
        const lh = fontSize + 10;
        const ly = y1 - lh - 2 >= 0 ? y1 - lh - 2 : y1 + 2;
        ctx.fillStyle = color;
        ctx.fillRect(x1, ly, tw + padX * 2, lh);
        ctx.fillStyle = '#0B0F19';
        ctx.fillText(label, x1 + padX, ly + fontSize + 2);
      }

      // Unknown Depth hazards overlay (dashed cyan/amber boxes)
      const hazards = data.depth?.hazards || [];
      for (const hz of hazards) {
        const [nx, ny, nw, nh] = hz.box_norm;
        const hx = nx * w, hy = ny * h, hw = nw * w, hh = nh * h;
        const hCol = hz.tier === 'critical' ? '#FF6B73' : '#00E5FF';
        ctx.save();
        ctx.strokeStyle = hCol;
        ctx.lineWidth = 3;
        ctx.setLineDash([10, 6]);
        ctx.strokeRect(hx, hy, hw, hh);
        ctx.restore();
        const tag = hz.type === 'drop_off' ? `BẬC XUỐNG / HỐ ~${hz.meters.toFixed(1)}m` : `VẬT CẢN LẠ ~${hz.meters.toFixed(1)}m`;
        const tw = ctx.measureText(tag).width;
        ctx.fillStyle = hCol;
        ctx.fillRect(hx + 4, hy + 4, tw + 14, fontSize + 8);
        ctx.fillStyle = '#0B0F19';
        ctx.fillText(tag, hx + 11, hy + fontSize + 6);
      }

      // Stats + alert
      statInf.textContent = `${data.inference_ms} ms`;
      statDepth.textContent = data.depth_ms > 0 ? `${data.depth_ms} ms` : 'Tắt';
      statTotal.textContent = `${data.total_ms} ms`;
      statCount.textContent = String(data.detections.length);

      if (data.depth && data.depth.heatmap_data_uri && chkHeatmap.checked) {
        depthBox.classList.add('show');
        depthImg.src = data.depth.heatmap_data_uri;
        const c = data.depth.corridors || {};
        corridorRow.innerHTML = `
          <span class="corridor-chip">Trái: ${(c.left ?? 0).toFixed(1)}m</span>
          <span class="corridor-chip" style="border-color:var(--cyan);color:var(--cyan)">Chính diện: ${(c.center ?? 0).toFixed(1)}m</span>
          <span class="corridor-chip">Phải: ${(c.right ?? 0).toFixed(1)}m</span>
        `;
        depthHazardNote.textContent = hazards.length > 0
          ? hazards.map(h => h.text).join(' ')
          : `Độ tụt nền: ${(data.depth.drop_off_score * 100).toFixed(0)}% (Bình thường)`;
      } else {
        depthBox.classList.remove('show');
      }

      const now = performance.now();
      frameTimes.push(now);
      frameTimes = frameTimes.filter(t => now - t <= 2000);
      if (camActive && frameTimes.length >= 2) {
        const fps = ((frameTimes.length - 1) * 1000) / (now - frameTimes[0]);
        statFps.textContent = fps.toFixed(1);
      } else if (!camActive) {
        statFps.textContent = (1000 / Math.max(data.total_ms, 1)).toFixed(1);
      }

      const topTier = data.detections[0]?.tier || hazards[0]?.tier || '';
      alertBar.className = 'alert-bar ' + topTier;
      alertText.textContent = data.alert_text;
      maybeSpeak(data.alert_text);

      if (data.detections.length === 0 && hazards.length === 0) {
        detList.innerHTML = '<div style="color:var(--dim); font-size:13px;">Không phát hiện vật nào vượt ngưỡng hiện tại.</div>';
      } else {
        const yoloRows = data.detections.map(d => {
          const depthSub = d.depth_meters != null
            ? ` · YOLO ${d.yolo_meters.toFixed(1)}m / Depth ${d.depth_meters.toFixed(1)}m`
            : '';
          return `
          <div class="det-item ${d.tier}">
            <div>
              <div style="font-weight:800">${d.vi} <span style="color:var(--dim);font-weight:600">(${d.en})</span></div>
              <div class="det-sub">${zoneVi(d.zone)} · <b>${d.meters.toFixed(1)}m</b>${depthSub} · ${d.tier}</div>
            </div>
            <div style="font-weight:800; color:${tierColor(d.tier)}">${(d.conf * 100).toFixed(0)}%</div>
          </div>`;
        });
        const depthRows = hazards.map(h => `
          <div class="det-item ${h.tier}">
            <div>
              <div style="font-weight:800; color:var(--cyan)">${h.type === 'drop_off' ? '⚠️ Bậc xuống / Hố sâu' : '🧱 Vật cản lạ (Depth)'}</div>
              <div class="det-sub">${h.text} (~${h.meters.toFixed(1)}m)</div>
            </div>
            <div style="font-weight:800; color:var(--cyan)">${(h.closeness * 100).toFixed(0)}%</div>
          </div>`);
        detList.innerHTML = [...yoloRows, ...depthRows].join('');
      }
    }

    async function sendBlobForDetect(blob, imgSource) {
      if (busy) return;
      busy = true;
      try {
        const fd = new FormData();
        fd.append('file', blob, 'frame.jpg');
        const url = `/api/detect?model=${currentModel}&conf=${confRange.value}&show_all=${chkAll.checked}&use_depth=${chkDepth.checked}&show_heatmap=${chkHeatmap.checked}`;
        const res = await fetch(url, { method: 'POST', body: fd });
        if (!res.ok) throw new Error(await res.text());
        const data = await res.json();
        drawOverlay(imgSource, data);
      } catch (err) {
        alertBar.className = 'alert-bar critical';
        alertText.textContent = 'Lỗi nhận diện: ' + err.message;
      } finally {
        busy = false;
      }
    }

    async function detectStaticBlob(blob) {
      lastImageBlob = blob;
      const bmp = await createImageBitmap(blob);
      await sendBlobForDetect(blob, bmp);
    }

    async function camLoop() {
      if (!camActive) return;
      if (video.readyState >= 2 && !busy) {
        const w = video.videoWidth || 1280;
        const h = video.videoHeight || 720;
        if (offscreen.width !== w || offscreen.height !== h) {
          offscreen.width = w;
          offscreen.height = h;
        }
        offCtx.drawImage(video, 0, 0, w, h);
        const blob = await new Promise(r => offscreen.toBlob(r, 'image/jpeg', 0.85));
        if (blob && camActive) {
          await sendBlobForDetect(blob, offscreen);
        }
      }
      if (camActive) requestAnimationFrame(camLoop);
    }

    async function startCam() {
      try {
        camStream = await navigator.mediaDevices.getUserMedia({
          video: { width: { ideal: 1280 }, height: { ideal: 720 }, facingMode: 'environment' },
          audio: false,
        });
        video.srcObject = camStream;
        await video.play();
        camActive = true;
        frameTimes = [];
        btnCam.textContent = '⏹️ Tắt Webcam';
        btnCam.className = 'danger';
        requestAnimationFrame(camLoop);
      } catch (err) {
        alertBar.className = 'alert-bar critical';
        alertText.textContent = 'Không mở được Webcam: ' + err.message;
      }
    }

    function stopCam() {
      camActive = false;
      if (camStream) {
        camStream.getTracks().forEach(t => t.stop());
        camStream = null;
      }
      video.srcObject = null;
      btnCam.textContent = '📷 Bật Webcam';
      btnCam.className = 'primary';
    }

    btnCam.addEventListener('click', () => (camActive ? stopCam() : startCam()));

    fileInput.addEventListener('change', async (e) => {
      const f = e.target.files?.[0];
      if (!f) return;
      stopCam();
      await detectStaticBlob(f);
    });

    const dropZone = document.getElementById('dropZone');
    dropZone.addEventListener('dragover', (e) => e.preventDefault());
    dropZone.addEventListener('drop', async (e) => {
      e.preventDefault();
      const f = e.dataTransfer.files?.[0];
      if (!f) return;
      stopCam();
      await detectStaticBlob(f);
    });

    async function loadSample(name) {
      stopCam();
      const res = await fetch(`/api/sample/${name}`);
      const blob = await res.blob();
      await detectStaticBlob(blob);
    }

    btnSampleBus.addEventListener('click', () => loadSample('bus.jpg'));
    btnSampleZidane.addEventListener('click', () => loadSample('zidane.jpg'));

    function setModel(m) {
      currentModel = m;
      btnCoco.classList.toggle('active', m === 'coco');
      btnO365.classList.toggle('active', m === 'o365');
      btnVn.classList.toggle('active', m === 'vn');
      modelBadge.textContent = m === 'coco'
        ? 'YOLO26m · COCO 80 lớp'
        : (m === 'vn' ? 'YOLO26m-VN · Đường phố VN 86 lớp' : 'YOLO26s · Objects365 365 lớp');
      if (!camActive && lastImageBlob) detectStaticBlob(lastImageBlob);
    }

    btnCoco.addEventListener('click', () => setModel('coco'));
    btnO365.addEventListener('click', () => setModel('o365'));
    btnVn.addEventListener('click', () => setModel('vn'));
    confRange.addEventListener('input', () => {
      confVal.textContent = Number(confRange.value).toFixed(2);
    });
    confRange.addEventListener('change', () => {
      if (!camActive && lastImageBlob) detectStaticBlob(lastImageBlob);
    });
    chkDepth.addEventListener('change', () => {
      if (!camActive && lastImageBlob) detectStaticBlob(lastImageBlob);
    });
    chkHeatmap.addEventListener('change', () => {
      if (!camActive && lastImageBlob) detectStaticBlob(lastImageBlob);
    });
    chkAll.addEventListener('change', () => {
      if (!camActive && lastImageBlob) detectStaticBlob(lastImageBlob);
    });
  </script>
</body>
</html>
"""


@app.get("/", response_class=HTMLResponse)
def index() -> HTMLResponse:
    return HTMLResponse(HTML_PAGE)


if __name__ == "__main__":
    uvicorn.run(app, host="127.0.0.1", port=8765, log_level="info")
