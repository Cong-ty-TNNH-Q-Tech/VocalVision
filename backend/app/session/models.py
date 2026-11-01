"""Cấu hình và trạng thái của một phiên bảo vệ (một thiết bị = một phiên).

Không dùng database cho đường sinh cảnh báo: mọi thứ nằm trong RAM để đảm bảo
độ trễ thấp. SQLite chỉ ghi số liệu thống kê phục vụ báo cáo/hỗ trợ lỗi.
"""
from __future__ import annotations

import time
import uuid
from dataclasses import dataclass, field

from ..alerting.engine import AlertEngine
from ..vision.classes import default_enabled_keys
from ..vision.geometry import CameraModel
from ..vision.risk import Tier

COOLDOWN_MS = {Tier.INFO: 8000, Tier.WARNING: 5000, Tier.CRITICAL: 2000}

VERBOSITY_MIN_TIER = {
    "minimal": Tier.CRITICAL,
    "standard": Tier.WARNING,
    "detailed": Tier.INFO,
}


def now_ms() -> int:
    return int(time.monotonic() * 1000)


@dataclass
class GuardSettings:
    language: str = "vi"
    verbosity: str = "standard"
    sensitivity: str = "medium"
    enabled_keys: list[str] = field(default_factory=default_enabled_keys)
    min_interval_ms: int = 1500
    max_alerts_per_frame: int = 2
    announce_disclaimer: bool = True
    camera: CameraModel = field(default_factory=CameraModel)

    def min_tier(self) -> Tier:
        return VERBOSITY_MIN_TIER.get(self.verbosity, Tier.WARNING)

    def merged(self, patch: dict) -> "GuardSettings":
        """Áp dụng một phần cài đặt từ client, giữ nguyên các key không gửi."""
        data = {**self.to_dict(), **{k: v for k, v in patch.items() if v is not None}}
        cam = data.pop("camera", {}) or {}
        clean = {k: v for k, v in data.items() if k in GuardSettings.__dataclass_fields__}
        s = GuardSettings(**clean)
        s.camera = CameraModel(**{k: v for k, v in cam.items()
                                  if k in CameraModel.__dataclass_fields__})
        return s

    def to_dict(self) -> dict:
        return {
            "language": self.language,
            "verbosity": self.verbosity,
            "sensitivity": self.sensitivity,
            "enabled_keys": list(self.enabled_keys),
            "min_interval_ms": self.min_interval_ms,
            "max_alerts_per_frame": self.max_alerts_per_frame,
            "announce_disclaimer": self.announce_disclaimer,
            "camera": {
                "hfov_deg": self.camera.hfov_deg,
                "pitch_deg": self.camera.pitch_deg,
                "height_m": self.camera.height_m,
                "f_px": self.camera.f_px,
                "aspect": self.camera.aspect,
            },
        }


@dataclass
class SessionStats:
    frames: int = 0
    alerts: int = 0
    criticals: int = 0
    dropped_frames: int = 0
    started_at: float = field(default_factory=time.time)
    last_alert_at: float = 0.0
    last_heartbeat_at: float = 0.0

    def as_dict(self) -> dict:
        return {
            "frames": self.frames,
            "alerts": self.alerts,
            "criticals": self.criticals,
            "dropped_frames": self.dropped_frames,
            "uptime_s": round(time.time() - self.started_at, 1),
        }


@dataclass
class Session:
    session_id: str
    device_id: str
    settings: GuardSettings
    created_at: float = field(default_factory=time.time)
    last_seen: float = field(default_factory=time.time)
    stats: SessionStats = field(default_factory=SessionStats)
    muted_until_ms: int = 0
    _engine: AlertEngine = field(default=None, repr=False)

    def __post_init__(self) -> None:
        self._engine = AlertEngine(self.settings, cooldown=COOLDOWN_MS, clock=now_ms)

    @property
    def engine(self) -> AlertEngine:
        return self._engine

    def touch(self) -> None:
        self.last_seen = time.time()

    def is_muted(self, t_ms: int | None = None) -> bool:
        return (t_ms if t_ms is not None else now_ms()) < self.muted_until_ms

    def mute(self, duration_ms: int) -> None:
        self.muted_until_ms = now_ms() + max(0, int(duration_ms))

    def apply_patch(self, patch: dict) -> GuardSettings:
        """Cập nhật cài đặt giữa phiên và dựng lại engine (xoá state debounce cũ).

        Giữ nguyên cờ 'chưa đọc lời miễn trừ' để hiệu chuẩn/cài đặt không làm
        mất thông báo an toàn đầu phiên.
        """
        pending = self._engine.disclaimer_pending if self._engine else False
        self.settings = self.settings.merged(patch)
        self._engine = AlertEngine(self.settings, cooldown=COOLDOWN_MS, clock=now_ms)
        self._engine.disclaimer_pending = pending
        return self.settings


def new_session_id() -> str:
    return uuid.uuid4().hex[:16]
