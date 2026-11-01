"""Sơ khai Pydantic cho API v1 - định nghĩa hợp đồng với app Expo."""
from __future__ import annotations

from typing import Literal, Optional

from pydantic import BaseModel, Field

Language = Literal["vi", "en"]
Verbosity = Literal["minimal", "standard", "detailed"]
Sensitivity = Literal["low", "medium", "high"]


class CameraCalibration(BaseModel):
    hfov_deg: Optional[float] = Field(None, ge=30.0, le=130.0)
    pitch_deg: Optional[float] = Field(None, ge=-10.0, le=70.0)
    height_m: Optional[float] = Field(None, ge=0.3, le=2.5)
    f_px: Optional[float] = Field(None, ge=50.0, le=20000.0)
    aspect: Optional[float] = Field(None, ge=0.5, le=3.0)


class SessionCreateRequest(BaseModel):
    device_id: str = Field(..., min_length=1, max_length=64)
    language: Language = "vi"
    verbosity: Verbosity = "standard"
    sensitivity: Sensitivity = "medium"
    camera: Optional[CameraCalibration] = None
    #: client tự khai độ phân giải khung ảnh để server tính đúng tiêu cự
    frame_size: Optional[list[int]] = Field(None, min_length=2, max_length=2)


class SettingsPatch(BaseModel):
    language: Optional[Language] = None
    verbosity: Optional[Verbosity] = None
    sensitivity: Optional[Sensitivity] = None
    enabled_keys: Optional[list[str]] = None
    min_interval_ms: Optional[int] = Field(None, ge=600, le=6000)
    announce_disclaimer: Optional[bool] = None
    camera: Optional[CameraCalibration] = None


class AlertOut(BaseModel):
    key: str
    kind: Literal["alert", "clear", "summary", "disclaimer"]
    text: str
    tier: Literal["none", "info", "warning", "critical"]
    zone: Literal["left", "center", "right"]
    band: Literal["near", "mid", "far", "ignore"]
    meters: float
    risk: float
    preempt: bool
    t_ms: int


class ObjectOut(BaseModel):
    key: str
    coco_id: int
    class_key: str
    name: str
    zone: str
    band: str
    tier: str
    meters: float
    risk: float
    conf: float
    closing: Optional[float] = None
    overhead: bool = False
    age_s: float
    box: list[float]


class DebugInfo(BaseModel):
    detect_ms: float
    engine_ms: float
    total_ms: float
    frames: int
    dropped: int
    img_size: list[int]


class AnalyzeResponse(BaseModel):
    session_id: str
    t_ms: int
    alerts: list[AlertOut]
    objects: list[ObjectOut]
    heartbeat: bool = False
    muted: bool = False
    stats: dict
    debug: Optional[DebugInfo] = None


class AnalyzeB64Request(BaseModel):
    """Đường đi của app Expo: gửi JPEG mã hoá base64 (đỡ multipart cồng kềnh)."""
    image_b64: str = Field(..., min_length=32)
    t_client_ms: Optional[int] = None
    describe: bool = False
    width: Optional[int] = None
    height: Optional[int] = None


class MuteRequest(BaseModel):
    duration_ms: int = Field(..., ge=0, le=10 * 60 * 1000)


class CalibrateRequest(BaseModel):
    distance_m: float = Field(..., ge=0.5, le=6.0)
    image_b64: str = Field(..., min_length=32)
    class_key: str = "person"


class CalibrateResponse(BaseModel):
    ok: bool
    f_px: Optional[float] = None
    found_tracks: int = 0
    message: str = ""


class HealthResponse(BaseModel):
    ok: bool
    detector: str
    weights: str
    device: str
    ready: bool
    avg_infer_ms: float
    sessions: int
    version: str


class SessionStateResponse(BaseModel):
    session_id: str
    settings: dict
    stats: dict
    muted: bool
    tracked: int


class ErrorResponse(BaseModel):
    error: str
    detail: str = ""
