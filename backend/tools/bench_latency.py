"""Đo độ trễ suy luận thật trên máy của anh.

    python tools/bench_latency.py --imgsz 640 --frames 20
    python tools/bench_latency.py --imgsz 416 --tracking false

In ra p50/p95 để so với ngân sách đặc tả §4. Chạy từ thư mục backend/.
"""
from __future__ import annotations

import argparse
import statistics
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import numpy as np  # noqa: E402


def load_frame(width: int, height: int) -> np.ndarray:
    """Ưu tiên ảnh thật của ultralytics; không có thì dùng nhiễu (vẫn đo được tốc độ)."""
    try:
        import cv2
        from ultralytics.utils import ASSETS
        img = cv2.imread(str(Path(ASSETS) / "bus.jpg"))
        if img is not None:
            return cv2.resize(img, (width, height))
    except Exception:
        pass
    rng = np.random.default_rng(0)
    return rng.integers(0, 255, size=(height, width, 3), dtype=np.uint8)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--weights", default="yolov8n.pt")
    ap.add_argument("--device", default="cpu")
    ap.add_argument("--imgsz", type=int, default=640)
    ap.add_argument("--frames", type=int, default=20)
    ap.add_argument("--input", default="640x480", help="WxH khung ảnh gửi vào")
    ap.add_argument("--tracking", default="true")
    args = ap.parse_args()

    from app.vision.detector import YoloDetector

    w, h = (int(v) for v in args.input.lower().split("x"))
    use_track = args.tracking.lower() in ("1", "true", "yes")
    det = YoloDetector(weights=args.weights, device=args.device, imgsz=args.imgsz,
                       use_tracking=use_track, models_dir=Path(__file__).resolve().parents[1] / "models")
    frame = load_frame(w, h)

    t0 = time.perf_counter()
    det.warmup()
    load_s = time.perf_counter() - t0

    lat: list[float] = []
    n_obj = 0
    for _ in range(args.frames):
        s = time.perf_counter()
        dets = det.detect(frame, conf=0.30)
        lat.append((time.perf_counter() - s) * 1000)
        n_obj = max(n_obj, len(dets))

    lat.sort()
    p50 = statistics.median(lat)
    p95 = lat[min(len(lat) - 1, int(0.95 * len(lat)))]
    fps = 1000.0 / p50 if p50 else 0.0
    print("-" * 62)
    print(f" weights={args.weights} imgsz={args.imgsz} device={args.device} "
          f"tracking={use_track}")
    print(f" nạp model + warm-up : {load_s * 1000:8.0f} ms")
    print(f" p50                 : {p50:8.1f} ms   -> {fps:4.1f} FPS")
    print(f" p95                 : {p95:8.1f} ms")
    print(f" min / max           : {lat[0]:8.1f} / {lat[-1]:8.1f} ms")
    print(f" số vật nhiều nhất   : {n_obj}")
    budget = 400 if args.device == "cpu" else 120
    verdict = "ĐẠT" if p95 <= budget else "VƯỢT NGÂN SÁCH"
    print(f" ngân sách p95 {budget} ms : {verdict}")
    print("-" * 62)
    print("Ghi chú: đây là PC dev. Điện thoại phải chạy model on-device hoặc nhận")
    print("kết quả từ server qua WiFi; cộng thêm 60-150 ms cho upload + TTS.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
