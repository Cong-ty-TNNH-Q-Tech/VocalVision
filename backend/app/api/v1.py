"""API v1 - hợp đồng giữa app Expo và server cảnh báo."""
from __future__ import annotations

import base64
import logging
import time

from fastapi import APIRouter, HTTPException, Request

from ..alerting.engine import KIND_ALERT
from ..schemas import (AlertOut, AnalyzeResponse, CalibrateRequest, CalibrateResponse,
                       DebugInfo, HealthResponse, MuteRequest, ObjectOut,
                       SessionCreateRequest, SessionStateResponse, SettingsPatch)
from ..state import TooManySessions, make_guard_settings
from ..vision.classes import all_specs, default_enabled_keys, get_spec_by_key
from ..vision.geometry import CameraModel
from .deps import get_state, read_frame, resolve_session, truthy

log = logging.getLogger("guard.api")

router = APIRouter()


def _objects_out(objects) -> list[ObjectOut]:
    return [ObjectOut(**o.as_dict()) for o in objects]


# --------------------------------------------------------------------------- health
@router.get("/health", response_model=HealthResponse, tags=["ops"])
def health(request: Request) -> HealthResponse:
    st = get_state(request)
    d = st.vision.detector
    device = getattr(d, "_device", "cpu")
    return HealthResponse(ok=True, detector=d.name, weights=getattr(d, "weights", "n/a"),
                          device=device, ready=st.ready,
                          avg_infer_ms=st.vision.avg_ms, sessions=st.store.count(),
                          version=st.version)


# --------------------------------------------------------------------------- catalog
@router.get("/v1/catalog", tags=["client"])
def catalog() -> dict:
    """Danh mục lớp để app dựng màn hình bật/tắt, kèm trọng số nguy hiểm."""
    items = [{"key": s.key, "name": s.vi, "name_en": s.en, "danger": s.danger,
              "group": s.group.value, "low": s.low_obstacle, "overhead": s.overhead,
              "default_on": s.enabled and s.group.value != "ignore"}
             for s in sorted(all_specs(), key=lambda x: (-x.danger, x.key))
             if s.group.value != "ignore" or s.enabled]
    return {"classes": items, "default_enabled": default_enabled_keys(),
            "bands": {"near": "<1.5", "mid": "1.5-3.0", "far": "3.0-6.0"}}


# --------------------------------------------------------------------------- session
@router.post("/v1/sessions", tags=["client"])
def create_session(request: Request, payload: SessionCreateRequest) -> dict:
    st = get_state(request)
    cam = CameraModel()
    if payload.camera:
        c = payload.camera
        cam = CameraModel(hfov_deg=c.hfov_deg or cam.hfov_deg, pitch_deg=c.pitch_deg or cam.pitch_deg,
                          height_m=c.height_m or cam.height_m, f_px=c.f_px, aspect=c.aspect or cam.aspect)
    if payload.frame_size and len(payload.frame_size) == 2:
        w, h = payload.frame_size
        if w and h:
            cam.aspect = max(0.5, min(3.0, w / h))
    guard = make_guard_settings(st.cfg, camera=cam, language=payload.language,
                                verbosity=payload.verbosity, sensitivity=payload.sensitivity)
    try:
        sess = st.store.create(payload.device_id, guard)
    except TooManySessions as exc:
        raise HTTPException(429, str(exc))
    return {"session_id": sess.session_id, "device_id": sess.device_id,
            "settings": sess.settings.to_dict(), "server_time": time.time(),
            "detector": st.vision.detector.name, "min_interval_ms": sess.settings.min_interval_ms}


@router.get("/v1/sessions/{sid}", response_model=SessionStateResponse, tags=["client"])
def get_session_state(request: Request, sid: str) -> SessionStateResponse:
    st, sess = resolve_session(request, sid)
    return SessionStateResponse(session_id=sid, settings=sess.settings.to_dict(),
                                stats=sess.stats.as_dict(), muted=sess.is_muted(),
                                tracked=len(sess.engine.tracks))


@router.patch("/v1/sessions/{sid}/settings", tags=["client"])
def patch_settings(request: Request, sid: str, patch: SettingsPatch) -> dict:
    _st, sess = resolve_session(request, sid)
    data = patch.model_dump(exclude_none=True)
    for bad in [k for k, v in data.items() if k == "enabled_keys" and not v]:
        data.pop(bad)   # danh sách rỗng -> giữ nguyên cấu hình hiện tại
    if "enabled_keys" in data:
        unknown = [k for k in data["enabled_keys"] if get_spec_by_key(k) is None]
        if unknown:
            raise HTTPException(422, f"lớp không tồn tại: {unknown}")
    sess.apply_patch(data)
    return {"session_id": sid, "settings": sess.settings.to_dict()}


@router.post("/v1/sessions/{sid}/mute", tags=["client"])
def mute(request: Request, sid: str, payload: MuteRequest) -> dict:
    _st, sess = resolve_session(request, sid)
    sess.mute(payload.duration_ms)
    return {"session_id": sid, "muted_for_ms": payload.duration_ms}


@router.post("/v1/sessions/{sid}/reset", tags=["client"])
def reset(request: Request, sid: str) -> dict:
    """Xoá state theo dõi + debounce. Client gọi khi người dùng đi sang khu vực mới."""
    _st, sess = resolve_session(request, sid)
    sess.engine.reset()
    sess.engine.disclaimer_pending = False
    return {"session_id": sid, "ok": True}


@router.delete("/v1/sessions/{sid}", tags=["client"])
def delete_session(request: Request, sid: str) -> dict:
    st, sess = resolve_session(request, sid)
    stats = sess.stats.as_dict()
    st.store.drop(sid)
    return {"session_id": sid, "closed": True, "stats": stats}


# --------------------------------------------------------------------------- analyze
@router.post("/v1/sessions/{sid}/analyze", response_model=AnalyzeResponse, tags=["client"])
async def analyze(request: Request, sid: str) -> AnalyzeResponse:
    """Một khung hình đi vào, danh sách cảnh báo đi ra. Endpoint nóng nhất của hệ."""
    st, sess = resolve_session(request, sid)
    data, body = await read_frame(request, st.cfg)
    t0 = time.perf_counter()
    try:
        dets, img_w, img_h, det_ms = st.vision.detect_bytes(data)
    except ValueError as exc:
        raise HTTPException(400, f"ảnh lỗi: {exc}")
    describe = truthy(body.get("describe", False))
    t_engine0 = time.perf_counter()
    result = sess.engine.process(dets, img_w, img_h, describe=describe)
    engine_ms = (time.perf_counter() - t_engine0) * 1000

    muted = sess.is_muted(result.t_ms)
    alerts = [] if muted else result.alerts
    if not muted and alerts:
        sess.stats.alerts += sum(1 for a in alerts if a.kind in ("alert", "summary"))
        sess.stats.criticals += sum(1 for a in alerts if a.tier.value == "critical")
        if any(a.kind == KIND_ALERT for a in alerts):
            sess.stats.last_alert_at = time.time()
        st.db.log_alerts(sid, alerts)
    sess.stats.frames += 1
    sess.stats.dropped_frames += result.dropped

    total_ms = (time.perf_counter() - t0) * 1000
    debug = None
    if truthy(body.get("debug", False)) or st.cfg.log_level == "DEBUG":
        debug = DebugInfo(detect_ms=round(det_ms, 2), engine_ms=round(engine_ms, 2),
                          total_ms=round(total_ms, 2), frames=sess.stats.frames,
                          dropped=result.dropped, img_size=[img_w, img_h])
    log.debug("analyze sid=%s dets=%d alerts=%d det=%.1fms eng=%.1fms tot=%.1fms",
              sid, len(dets), len(alerts), det_ms, engine_ms, total_ms)
    return AnalyzeResponse(
        session_id=sid, t_ms=result.t_ms,
        alerts=[AlertOut(**a.as_dict()) for a in alerts],
        objects=_objects_out(result.objects),
        heartbeat=result.heartbeat and not muted,
        muted=muted, stats=sess.stats.as_dict(), debug=debug)


# --------------------------------------------------------------------------- describe
@router.post("/v1/sessions/{sid}/describe", response_model=AnalyzeResponse, tags=["client"])
async def describe(request: Request, sid: str) -> AnalyzeResponse:
    """Cùng pipeline analyze nhưng luôn trả lời dạng 'quanh tôi có gì'."""
    st, sess = resolve_session(request, sid)
    data, _body = await read_frame(request, st.cfg)
    t0 = time.perf_counter()
    try:
        dets, img_w, img_h, det_ms = st.vision.detect_bytes(data)
    except ValueError as exc:
        raise HTTPException(400, f"ảnh lỗi: {exc}")
    result = sess.engine.process(dets, img_w, img_h, describe=True)
    sess.stats.frames += 1
    sess.stats.alerts += len(result.alerts)
    if result.alerts:
        sess.stats.last_alert_at = time.time()
        st.db.log_alerts(sid, result.alerts)
    total_ms = (time.perf_counter() - t0) * 1000
    return AnalyzeResponse(
        session_id=sid, t_ms=result.t_ms,
        alerts=[AlertOut(**a.as_dict()) for a in result.alerts],
        objects=_objects_out(result.objects),
        heartbeat=False, muted=sess.is_muted(result.t_ms), stats=sess.stats.as_dict(),
        debug=DebugInfo(detect_ms=round(det_ms, 2), engine_ms=0.0, total_ms=round(total_ms, 2),
                        frames=sess.stats.frames, dropped=result.dropped,
                        img_size=[img_w, img_h]))


# --------------------------------------------------------------------------- calibration
@router.post("/v1/calibrate", response_model=CalibrateResponse, tags=["client"])
def calibrate(request: Request, payload: CalibrateRequest, sid: str | None = None) -> CalibrateResponse:
    """Hiệu chuẩn tiêu cự: đứng cách vật một khoảng đã biết, server giải f từ chiều cao bbox.

    f_px = D * h_px / H_vật  ->  toàn bộ ước lượng khoảng cách sau đó đúng theo máy này.
    """
    st = get_state(request)
    try:
        b64 = payload.image_b64.split(",", 1)[-1]
        data = base64.b64decode(b64)
        dets, img_w, img_h, _ = st.vision.detect_bytes(data)
    except Exception as exc:
        return CalibrateResponse(ok=False, message=f"không đọc được ảnh: {exc}")
    spec = get_spec_by_key(payload.class_key)
    if spec is None:
        return CalibrateResponse(ok=False, message=f"lớp '{payload.class_key}' không có trong danh mục")
    cands = [d for d in dets if d.coco_id == spec.coco_id and d.conf >= max(0.4, spec.min_conf)]
    if not cands:
        return CalibrateResponse(ok=False, found_tracks=0,
                                 message="không thấy đối tượng, hãy đứng thẳng người cách đúng khoảng đã định")
    tallest = max(cands, key=lambda d: d.box.h)
    if tallest.box.h < img_h * 0.05:
        return CalibrateResponse(ok=False, found_tracks=len(cands),
                                 message="đối tượng quá nhỏ trong khung, hãy lại gần hơn")
    f_px = round(payload.distance_m * tallest.box.h / spec.height_m, 2)
    sess = st.store.get(sid) if sid else None
    if sess is not None:
        sess.apply_patch({"camera": {**sess.settings.to_dict()["camera"], "f_px": f_px}})
    return CalibrateResponse(ok=True, f_px=f_px, found_tracks=len(cands),
                             message=f"đã hiệu chuẩn f_px={f_px} (d={payload.distance_m} m, "
                                     f"h={tallest.box.h:.0f}px, H={spec.height_m} m)")


# --------------------------------------------------------------------------- ops
@router.get("/v1/sessions", tags=["ops"])
def list_sessions(request: Request) -> dict:
    st = get_state(request)
    return {"sessions": st.store.snapshot(), "detector": st.vision.stats()}


@router.get("/v1/sessions/{sid}/events", tags=["ops"])
def session_events(request: Request, sid: str, limit: int = 50) -> dict:
    st, _sess = resolve_session(request, sid)
    return {"session_id": sid, "events": st.db.recent_events(sid, min(max(1, limit), 500))}
