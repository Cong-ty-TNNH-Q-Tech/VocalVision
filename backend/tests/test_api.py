"""Test HTTP qua FastAPI TestClient, chạy với StubDetector (không cần torch)."""
from __future__ import annotations

import base64

import numpy as np
import pytest
from fastapi.testclient import TestClient

from app.main import create_app
from app.vision.detector import encode_jpg_array


def jpeg(width: int = 640, height: int = 480, seed: int = 0) -> bytes:
    """Ảnh 4:3 ngang mô phỏng khung capture từ camera sau điện thoại."""
    rng = np.random.default_rng(seed)
    arr = rng.integers(0, 255, size=(height, width, 3), dtype=np.uint8)
    return encode_jpg_array(arr, quality=70)


def b64(data: bytes) -> str:
    return base64.b64encode(data).decode()


@pytest.fixture
def client():
    app = create_app()
    with TestClient(app) as c:            # context manager -> chạy lifespan (warm-up)
        yield c


@pytest.fixture
def sid(client) -> str:
    r = client.post("/v1/sessions", json={"device_id": "test-phone", "language": "vi"})
    assert r.status_code == 200, r.text
    return r.json()["session_id"]


# ------------------------------------------------------------------ ops
def test_health_reports_ready(client):
    r = client.get("/health")
    assert r.status_code == 200
    body = r.json()
    assert body["ok"] is True and body["ready"] is True
    assert body["detector"] == "stub"


def test_root_lists_entrypoints(client):
    assert client.get("/").json()["docs"] == "/docs"


def test_catalog_exposes_classes_for_settings(client):
    body = client.get("/v1/catalog").json()
    keys = {c["key"] for c in body["classes"]}
    assert {"person", "car", "motorcycle", "chair"} <= keys
    assert all(0.0 <= c["danger"] <= 1.0 for c in body["classes"])
    assert "person" in body["default_enabled"]


# ------------------------------------------------------------------ session
def test_session_echoes_settings_and_calibration(client):
    r = client.post("/v1/sessions", json={
        "device_id": "pixel-6", "language": "en", "verbosity": "minimal",
        "camera": {"pitch_deg": 22.0, "height_m": 1.45, "hfov_deg": 66.0},
        "frame_size": [640, 480]})
    assert r.status_code == 200
    s = r.json()["settings"]
    assert s["language"] == "en" and s["verbosity"] == "minimal"
    assert s["camera"]["pitch_deg"] == 22.0
    assert abs(s["camera"]["aspect"] - 640 / 480) < 1e-6


def test_same_device_reuses_session(client):
    a = client.post("/v1/sessions", json={"device_id": "same"}).json()["session_id"]
    b = client.post("/v1/sessions", json={"device_id": "same"}).json()["session_id"]
    assert a == b, " reconnect không được tạo phiên mới, tránh mất state debounce"


def test_unknown_session_is_404(client):
    r = client.post("/v1/sessions/nope/analyze", json={"image_b64": b64(jpeg())})
    assert r.status_code == 404
    assert "POST /v1/sessions" in r.json()["detail"]


def test_patch_settings_and_reject_unknown_class(client, sid):
    r = client.patch(f"/v1/sessions/{sid}/settings", json={"verbosity": "detailed",
                                                           "sensitivity": "high"})
    assert r.status_code == 200
    assert r.json()["settings"]["verbosity"] == "detailed"
    bad = client.patch(f"/v1/sessions/{sid}/settings", json={"enabled_keys": ["unicorn"]})
    assert bad.status_code == 422


# ------------------------------------------------------------------ analyze
def test_analyze_returns_objects_and_eventually_alerts(client, sid):
    got_alert = False
    payloads = []
    for i in range(24):
        r = client.post(f"/v1/sessions/{sid}/analyze", json={"image_b64": b64(jpeg(seed=i))})
        assert r.status_code == 200, r.text
        body = r.json()
        payloads.append(body)
        if body["alerts"]:
            got_alert = True
    assert any(p["objects"] for p in payloads), "stub luôn trả về một người"
    assert got_alert, "người tiến dần vào khung hình phải sinh cảnh báo"
    alert = next(a for p in payloads for a in p["alerts"])
    assert alert["tier"] in ("info", "warning", "critical")
    assert alert["text"].endswith(".")


def test_analyze_accepts_multipart(client, sid):
    from io import BytesIO
    r = client.post(f"/v1/sessions/{sid}/analyze",
                    files={"image": ("f.jpg", BytesIO(jpeg()), "image/jpeg")})
    assert r.status_code == 200
    assert "t_ms" in r.json()


def test_analyze_object_has_overlay_box(client, sid):
    r = client.post(f"/v1/sessions/{sid}/analyze", json={"image_b64": b64(jpeg())})
    o = r.json()["objects"][0]
    x, y, w, h = o["box"]
    assert all(0.0 <= v <= 1.5 for v in (x, y, w, h))
    assert o["class_key"] and o["name"]


def test_debug_block_only_when_asked(client, sid):
    plain = client.post(f"/v1/sessions/{sid}/analyze", json={"image_b64": b64(jpeg())}).json()
    dbg = client.post(f"/v1/sessions/{sid}/analyze",
                      json={"image_b64": b64(jpeg()), "debug": True}).json()
    assert plain["debug"] is None or plain["debug"]["total_ms"] >= 0
    assert dbg["debug"]["img_size"] == [640, 480]
    assert dbg["debug"]["detect_ms"] >= 0


def test_rejects_bad_base64(client, sid):
    r = client.post(f"/v1/sessions/{sid}/analyze", json={"image_b64": "!!!not base64!!!"})
    assert r.status_code == 400


def test_rejects_undersized_image(client, sid):
    r = client.post(f"/v1/sessions/{sid}/analyze", json={"image_b64": b64(b"tiny")})
    assert r.status_code in (400, 422)


def test_rejects_oversized_image(client, sid, monkeypatch):
    big = b"\xff" * (500 * 1024)
    r = client.post(f"/v1/sessions/{sid}/analyze", json={"image_b64": b64(big)})
    assert r.status_code == 413


def test_stats_accumulate(client, sid):
    for i in range(3):
        client.post(f"/v1/sessions/{sid}/analyze", json={"image_b64": b64(jpeg(seed=i))})
    body = client.get(f"/v1/sessions/{sid}").json()
    assert body["stats"]["frames"] >= 3


# ------------------------------------------------------------------ mute / describe
def test_mute_suppresses_alerts_but_keeps_tracking(client, sid):
    r = client.post(f"/v1/sessions/{sid}/mute", json={"duration_ms": 30000})
    assert r.status_code == 200
    body = client.post(f"/v1/sessions/{sid}/analyze", json={"image_b64": b64(jpeg())}).json()
    assert body["muted"] is True and body["alerts"] == []
    assert body["objects"], "vẫn phải theo dõi để không mất state khi im lặng"


def test_describe_always_answers(client, sid):
    r = client.post(f"/v1/sessions/{sid}/describe", json={"image_b64": b64(jpeg())})
    assert r.status_code == 200
    alerts = r.json()["alerts"]
    assert len(alerts) >= 1
    assert alerts[-1]["kind"] in ("summary", "disclaimer")


def test_reset_clears_tracks(client, sid):
    client.post(f"/v1/sessions/{sid}/analyze", json={"image_b64": b64(jpeg())})
    assert client.post(f"/v1/sessions/{sid}/reset").status_code == 200
    body = client.get(f"/v1/sessions/{sid}").json()
    assert body["tracked"] == 0


def test_calibration_updates_focal_length(client, sid):
    r = client.post("/v1/calibrate?sid=" + sid,
                    json={"distance_m": 2.0, "class_key": "person", "image_b64": b64(jpeg())})
    assert r.status_code == 200
    body = r.json()
    assert body["ok"] is True, body["message"]
    assert body["f_px"] and body["f_px"] > 0
    cam = client.get(f"/v1/sessions/{sid}").json()["settings"]["camera"]
    assert cam["f_px"] == body["f_px"]


def test_session_events_are_logged(client, sid):
    for i in range(24):
        client.post(f"/v1/sessions/{sid}/analyze", json={"image_b64": b64(jpeg(seed=i))})
    events = client.get(f"/v1/sessions/{sid}/events").json()["events"]
    assert isinstance(events, list)
    if events:
        assert {"text", "tier", "kind"} <= set(events[0].keys())


def test_delete_session_closes_it(client, sid):
    r = client.delete(f"/v1/sessions/{sid}")
    assert r.status_code == 200 and r.json()["closed"] is True
    assert client.get(f"/v1/sessions/{sid}").status_code == 404


def test_ops_list_sessions(client, sid):
    body = client.get("/v1/sessions").json()
    assert body["sessions"][0]["device_id"] == "test-phone"
    assert body["detector"]["backend"] == "stub"
