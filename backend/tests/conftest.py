"""Điểm dùng chung cho test.

Toàn bộ test nhanh chạy với **StubDetector** và module thuần, không cần torch.
Test cần YOLO thật được đánh dấu ``@pytest.mark.slow`` (chạy bằng ``-m slow``).
"""
from __future__ import annotations

import os
import sys
import tempfile
from pathlib import Path

BACKEND = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(BACKEND))

# phải set TRƯỚC khi app được import: get_settings() có cache
os.environ["GUARD_DETECTOR"] = "stub"
os.environ["GUARD_DB_PATH"] = str(Path(tempfile.mkdtemp()) / "test.db")
os.environ["GUARD_LOG_LEVEL"] = "WARNING"

import pytest                                    # noqa: E402

from app.alerting.engine import AlertEngine       # noqa: E402
from app.session.models import COOLDOWN_MS, GuardSettings  # noqa: E402
from app.vision.classes import get_spec, get_spec_by_key  # noqa: E402
from app.vision.detector import RawDetection      # noqa: E402
from app.vision.geometry import Box, CameraModel  # noqa: E402


class FakeClock:
    """Đồng hồ tiến theo yêu cầu - quyết định mọi test debounce/cooldown."""

    def __init__(self, t_ms: int = 0):
        self.t = t_ms

    def __call__(self) -> int:
        return self.t

    def advance(self, dt_ms: int) -> int:
        self.t += dt_ms
        return self.t


@pytest.fixture
def clock() -> FakeClock:
    return FakeClock(1000)


def make_settings(**kw) -> GuardSettings:
    cam = kw.pop("camera", None) or CameraModel(hfov_deg=70.0, pitch_deg=15.0, height_m=1.30)
    s = GuardSettings(camera=cam, **kw)
    return s


@pytest.fixture
def settings() -> GuardSettings:
    return make_settings()


@pytest.fixture
def engine(settings, clock) -> AlertEngine:
    e = AlertEngine(settings, cooldown=COOLDOWN_MS, clock=clock)
    e.disclaimer_pending = False          # test nghiệp vụ, không test lời miễn trừ
    return e


IMG_W, IMG_H = 640, 480


def det(coco_id: int, x1: float, y1: float, x2: float, y2: float,
        conf: float = 0.9, track_id: int | None = None) -> RawDetection:
    return RawDetection(track_id=track_id, coco_id=coco_id, conf=conf,
                        box=Box(x1, y1, x2, y2))


def person_box_at(cx: float, bottom: float, height_px: float) -> tuple[float, float, float, float]:
    w = height_px * 0.45
    return (cx - w / 2, bottom - height_px, cx + w / 2, bottom)


def spec_of(key: str):
    s = get_spec_by_key(key)
    assert s is not None, f"lớp {key} không tồn tại"
    return s


@pytest.fixture
def frame_size() -> tuple[int, int]:
    return IMG_W, IMG_H
