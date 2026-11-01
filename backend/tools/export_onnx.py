"""Export YOLOv8n sang ONNX + dựng golden fixture cho phần nhìn trên thiết bị.

Chạy:  python tools/export_onnx.py
Ra:    models/yolov8n.onnx           (copy vào app/assets/models/ khi build)
       ../app/test/fixtures/golden_detector.json
       ../app/test/fixtures/bus.jpg

Fixture gồm:
  - anchors thưa (chỉ ô có điểm > 0.02) để test giải mã tensor + NMS trong Dart
    mà không phải nhét 2.8 MB nổi vào git; tensor Dart dựng sẽ zero phần còn lại,
    tương đương vì điểm 0 bị ngưỡng loại.
  - box kỳ vọng do chính pipeline Dart-sắp-port (letterbox của tôi) tính ra,
    kèm box của ultralytics để đối chiếu chéo (không assert, chỉ báo cáo lệch).
"""
from __future__ import annotations

import json
import shutil
import sys
from pathlib import Path

import cv2
import numpy as np

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
APP = HERE.parent / "app"
FIXTURES = APP / "test" / "fixtures"
IMG_SZ = 640
CONF = 0.25
IOU = 0.7
TOPK = 300
SPARSE_MIN = 0.02


def export_model() -> Path:
    from ultralytics import YOLO

    pt = HERE / "models" / "yolov8n.pt"
    onnx = HERE / "models" / "yolov8n.onnx"
    if not onnx.exists():
        YOLO(str(pt)).export(format="onnx", imgsz=IMG_SZ, simplify=True, opset=12)
    if not onnx.exists():
        raise SystemExit("export that, khong ra file onnx")
    return onnx


def letterbox(bgr: np.ndarray, size: int = IMG_SZ) -> tuple[np.ndarray, float, int, int]:
    """Giữ tỉ lệ, padding đối xứng - đúng thuật toán mà Dart sẽ cài lại."""
    h0, w0 = bgr.shape[:2]
    r = min(size / h0, size / w0)
    nw, nh = int(round(w0 * r)), int(round(h0 * r))
    resized = cv2.resize(bgr, (nw, nh), interpolation=cv2.INTER_LINEAR)
    canvas = np.full((size, size, 3), 114, dtype=np.uint8)
    top, left = (size - nh) // 2, (size - nw) // 2
    canvas[top:top + nh, left:left + nw] = resized
    return canvas, r, left, top


def to_tensor(img: np.ndarray) -> np.ndarray:
    rgb = cv2.cvtColor(img, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
    return np.ascontiguousarray(rgb.transpose(2, 0, 1)[None])


def iou(a, b) -> float:
    ax1, ay1, ax2, ay2 = a
    bx1, by1, bx2, by2 = b
    ix1, iy1 = max(ax1, bx1), max(ay1, by1)
    ix2, iy2 = min(ax2, bx2), min(ay2, by2)
    iw, ih = max(0.0, ix2 - ix1), max(0.0, iy2 - iy1)
    inter = iw * ih
    ua = (ax2 - ax1) * (ay2 - ay1) + (bx2 - bx1) * (by2 - by1) - inter
    return inter / ua if ua > 0 else 0.0


def nms(boxes: list, scores: list, classes: list, thr: float = IOU, keep: int = TOPK) -> list[dict]:
    order = sorted(range(len(scores)), key=lambda i: -scores[i])
    out: list[dict] = []
    suppressed = set()
    for i in order:
        if i in suppressed or len(out) >= keep:
            continue
        out.append({"coco_id": classes[i], "conf": round(float(scores[i]), 6),
                    "box": [round(float(v), 3) for v in boxes[i]]})
        for j in range(len(scores)):
            if j != i and j not in suppressed and classes[j] == classes[i] \
                    and iou(boxes[i], boxes[j]) > thr:
                suppressed.add(j)
    return out


def decode(out: np.ndarray, r: float, left: int, top: int, img_w: int, img_h: int) -> list[dict]:
    """[1,84,8400] -> box pixel trong ảnh gốc. Viết tách bạch để Dart port lại.

    Bản xuất ultralytics 8.4 đã giải mã sẵn trong đồ thị ONNX: 4 dòng đầu là
    (cx, cy, w, h) tính bằng pixel của ảnh letterbox 640, KHÔNG phải khoảng cách
    thô tới anchor. Vì vậy không cần làm anchor geometry ở client.
    """
    pred = out[0]                      # 84 x 8400
    cells = pred[4:84].max(axis=0)
    classes = pred[4:84].argmax(axis=0)
    boxes, sc, cl = [], [], []
    for a in np.where(cells >= CONF)[0]:
        cx, cy, bw, bh = (float(v) for v in pred[:4, a])
        sx1, sy1, sx2, sy2 = cx - bw / 2, cy - bh / 2, cx + bw / 2, cy + bh / 2
        boxes.append((clip((sx1 - left) / r, img_w), clip((sy1 - top) / r, img_h),
                      clip((sx2 - left) / r, img_w), clip((sy2 - top) / r, img_h)))
        sc.append(float(cells[a]))
        cl.append(int(classes[a]))
    return nms(boxes, sc, cl)


def clip(v: float, limit: int) -> float:
    return float(min(max(v, 0.0), limit))


def main() -> int:
    import onnx
    import onnxruntime as ort

    onnx_path = export_model()
    model = onnx.load(str(onnx_path))
    sess = ort.InferenceSession(str(onnx_path), providers=["CPUExecutionProvider"])
    inp = sess.get_inputs()[0]
    outp = sess.get_outputs()[0]
    print(f"onnx        : {onnx_path.name} {onnx_path.stat().st_size/1e6:.1f} MB")
    print(f"input       : {inp.name} {inp.shape} {inp.type}")
    print(f"output      : {outp.name} {outp.shape} {outp.type}")
    print(f"ir_version  : {model.ir_version} opset {model.opset_import[0].version}")

    src = Path(sys.argv[1]) if len(sys.argv) > 1 else None
    if src is None:
        import ultralytics
        src = Path(ultralytics.__file__).parent / "assets" / "bus.jpg"
    bgr = cv2.imread(str(src))
    if bgr is None:
        raise SystemExit(f"khong doc duoc anh {src}")
    img_h, img_w = bgr.shape[:2]
    lb, r, left, top = letterbox(bgr)
    tensor = to_tensor(lb)
    out = sess.run([outp.name], {inp.name: tensor})[0].astype(np.float32)
    print(f"raw output  : shape={out.shape} min={out.min():.2f} max={out.max():.2f}")

    my_boxes = decode(out, r, left, top, img_w, img_h)

    # doi chieu cheo voi chinh ultralytics (khai bao bac khac cho cung toan)
    from ultralytics import YOLO
    ref = YOLO(str(HERE / "models" / "yolov8n.pt"))
    res = ref.predict(source=str(src), imgsz=IMG_SZ, conf=CONF, iou=IOU, verbose=False,
                      device="cpu", max_det=TOPK)[0]
    ref_boxes = [{"coco_id": int(c), "conf": round(float(s), 6),
                  "box": [round(float(v), 3) for v in b]}
                 for b, s, c in zip(res.boxes.xyxy.tolist(), res.boxes.conf.tolist(),
                                    res.boxes.cls.tolist())]
    report_cross(my_boxes, ref_boxes)

    # --- anchors thua cho Dart -------------------------------------------------
    pred = out[0]
    cells = pred[4:84].argmax(axis=0)
    scores = pred[4:84].max(axis=0)
    idx = np.where(scores >= SPARSE_MIN)[0]
    cells_rows = []
    for a in idx:
        order = np.argsort(-pred[4:84, a])[:3]
        cells_rows.append({
            "a": int(a),
            "box": [round(float(v), 6) for v in pred[:4, a]],
            "top": [[int(c), round(float(pred[4 + c, a]), 6)] for c in order],
        })
    FIXTURES.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(src, FIXTURES / "bus.jpg")
    payload = {
        "image": {"path": "bus.jpg", "w": img_w, "h": img_h},
        "letterbox": {"size": IMG_SZ, "ratio": round(float(r), 8),
                      "pad_left": left, "pad_top": top},
        "thresholds": {"conf": CONF, "iou": IOU, "max_det": TOPK, "sparse_min": SPARSE_MIN},
        "output_shape": [int(v) for v in out.shape],
        "layout": "xywh_decoded_pixels",        # 4 dòng đầu = cx, cy, w, h pixel (ảnh 640)
        "anchors": cells_rows,
        "expect_boxes": my_boxes,
        "ultralytics_boxes": ref_boxes,
    }
    (FIXTURES / "golden_detector.json").write_text(
        json.dumps(payload, ensure_ascii=False, sort_keys=True), encoding="utf-8")
    print(f"anchors     : {len(cells_rows)} (nguong {SPARSE_MIN})")
    print(f"expect      : {len(my_boxes)} box  -> {FIXTURES / 'golden_detector.json'}")
    dest = APP / "assets" / "models"
    dest.mkdir(parents=True, exist_ok=True)
    copied = dest / onnx_path.name
    if not copied.exists() or copied.stat().st_mtime < onnx_path.stat().st_mtime:
        shutil.copyfile(onnx_path, copied)
    print(f"asset       : {copied} {copied.stat().st_size/1e6:.1f} MB")
    return 0


def report_cross(mine: list[dict], ref: list[dict]) -> None:
    same_class = 0
    deltas = []
    for m in mine:
        best = None
        for x in ref:
            if x["coco_id"] != m["coco_id"]:
                continue
            d = max(abs(a - b) for a, b in zip(m["box"], x["box"]))
            if best is None or d < best:
                best = d
        if best is not None:
            same_class += 1
            deltas.append(best)
    print(f"cross-check : {same_class}/{len(mine)} box khop lop voi ultralytics"
          + (f", lech pixel max {max(deltas):.1f}" if deltas else ""))


if __name__ == "__main__":
    raise SystemExit(main())
