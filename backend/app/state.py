"""Trạng thái toàn cục của server: detector dùng chung, khoá suy luận, đăng ký phiên.

Ultralytics YOLO object không an toàn khi gọi song song từ nhiều thread, nên mọi
lần suy luận được nối tiếp bằng một ``threading.Lock``. Các route dùng ``def``
(không phải ``async def``) nên FastAPI đẩy chúng xuống threadpool - lock này đảm
bảo khung hình mới nhất luôn được xử lý trước một khung đang chờ.
"""
from __future__ import annotations

import logging
import threading
import time
from collections import deque
from dataclasses import dataclass, field

from .config import Settings, get_settings
from .db import Database
from .session.models import GuardSettings, Session, new_session_id
from .vision.detector import Detector, build_detector, decode_image
from .vision.geometry import CameraModel

log = logging.getLogger("guard.state")


class TooManySessions(RuntimeError):
    pass


class SessionStore:
    def __init__(self, max_sessions: int, ttl_s: int, db: Database):
        self.max_sessions = max_sessions
        self.ttl_s = ttl_s
        self.db = db
        self._lock = threading.RLock()
        self._by_id: dict[str, Session] = {}
        self._by_device: dict[str, str] = {}

    def create(self, device_id: str, guard: GuardSettings, reuse: bool = True) -> Session:
        with self._lock:
            if reuse and device_id in self._by_device:
                sid = self._by_device[device_id]
                s = self._by_id.get(sid)
                if s is not None:
                    s.apply_patch(guard.to_dict())
                    s.touch()
                    log.info("reusing session %s for device %s", sid, device_id)
                    return s
            self.sweep()
            if len(self._by_id) >= self.max_sessions:
                raise TooManySessions(f"server đã đầy {self.max_sessions} phiên")
            sid = new_session_id()
            sess = Session(session_id=sid, device_id=device_id, settings=guard)
            self._by_id[sid] = sess
            self._by_device[device_id] = sid
            sess.engine.disclaimer_pending = guard.announce_disclaimer
            self.db.open_session(sid, device_id, guard)
            log.info("new session %s device=%s", sid, device_id)
            return sess

    def get(self, sid: str) -> Session | None:
        with self._lock:
            s = self._by_id.get(sid)
            if s:
                s.touch()
            return s

    def drop(self, sid: str) -> Session | None:
        with self._lock:
            s = self._by_id.pop(sid, None)
            if s:
                self._by_device.pop(s.device_id, None)
                self.db.close_session(sid, s.stats.as_dict())
                s.engine.reset()
            return s

    def sweep(self) -> int:
        """Dọn phiên bỏ rơi (app đóng đột ngột, mất mạng)."""
        with self._lock:
            now = time.time()
            dead = [sid for sid, s in self._by_id.items() if now - s.last_seen > self.ttl_s]
            for sid in dead:
                self.drop(sid)
            return len(dead)

    def count(self) -> int:
        with self._lock:
            return len(self._by_id)

    def snapshot(self) -> list[dict]:
        with self._lock:
            return [{"session_id": s.session_id, "device_id": s.device_id,
                     "tracked": len(s.engine.tracks), **s.stats.as_dict()}
                    for s in self._by_id.values()]


@dataclass
class VisionService:
    """Bọc detector: khoá nối tiếp, EMA độ trễ, tuỳ chọn debug."""
    detector: Detector
    conf: float = 0.30
    _lock: threading.Lock = field(default_factory=threading.Lock, repr=False)
    _lat: deque = field(default_factory=lambda: deque(maxlen=50), repr=False)

    def warmup(self) -> None:
        self.detector.warmup()

    def detect_bytes(self, data: bytes) -> tuple[list, int, int, float]:
        t0 = time.perf_counter()
        bgr = decode_image(data)
        h, w = bgr.shape[:2]
        with self._lock:
            dets = self.detector.detect(bgr, self.conf)
        ms = (time.perf_counter() - t0) * 1000
        self._lat.append(ms)
        return dets, w, h, ms

    @property
    def avg_ms(self) -> float:
        return round(sum(self._lat) / len(self._lat), 2) if self._lat else 0.0

    def stats(self) -> dict:
        st = self.detector.stats()
        st["avg_ms_window"] = self.avg_ms
        return st


@dataclass
class AppState:
    cfg: Settings
    db: Database
    vision: VisionService
    store: SessionStore
    ready: bool = False
    started_at: float = field(default_factory=time.time)
    version: str = "0.1.0"


def make_guard_settings(cfg: Settings, camera: CameraModel | None = None,
                        language: str | None = None, verbosity: str | None = None,
                        sensitivity: str | None = None, min_interval_ms: int | None = None) -> GuardSettings:
    return GuardSettings(
        language=language or cfg.default_language,
        verbosity=verbosity or cfg.default_verbosity,
        sensitivity=sensitivity or cfg.default_sensitivity,
        min_interval_ms=min_interval_ms or cfg.min_interval_ms,
        camera=camera or CameraModel(),
    )


def bootstrap(cfg: Settings | None = None) -> AppState:
    cfg = cfg or get_settings()
    kind = cfg.detector
    if kind == "auto":
        try:
            import torch  # noqa: F401
            kind = "yolo"
        except Exception:
            log.warning("torch/ultralytics chưa sẵn sàng -> chạy StubDetector")
            kind = "stub"
    detector = build_detector(kind, cfg.weights, cfg.device, cfg.imgsz,
                              models_dir=cfg.models_path, use_tracking=cfg.use_tracking)
    vision = VisionService(detector=detector, conf=cfg.conf)
    db = Database(cfg.db_path)
    store = SessionStore(cfg.max_sessions, cfg.session_ttl_s, db)
    return AppState(cfg=cfg, db=db, vision=vision, store=store)
