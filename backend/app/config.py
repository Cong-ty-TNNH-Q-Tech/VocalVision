"""Cấu hình server, đọc từ biến môi trường ``GUARD_*`` hoặc ``backend/.env``."""
from __future__ import annotations

from functools import lru_cache
from pathlib import Path

from pydantic_settings import BaseSettings, SettingsConfigDict

ROOT = Path(__file__).resolve().parents[1]


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="GUARD_", env_file=str(ROOT / ".env"),
                                      env_file_encoding="utf-8", extra="ignore")

    # -- detector -------------------------------------------------------------
    detector: str = "auto"              # auto | yolo | stub
    weights: str = "yolov8n.pt"
    device: str = "auto"                # auto | cpu | cuda | 0
    imgsz: int = 640
    conf: float = 0.30
    use_tracking: bool = True
    nms_iou: float = 0.45

    # -- nghiệp vụ -------------------------------------------------------------
    default_language: str = "vi"
    default_verbosity: str = "standard"
    default_sensitivity: str = "medium"
    min_interval_ms: int = 1500
    max_sessions: int = 8
    session_ttl_s: int = 900
    max_image_kb: int = 400             # chặn ảnh quá lớn để giữ độ trễ

    # -- hạ tầng ---------------------------------------------------------------
    host: str = "0.0.0.0"
    port: int = 8000
    cors_origins: str = "*"
    db_path: str = str(ROOT / "data" / "guard.db")
    models_dir: str = str(ROOT / "models")
    log_level: str = "INFO"

    def cors_list(self) -> list[str]:
        return [o.strip() for o in self.cors_origins.split(",") if o.strip()]

    @property
    def models_path(self) -> Path:
        return Path(self.models_dir)


@lru_cache(maxsize=1)
def get_settings() -> Settings:
    s = Settings()
    Path(s.models_dir).mkdir(parents=True, exist_ok=True)
    Path(s.db_path).parent.mkdir(parents=True, exist_ok=True)
    return s
