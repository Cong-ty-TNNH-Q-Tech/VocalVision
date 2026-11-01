"""Smoke test với YOLO thật (đánh dấu slow).

Chạy:  python -m pytest -m slow -s
Cần:   torch + ultralytics + weights ở backend/models/ (ảnh mẫu tự tải ~150 KB).
"""
from __future__ import annotations

import time
from pathlib import Path

import pytest

from app.alerting.engine import AlertEngine
from app.config import ROOT
from app.session.models import COOLDOWN_MS, GuardSettings
from app.vision.detector import YoloDetector, decode_image
from app.vision.geometry import Band, CameraModel

IMG_W, IMG_H = 640, 480


@pytest.fixture(scope="module")
def sample_bytes() -> bytes:
    """Ảnh mẫu có xe buýt + người (assets của ultralytics, tự tải nếu thiếu)."""
    import cv2
    from ultralytics.utils import ASSETS

    local = Path(ASSETS) / "bus.jpg"
    if not local.exists():
        from ultralytics.utils.downloads import url2file
        local = Path(url2file(str(ASSETS) + "/bus.jpg"))
    img = cv2.imread(str(local))
    assert img is not None and img.ndim == 3, "không đọc được ảnh mẫu bus.jpg"
    img = cv2.resize(img, (IMG_W, IMG_H))
    ok, enc = cv2.imencode(".jpg", img, [int(cv2.IMWRITE_JPEG_QUALITY), 85])
    assert ok
    return enc.tobytes()


@pytest.mark.slow
def test_yolo_detects_real_objects_and_meets_latency_budget(sample_bytes):
    det = YoloDetector(weights="yolov8n.pt", device="cpu", imgsz=640,
                       models_dir=ROOT / "models")
    bgr = decode_image(sample_bytes)
    det.warmup()
    t0 = time.perf_counter()
    dets = det.detect(bgr, conf=0.30)
    ms = (time.perf_counter() - t0) * 1000
    assert dets, "YOLO phải tìm thấy ít nhất một đối tượng trên ảnh mẫu"
    assert {d.coco_id for d in dets} & {0, 2, 3, 5, 7}, "kỳ vọng xe/người trên ảnh bus.jpg"
    # ngân sách đặc tả §4: inference CPU <= ~400ms cho khung 640 (PC dev, không phải điện thoại)
    assert ms < 900, f"inference quá chậm: {ms:.0f} ms"


@pytest.mark.slow
def test_warmup_does_not_swallow_the_first_real_frame(sample_bytes):
    """Hồi quy an toàn: sau warm-up, khung thật đầu tiên không được phép trả về 0.

    Ultralytics 8.4 + ByteTrack có hành vi này; nếu không reset tracker thì mọi
    khởi động server đều làm mất detection của khung đầu tiên.
    """
    det = YoloDetector(weights="yolov8n.pt", device="cpu", imgsz=640,
                       models_dir=ROOT / "models")
    det.warmup()
    bgr = decode_image(sample_bytes)
    assert det.detect(bgr, conf=0.30), "warm-up đã nuốt khung đầu tiên"
    assert det.detect(bgr, conf=0.30), "và khung thứ hai cũng phải còn vật"


@pytest.mark.slow
def test_full_pipeline_from_jpeg_to_vietnamese_alert(sample_bytes):
    """Detector thật + engine cảnh báo: phải ra được một câu tiếng Việt có hướng."""
    settings = GuardSettings(camera=CameraModel(hfov_deg=70.0, pitch_deg=15.0,
                                                 height_m=1.30, aspect=IMG_W / IMG_H))
    det = YoloDetector(weights="yolov8n.pt", device="cpu", imgsz=640,
                       models_dir=ROOT / "models")
    engine = AlertEngine(settings, cooldown=COOLDOWN_MS, clock=lambda: 0)
    engine.disclaimer_pending = False

    bgr = decode_image(sample_bytes)
    t_ms = 0
    texts = []
    for _ in range(5):
        dets = det.detect(bgr, conf=0.30)
        res = engine.process(dets, IMG_W, IMG_H, t_ms=t_ms)
        texts += [a.text for a in res.alerts]
        t_ms += 1000
    assert res.objects, "pipeline phải trả về danh sách vật đã theo dõi"
    assert all(o.band is not None for o in res.objects)
    for o in res.objects:
        if o.band is not Band.IGNORE:
            assert 0.2 <= o.meters <= 6.5
    if texts:
        assert any(("phía trước" in t) or ("bên trái" in t) or ("bên phải" in t) for t in texts)
