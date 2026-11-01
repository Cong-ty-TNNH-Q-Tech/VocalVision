"""Tiện ích dùng chung cho các route: đọc ảnh từ request, phân giải phiên."""
from __future__ import annotations

import base64
import binascii

from fastapi import HTTPException, Request

from ..config import Settings
from ..session.models import Session
from ..state import AppState


def get_state(request: Request) -> AppState:
    state = getattr(request.app.state, "guard", None)
    if state is None:
        raise HTTPException(503, "server chưa khởi tạo xong")
    return state


def resolve_session(request: Request, session_id: str) -> tuple[AppState, Session]:
    st = get_state(request)
    sess = st.store.get(session_id)
    if sess is None:
        raise HTTPException(404, "phiên không tồn tại hoặc đã hết hạn - hãy gọi POST /v1/sessions")
    return st, sess


async def read_frame(request: Request, cfg: Settings) -> tuple[bytes, dict]:
    """Trích (ảnh_bytes, body_json) từ request.

    Chấp nhận hai cách gửi: JSON ``{image_b64, describe}`` (app Expo) và
    multipart với field ``image`` (script kiểm thử, công cụ).
    """
    ctype = (request.headers.get("content-type") or "").lower()
    body: dict = {}
    if "multipart/form-data" in ctype or "application/x-www-form-urlencoded" in ctype:
        form = await request.form()
        upload = form.get("image") or form.get("file")
        if upload is None:
            raise HTTPException(400, "thiếu trường 'image' trong multipart")
        data = await upload.read()
        body = {k: v for k, v in form.items() if k != "image" and not hasattr(v, "read")}
    else:
        try:
            body = await request.json()
        except Exception as exc:
            raise HTTPException(400, f"body không phải JSON hợp lệ: {exc}")
        b64 = (body.get("image_b64") or "").strip()
        if not b64:
            raise HTTPException(400, "thiếu image_b64")
        # chấp nhận data URL: "data:image/jpeg;base64,...."
        if b64.lower().startswith("data:") and "," in b64[:80]:
            b64 = b64.split(",", 1)[1]
        try:
            data = base64.b64decode(b64, validate=False)
        except (binascii.Error, ValueError) as exc:
            raise HTTPException(400, f"image_b64 không giải mã được: {exc}")
    limit = cfg.max_image_kb * 1024
    if len(data) > limit:
        raise HTTPException(413, f"ảnh quá {cfg.max_image_kb} KB - giảm width/quality khi chụp")
    if len(data) < 512:
        raise HTTPException(400, "ảnh quá nhỏ, có lẽ capture thất bại")
    return data, body


def truthy(value) -> bool:
    if isinstance(value, bool):
        return value
    return str(value).lower() in ("1", "true", "yes", "on")
