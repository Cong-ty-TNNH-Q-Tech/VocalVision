"""Ghi log thống kê bằng SQLite (stdlib, không thêm dependency).

Chỉ ghi số liệu, **không bao giờ ghi ảnh**. Ảnh đi qua RAM rồi bỏ.
"""
from __future__ import annotations

import logging
import sqlite3
import threading
import time
from pathlib import Path

log = logging.getLogger("guard.db")

SCHEMA = """
CREATE TABLE IF NOT EXISTS sessions (
    session_id  TEXT PRIMARY KEY,
    device_id   TEXT,
    created_at  REAL,
    language    TEXT,
    verbosity   TEXT,
    sensitivity TEXT,
    frames      INTEGER DEFAULT 0,
    alerts      INTEGER DEFAULT 0,
    criticals   INTEGER DEFAULT 0,
    closed_at   REAL
);
CREATE TABLE IF NOT EXISTS events (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    session_id  TEXT,
    ts          REAL,
    kind        TEXT,
    tier        TEXT,
    class_key   TEXT,
    meters      REAL,
    risk        REAL,
    text        TEXT
);
CREATE INDEX IF NOT EXISTS idx_events_session ON events(session_id, ts);
"""


class Database:
    def __init__(self, path: str):
        self.path = Path(path)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.Lock()
        self._conn = sqlite3.connect(str(self.path), check_same_thread=False)
        self._conn.execute("PRAGMA journal_mode=WAL")
        self._conn.executescript(SCHEMA)
        self._conn.commit()

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    def open_session(self, session_id: str, device_id: str, settings) -> None:
        with self._lock:
            self._conn.execute(
                "INSERT OR REPLACE INTO sessions(session_id, device_id, created_at, language,"
                " verbosity, sensitivity) VALUES (?,?,?,?,?,?)",
                (session_id, device_id, time.time(), settings.language,
                 settings.verbosity, settings.sensitivity))
            self._conn.commit()

    def log_alerts(self, session_id: str, alerts) -> None:
        if not alerts:
            return
        rows = [(session_id, time.time(), a.kind, a.tier.value, a.key,
                 round(a.meters, 2), round(a.risk, 3), a.text) for a in alerts]
        with self._lock:
            self._conn.executemany(
                "INSERT INTO events(session_id, ts, kind, tier, class_key, meters, risk, text)"
                " VALUES (?,?,?,?,?,?,?,?)", rows)
            self._conn.commit()

    def close_session(self, session_id: str, stats: dict) -> None:
        with self._lock:
            self._conn.execute(
                "UPDATE sessions SET closed_at=?, frames=?, alerts=?, criticals=? WHERE session_id=?",
                (time.time(), stats.get("frames", 0), stats.get("alerts", 0),
                 stats.get("criticals", 0), session_id))
            self._conn.commit()

    def recent_events(self, session_id: str, limit: int = 50) -> list[dict]:
        with self._lock:
            cur = self._conn.execute(
                "SELECT ts, kind, tier, class_key, meters, risk, text FROM events"
                " WHERE session_id=? ORDER BY id DESC LIMIT ?", (session_id, limit))
            cols = [c[0] for c in cur.description]
            return [dict(zip(cols, r)) for r in cur.fetchall()]
