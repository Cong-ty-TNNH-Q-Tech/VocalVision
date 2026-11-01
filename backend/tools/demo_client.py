"""Client mô phỏng điện thoại: chạy pipeline end-to-end mà không cần Expo.

    python tools/demo_client.py --base http://127.0.0.1:8000 --frames 12 --delay 0.3

In ra đúng thứ app sẽ nhận được: danh sách vật, dải khoảng cách, câu cảnh báo
tiếng Việt, mức rủi ro. Dùng để demo và để kiểm tra server sau khi sửa code.
"""
from __future__ import annotations

import argparse
import base64
import json
import sys
import time
from pathlib import Path

import urllib.error
import urllib.request


def http(method: str, url: str, body: dict | None = None, timeout: float = 20.0):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method,
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read().decode())


def load_frame(path: str | None, width: int, height: int) -> bytes:
    import cv2
    img = None
    if path:
        img = cv2.imread(path)
    if img is None:
        from ultralytics.utils import ASSETS
        img = cv2.imread(str(Path(ASSETS) / "bus.jpg"))
    if img is None:
        raise SystemExit("không tìm được ảnh mẫu; truyền --image /duong/dan/anh.jpg")
    img = cv2.resize(img, (width, height))
    ok, enc = cv2.imencode(".jpg", img, [int(cv2.IMWRITE_JPEG_QUALITY), 70])
    return enc.tobytes()


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", default="http://127.0.0.1:8000")
    ap.add_argument("--image", default=None, help="ảnh tuỳ chọn, mặc định dùng bus.jpg")
    ap.add_argument("--frames", type=int, default=10)
    ap.add_argument("--delay", type=float, default=0.35, help="giãn cách giữa 2 lần gửi (giây)")
    ap.add_argument("--language", default="vi")
    ap.add_argument("--verbosity", default="detailed")
    ap.add_argument("--pitch", type=float, default=15.0)
    ap.add_argument("--height", type=float, default=1.30, help="độ cao camera so với đất (m)")
    ap.add_argument("--width", type=int, default=640)
    ap.add_argument("--in-height", type=int, default=480)
    args = ap.parse_args()

    base = args.base.rstrip("/")
    h = health(base)
    print(f"[server] detector={h['detector']} ready={h['ready']} "
          f"avg_infer={h['avg_infer_ms']}ms device={h['device']}")
    if not h["ready"]:
        print("  server chưa ready (warm-up lỗi?) - xem log backend/server.log")

    sess = http("POST", base + "/v1/sessions", {
        "device_id": "demo-cli", "language": args.language, "verbosity": args.verbosity,
        "camera": {"pitch_deg": args.pitch, "height_m": args.height, "hfov_deg": 70.0},
        "frame_size": [args.width, args.in_height]})
    sid = sess["session_id"]
    print(f"[session] {sid}")

    blob = load_frame(args.image, args.width, args.in_height)
    b64 = base64.b64encode(blob).decode()
    print(f"[frame] {len(blob) // 1024} KB JPEG base64 -> {len(b64) // 1024} KB payload")

    heard: list[str] = []
    for i in range(args.frames):
        t0 = time.perf_counter()
        res = http("POST", f"{base}/v1/sessions/{sid}/analyze",
                   {"image_b64": b64, "debug": True})
        rtt = (time.perf_counter() - t0) * 1000
        objs = ", ".join(f"{o['name']}[{o['zone']}/{o['band']}/{o['meters']}m/{o['tier']}]"
                         for o in res["objects"][:4]) or "(trống)"
        print(f"  #{i:02d} rtt={rtt:6.1f}ms infer={res['debug']['detect_ms']:6.1f}ms "
              f"items={len(res['objects'])}  {objs}")
        for a in res["alerts"]:
            heard.append(a["text"])
            tag = {"critical": "!!!", "warning": " !!", "info": "  .", "none": "   "}[a["tier"]]
            print(f"       {tag} [{a['kind']:9s}] {a['text']}")
        time.sleep(args.delay)

    print("\n[chuỗi cảnh báo app sẽ đọc]")
    for line in dict.fromkeys(heard):
        print("   \u25b6", line)
    print(f"\n[stats] {json.dumps(res['stats'], ensure_ascii=False)}")
    http("DELETE", f"{base}/v1/sessions/{sid}")
    print("[done] đã đóng phiên")
    return 0


def health(base: str) -> dict:
    try:
        return http("GET", base + "/health")
    except urllib.error.URLError as exc:
        raise SystemExit(f"không gọi được server ở {base}: {exc}")


if __name__ == "__main__":
    raise SystemExit(main())
