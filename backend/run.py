"""Chạy server ObjectGuard.

    python run.py                # 0.0.0.0:8000, in ra IP LAN để điền vào app Expo
    python run.py --reload       # chỉ dùng khi sửa code (nhanh nhưng nạp lại model)
    python run.py --stub         # chạy không cần YOLO (detection giả lập, test luồng app)
"""
from __future__ import annotations

import argparse
import os
import socket


def lan_ips() -> list[str]:
    ips: list[str] = []
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ips.append(s.getsockname()[0])
        s.close()
    except OSError:
        pass
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ip = info[4][0]
            if ip not in ips and not ip.startswith("127."):
                ips.append(ip)
    except OSError:
        pass
    return ips or ["127.0.0.1"]


def main() -> None:
    ap = argparse.ArgumentParser(description="ObjectGuard FastAPI server")
    ap.add_argument("--host", default=os.getenv("GUARD_HOST", "0.0.0.0"))
    ap.add_argument("--port", type=int, default=int(os.getenv("GUARD_PORT", "8000")))
    ap.add_argument("--reload", action="store_true", help="tự nạp lại khi sửa code")
    ap.add_argument("--stub", action="store_true", help="không cần YOLO, dùng detector giả lập")
    ap.add_argument("--device", default=os.getenv("GUARD_DEVICE", "auto"),
                    help="auto | cpu | cuda | 0")
    ap.add_argument("--imgsz", type=int, default=int(os.getenv("GUARD_IMGSZ", "640")))
    args = ap.parse_args()

    if args.stub:
        os.environ["GUARD_DETECTOR"] = "stub"
    os.environ["GUARD_DEVICE"] = args.device
    os.environ["GUARD_IMGSZ"] = str(args.imgsz)

    ips = lan_ips()
    print("=" * 68)
    print(" ObjectGuard API")
    print(f"  Docs   : http://127.0.0.1:{args.port}/docs")
    print(f"  Health : http://127.0.0.1:{args.port}/health")
    print("  Điền vào app (Cài đặt -> Máy chủ), điện thoại phải cùng WiFi:")
    for ip in ips:
        print(f"    http://{ip}:{args.port}")
    print("  Lưu ý: Expo Go trên Android KHÔNG gọi được localhost của PC.")
    print("=" * 68)

    import uvicorn
    uvicorn.run("app.main:app", host=args.host, port=args.port,
                reload=args.reload, log_level="info", access_log=True,
                workers=1, backlog=64)


if __name__ == "__main__":
    main()
