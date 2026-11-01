"""Khởi tạo FastAPI app: CORS, log, warm-up model, vòng đời phiên."""
from __future__ import annotations

import logging
import time
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse

from .api.v1 import router as v1_router
from .config import get_settings
from .state import bootstrap


def _setup_logging(level: str) -> None:
    logging.basicConfig(
        level=getattr(logging, level.upper(), logging.INFO),
        format="%(asctime)s %(levelname)-7s %(name)-14s %(message)s",
        datefmt="%H:%M:%S",
    )
    logging.getLogger("ultralytics").setLevel(logging.WARNING)
    # đường /analyze chạy 2-5 lần/giây, log truy cập của nó làm nhiễu console
    access = logging.getLogger("uvicorn.access")
    access.addFilter(_AccessLogFilter())


class _AccessLogFilter(logging.Filter):
    """Bỏ log ồn ào của uvicorn cho đường analyze (nó chạy 2-5 lần/giây)."""

    def filter(self, record: logging.LogRecord) -> bool:
        msg = record.getMessage()
        return "/analyze" not in msg


@asynccontextmanager
async def lifespan(fastapi: FastAPI):
    cfg = get_settings()
    _setup_logging(cfg.log_level)
    log = logging.getLogger("guard")
    t0 = time.perf_counter()
    state = bootstrap(cfg)
    fastapi.state.guard = state
    log.info("bootstrap detector=%s device=%s trong %.0f ms",
             state.vision.detector.name, getattr(state.vision.detector, "_device", "-"),
             (time.perf_counter() - t0) * 1000)
    try:
        state.vision.warmup()
        state.ready = True
        log.info("warm-up xong, avg=%.1f ms/ khung - server đã sẵn sàng", state.vision.avg_ms)
    except Exception as exc:      # weights thiếu / torch lỗi
        log.exception("warm-up thất bại: %s - server vẫn chạy, /health sẽ báo ready=false", exc)
    try:
        yield
    finally:
        state.store.sweep()
        state.db.close()
        log.info("đã đóng server, tổng phiên đang mở=%d", state.store.count())


def create_app() -> FastAPI:
    cfg = get_settings()
    fastapi = FastAPI(
        title="ObjectGuard API",
        version="0.1.0",
        description="Backend YOLO + logic cảnh báo cho ứng dụng hỗ trợ người khiếm thị.",
        lifespan=lifespan,
    )
    fastapi.add_middleware(
        CORSMiddleware,
        allow_origins=cfg.cors_list(),
        allow_credentials=False,
        allow_methods=["*"],
        allow_headers=["*"],
    )
    fastapi.include_router(v1_router)

    @fastapi.exception_handler(Exception)
    async def unhandled(request: Request, exc: Exception):   # pragma: no cover
        logging.getLogger("guard").exception("lỗi chưa xử lý: %s", exc)
        return JSONResponse(status_code=500,
                            content={"error": "internal", "detail": str(exc),
                                     "hint": "xem log server"})

    @fastapi.get("/", tags=["ops"])
    def root() -> dict:
        return {"name": "ObjectGuard API", "docs": "/docs", "health": "/health",
                "analyze": "POST /v1/sessions/{session_id}/analyze"}

    return fastapi


app = create_app()
