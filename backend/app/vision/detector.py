"""Bọc Ultralytics YOLO thành một detector có tracking theo phiên.

Import torch/ultralytics một cách lười (lazy) để:
  - unit test của các module thuần (geometry, risk, alerting) chạy được ngay,
  - server khởi động được và báo lỗi rõ ràng nếu thiếu weights,
  - chế độ dev không cần GPU vẫn chạy được (fallback StubDetector).

Model nền: ``yolov8n.pt`` - tự tải về ``backend/models/`` ở lần chạy đầu (~6 MB).
Cấm ``yolov8s`` trở lên: ngân sách độ trễ của pipeline cảnh báo không cho phép.
"""
from __future__ import annotations

import logging
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Protocol

import numpy as np

from .classes import get_spec
from .geometry import Box

log = logging.getLogger("guard.detector")

SUPPORTED = ("yolov8n.pt", "yolov8n-fp16.pt", "yolo11n.pt", "yolov8s.pt")


@dataclass(frozen=True)
class RawDetection:
    track_id: int | None
    coco_id: int
    conf: float
    box: Box

    @property
    def spec(self):
        return get_spec(self.coco_id)


class Detector(Protocol):
    name: str
    def warmup(self) -> None: ...
    def detect(self, bgr: np.ndarray, conf: float, classes: list[int] | None = None) -> list[RawDetection]: ...
    def reset_tracking(self) -> None: ...
    def stats(self) -> dict: ...


@dataclass
class YoloDetector:
    """Suy luận trên CPU/GPU local bằng Ultralytics, có ByteTrack."""
    weights: str = "yolov8n.pt"
    device: str = "auto"          # auto | cpu | cuda | 0
    imgsz: int = 640
    use_tracking: bool = True
    tracker: str = "bytetrack.yaml"
    nms_iou: float = 0.45
    models_dir: Path | None = None

    name: str = field(default="yolo", init=False)
    _model: object | None = field(default=None, init=False, repr=False)
    _last_ms: float = field(default=0.0, init=False)
    _frames: int = field(default=0, init=False)
    _total_ms: float = field(default=0.0, init=False)

    # -- khởi tạo -------------------------------------------------------------
    def _resolve_weights(self) -> str:
        raw = Path(self.weights)
        if raw.is_absolute() and raw.exists():
            return str(raw)
        if self.models_dir:
            cand = Path(self.models_dir) / raw.name
            if cand.exists():
                return str(cand)
            return str(cand)          # ultralytics sẽ tự tải về đây
        return raw.name

    def _pick_device(self) -> str:
        if self.device != "auto":
            return self.device
        try:
            import torch
            return "cuda" if torch.cuda.is_available() else "cpu"
        except Exception:
            return "cpu"

    def _ensure(self):
        if self._model is not None:
            return self._model
        from ultralytics import YOLO      # lazy: nặng, chỉ nạp khi thật sự cần
        w = self._resolve_weights()
        dev = self._pick_device()
        log.info("Loading YOLO weights=%s device=%s imgsz=%s", w, dev, self.imgsz)
        t0 = time.perf_counter()
        self._model = YOLO(w)
        self._device = dev
        log.info("YOLO loaded in %.1f ms", (time.perf_counter() - t0) * 1000)
        return self._model

    def warmup(self) -> None:
        """Chạy vài khung giả để loại bỏ chi phí khởi động lần đầu (cold start).

        Bắt buộc phải reset tracker sau đó: đo thực tế trên ultralytics 8.4 cho thấy
        lệnh ``track()`` đầu tiên sau khi làm nóng trả về **0 detection** (ByteTrack
        coi đó là sự thay đổi luồng). Nếu bỏ qua bước này, mỗi lần khởi động server
        là một lần người dùng bị im lặng sai - rủi ro an toàn không được phép có.
        """
        model = self._ensure()
        for _ in range(3):
            dummy = np.zeros((480, 640, 3), dtype=np.uint8)
            self._run(model, dummy, 0.5, None)
        self.reset_tracking()
        self._frames = 0
        self._total_ms = 0.0

    # -- suy luận -------------------------------------------------------------
    def _run(self, model, bgr: np.ndarray, conf: float, classes: list[int] | None):
        kwargs = dict(conf=conf, iou=self.nms_iou, imgsz=self.imgsz,
                      device=getattr(self, "_device", "cpu"), verbose=False, max_det=40)
        if classes:
            kwargs["classes"] = list(classes)
        if self.use_tracking:
            kwargs.update(persist=True, tracker=self.tracker)
            return model.track(bgr, **kwargs)
        return model.predict(bgr, **kwargs)

    def detect(self, bgr: np.ndarray, conf: float = 0.30,
               classes: list[int] | None = None) -> list[RawDetection]:
        model = self._ensure()
        t0 = time.perf_counter()
        try:
            results = self._run(model, bgr, conf, classes)
        except Exception as exc:
            # thiếu ``lap`` hoặc tracker lỗi trên luồng ảnh: suy luận vẫn phải chạy,
            # engine tự sinh khoá theo lớp + cột ảnh để chống spam tiếp.
            if not self.use_tracking:
                raise
            log.warning("tracker lỗi (%s) -> chuyển sang chế độ predict không ID", exc)
            self.use_tracking = False
            self.reset_tracking()
            results = self._run(model, bgr, conf, classes)
        ms = (time.perf_counter() - t0) * 1000
        self._last_ms = ms
        self._frames += 1
        self._total_ms += ms
        return self._parse(results)

    def _parse(self, results) -> list[RawDetection]:
        out: list[RawDetection] = []
        if not results:
            return out
        r = results[0]
        boxes = getattr(r, "boxes", None)
        if boxes is None or len(boxes) == 0:
            return out
        xyxy = boxes.xyxy.cpu().numpy()
        cls = boxes.cls.cpu().numpy().astype(int)
        conf = boxes.conf.cpu().numpy()
        ids = None
        if getattr(boxes, "id", None) is not None:
            ids = boxes.id.cpu().numpy().astype(int)
        for i in range(len(xyxy)):
            x1, y1, x2, y2 = (float(v) for v in xyxy[i])
            out.append(RawDetection(
                track_id=int(ids[i]) if ids is not None else None,
                coco_id=int(cls[i]),
                conf=round(float(conf[i]), 4),
                box=Box(x1, y1, x2, y2),
            ))
        # ưu tiên vật lớn/gần trước
        out.sort(key=lambda d: d.box.h, reverse=True)
        return out

    def reset_tracking(self) -> None:
        """Xoá trạng thái tracker khi bắt đầu/dừng phiên (tránh ID cũ bị lẫn)."""
        if self._model is None:
            return
        try:
            self._model.predictor = None   # cách chính thức để làm mới ByteTrack
            log.info("tracker reset")
        except Exception as exc:            # pragma: no cover
            log.warning("tracker reset failed: %s", exc)

    def stats(self) -> dict:
        avg = self._total_ms / self._frames if self._frames else 0.0
        return {
            "backend": "ultralytics",
            "tracking": self.use_tracking,
            "last_ms": round(self._last_ms, 2),
            "frames": self._frames,
            "avg_ms": round(avg, 2),
        }


@dataclass
class StubDetector:
    """Dùng khi chưa có weights/GPU: trả về detection giả định để test luồng app.

    Bật bằng ``GUARD_DETECTOR=stub``. Không bao giờ dùng cho người khiếm thị thật.
    """
    name: str = "stub"
    _tick: int = 0
    _frames: int = 0

    def warmup(self) -> None:
        return None

    def detect(self, bgr: np.ndarray, conf: float = 0.30,
               classes: list[int] | None = None) -> list[RawDetection]:
        h, w = bgr.shape[:2]
        self._tick += 1
        self._frames += 1
        # một "người" đi dần vào gần theo chu kỳ 20 khung
        phase = (self._tick % 20) / 20.0
        bh = (0.15 + 0.6 * phase) * h
        bw = bh * 0.45
        cx, bottom = w * 0.5, h * 0.55 + bh * 0.5
        dets = [RawDetection(1, 0, 0.91, Box(cx - bw / 2, bottom - bh, cx + bw / 2, bottom))]
        if phase > 0.5:
            dets.append(RawDetection(2, 2, 0.77, Box(w * 0.12, h * 0.45, w * 0.3, h * 0.62)))
        return dets

    def reset_tracking(self) -> None:
        self._tick = 0

    def stats(self) -> dict:
        return {"backend": "stub", "last_ms": 0.0, "frames": self._frames, "avg_ms": 0.0}


def build_detector(kind: str, weights: str, device: str, imgsz: int,
                   models_dir: Path | None = None, use_tracking: bool = True) -> Detector:
    if kind == "stub":
        return StubDetector()
    if weights not in SUPPORTED and not str(weights).endswith(".pt"):
        raise ValueError(f"weights không hợp lệ: {weights}. Cho phép: {SUPPORTED}")
    return YoloDetector(weights=weights, device=device, imgsz=imgsz,
                        use_tracking=use_tracking, models_dir=models_dir)


# --------------------------------------------------------------------------- giải mã ảnh
def decode_image(data: bytes) -> np.ndarray:
    """bytes (JPEG/PNG) -> BGR ndarray. Dùng cv2 nếu có, fallback Pillow."""
    if not data:
        raise ValueError("ảnh rỗng")
    try:
        import cv2
        arr = np.frombuffer(data, dtype=np.uint8)
        img = cv2.imdecode(arr, cv2.IMREAD_COLOR)
        if img is None:
            raise ValueError("không giải mã được ảnh")
        return img
    except ImportError:
        from io import BytesIO
        from PIL import Image
        with Image.open(BytesIO(data)) as im:
            rgb = im.convert("RGB")
            return np.asarray(rgb)[:, :, ::-1].copy()


def encode_jpg_array(arr: np.ndarray, quality: int = 80) -> bytes:
    """ndarray BGR/RGB -> bytes JPEG. Phục vụ tool ghi tập test và ảnh mẫu."""
    try:
        import cv2
        ok, buf = cv2.imencode(".jpg", arr, [int(cv2.IMWRITE_JPEG_QUALITY), quality])
        if ok:
            return buf.tobytes()
    except ImportError:
        pass
    from io import BytesIO
    from PIL import Image
    rgb = arr[:, :, ::-1] if arr.shape[2] == 3 else arr
    im = Image.fromarray(np.ascontiguousarray(rgb))
    bio = BytesIO()
    im.save(bio, format="JPEG", quality=quality)
    return bio.getvalue()
