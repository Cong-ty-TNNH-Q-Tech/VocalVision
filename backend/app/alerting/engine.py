"""Bộ máy cảnh báo: theo dõi - ước lượng - debounce - ngân sách lời nói.

Đây là phần quyết định *im lặng hay lên tiếng*, tức là phần ảnh hưởng trực tiếp
tới an toàn và tới chứng "quá tải cảnh báo". Logic được cô lập ở đây, không phụ
thuộc FastAPI/torch để test bằng đồng hồ giả.

Trình xử lý một khung hình:
    detection -> TrackState (làm trơn khoảng cách, tính tốc độ lại gần)
              -> RiskEngine (tier)
              -> hysteresis (chống nhấp nháy mức)
              -> debounce/cooldown theo từng track
              -> giới hạn tốc độ nói toàn cục
              -> Alert (kèm preempt cho CRITICAL)
"""
from __future__ import annotations

from collections import deque
from dataclasses import dataclass, field
from typing import Callable

from ..vision.classes import ClassSpec, MotionGroup, get_spec
from ..vision.detector import RawDetection
from ..vision.geometry import Band, CameraModel, DistanceEstimate, Zone, estimate_distance, is_overhead, zone_of
from ..vision.risk import Tier, evaluate, RiskInput
from . import phrasing as ph

MISS_TOLERANCE_MS = 700        #: mất track bao lâu thì coi là đã ra khỏi vùng
PRUNE_MS = 2500                #: bao lâu thì xoá hẳn state
BELOW_STREAK_TO_DROP = 3       #: hysteresis: mấy khung liên tiếp thấp hơn mới được hạ mức
SPEED_WINDOW_MS = 900          #: cửa sổ tính tốc độ đóng khoảng cách

KIND_ALERT = "alert"
KIND_CLEAR = "clear"
KIND_SUMMARY = "summary"
KIND_DISCLAIMER = "disclaimer"


@dataclass(frozen=True)
class Alert:
    key: str
    kind: str
    text: str
    tier: Tier
    zone: Zone
    band: Band
    meters: float
    risk: float
    #: True -> client phải chen ngang (QUEUE_FLUSH)
    preempt: bool
    t_ms: int

    def as_dict(self) -> dict:
        return {
            "key": self.key, "kind": self.kind, "text": self.text, "tier": self.tier.value,
            "zone": self.zone.value, "band": self.band.value, "meters": round(self.meters, 2),
            "risk": round(self.risk, 3), "preempt": self.preempt, "t_ms": self.t_ms,
        }


@dataclass
class TrackedObject:
    """Trạng thái đã làm trơn - đủ cho log, overlay và câu truy vấn."""
    key: str
    coco_id: int
    spec_key: str
    name_vi: str
    zone: Zone
    band: Band
    tier: Tier
    meters: float
    risk: float
    conf: float
    closing_speed: float | None
    overhead: bool
    box_norm: tuple[float, float, float, float]
    age_s: float

    def as_dict(self) -> dict:
        return {
            "key": self.key, "coco_id": self.coco_id, "class_key": self.spec_key,
            "name": self.name_vi, "zone": self.zone.value, "band": self.band.value,
            "tier": self.tier.value, "meters": round(self.meters, 2), "risk": round(self.risk, 3),
            "conf": round(self.conf, 3), "closing": self.closing_speed,
            "overhead": self.overhead, "age_s": round(self.age_s, 2),
            "box": [round(v, 4) for v in self.box_norm],
        }

    def to_subject(self) -> ph.Subject:
        return ph.Subject(
            key=self.spec_key, name_vi=self.name_vi, name_en=get_spec(self.coco_id).en,
            zone=self.zone, band=self.band, tier=self.tier, meters=self.meters,
            closing=bool(self.closing_speed and self.closing_speed > 0.2),
            overhead=self.overhead, low=get_spec(self.coco_id).low_obstacle,
        )


@dataclass
class _Track:
    key: str
    coco_id: int
    spec: ClassSpec
    first_seen_ms: int
    last_seen_ms: int
    box: object
    meters: float
    conf: float
    zone: Zone
    band: Band
    overhead: bool
    history: deque = field(default_factory=deque)
    closing_speed: float | None = None
    tier: Tier = Tier.NONE
    below_streak: int = 0
    emitted_tier: Tier = Tier.NONE
    last_spoken_ms: int = -10 ** 9
    cleared: bool = False

    @property
    def age_s(self) -> float:
        return max(0.0, (self.last_seen_ms - self.first_seen_ms) / 1000.0)


@dataclass
class FrameResult:
    alerts: list[Alert]
    objects: list[TrackedObject]
    heartbeat: bool
    dropped: int
    t_ms: int

    def as_dict(self) -> dict:
        return {
            "t_ms": self.t_ms,
            "alerts": [a.as_dict() for a in self.alerts],
            "objects": [o.as_dict() for o in self.objects],
            "heartbeat": self.heartbeat,
            "dropped": self.dropped,
        }


class AlertEngine:
    def __init__(self, settings, cooldown: dict[Tier, int], clock: Callable[[], int] | None = None):
        self.s = settings
        self.cooldown = cooldown
        self._clock = clock or (lambda: 0)
        self.tracks: dict[str, _Track] = {}
        self.last_any_spoken_ms: int = -10 ** 9
        self.last_heartbeat_ms: int = -10 ** 9
        self.disclaimer_pending: bool = bool(getattr(settings, "announce_disclaimer", True))
        self._dropped: int = 0

    # ------------------------------------------------------------------ helpers
    def _key_for(self, det: RawDetection, img_w: int) -> str:
        if det.track_id is not None:
            return f"t{det.track_id}"
        # không có tracker: gom theo lớp + 4 cột ngang - đủ để chống spam
        col = min(3, int(4.0 * det.box.cx / max(1, img_w)))
        return f"c{det.coco_id}_{col}"

    def _speed(self, tr: _Track, meters: float, t_ms: int) -> float | None:
        tr.history.append((t_ms, meters))
        while tr.history and t_ms - tr.history[0][0] > SPEED_WINDOW_MS:
            tr.history.popleft()
        if len(tr.history) < 2:
            return None
        t0, d0 = tr.history[0]
        dt = (t_ms - t0) / 1000.0
        if dt < 0.15:
            return None
        return round((d0 - meters) / dt, 3)     # dương = đang lại gần

    # ------------------------------------------------------------------ main
    def process(self, dets: list[RawDetection], img_w: int, img_h: int,
                t_ms: int | None = None, describe: bool = False) -> FrameResult:
        t_ms = int(t_ms if t_ms is not None else self._clock())
        cam: CameraModel = self.s.camera
        enabled = set(self.s.enabled_keys or [])
        min_tier = self.s.min_tier()
        objects: list[TrackedObject] = []

        for det in dets:
            spec = get_spec(det.coco_id)
            if spec.group is MotionGroup.IGNORE or spec.key not in enabled:
                continue
            if det.conf < spec.min_conf:
                continue
            if det.box.h < 0.02 * img_h:
                self._dropped += 1
                continue

            key = self._key_for(det, img_w)
            est: DistanceEstimate = estimate_distance(det.box, spec, cam, img_w, img_h)
            tr = self.tracks.get(key)
            if tr is None:
                tr = _Track(key, det.coco_id, spec, t_ms, t_ms, det.box, est.meters,
                            det.conf, Zone.CENTER, est.band, False)
                self.tracks[key] = tr
            else:
                # làm trơn khoảng cách để tránh nhảy dải liên tục
                tr.meters = 0.55 * est.meters + 0.45 * tr.meters
                tr.box = det.box
                tr.conf = max(det.conf, tr.conf * 0.9)
                tr.last_seen_ms = t_ms
            tr.zone = zone_of(det.box, img_w, spec.danger)
            tr.band = _band_of_clamped(tr.meters)
            tr.overhead = spec.overhead or (is_overhead(det.box, cam, img_h) and spec.height_m >= 1.4)
            tr.closing_speed = self._speed(tr, tr.meters, t_ms)

            tier, risk, _ttc = evaluate(
                RiskInput(spec=spec, band=tr.band, zone=tr.zone, meters=tr.meters,
                          closing_speed=tr.closing_speed, age_s=tr.age_s, group=spec.group,
                          confidence=est.confidence, overhead=tr.overhead),
                self.s.sensitivity)
            self._apply_hysteresis(tr, tier)
            objects.append(TrackedObject(
                key=tr.key, coco_id=tr.coco_id, spec_key=spec.key, name_vi=spec.vi,
                zone=tr.zone, band=tr.band, tier=tr.tier, meters=tr.meters, risk=risk,
                conf=tr.conf, closing_speed=tr.closing_speed, overhead=tr.overhead,
                box_norm=det.box.normalized(img_w, img_h), age_s=tr.age_s,
            ))

        self._prune(t_ms)
        objects.sort(key=lambda o: (-o.tier.rank, o.meters))

        alerts: list[Alert] = []
        if self.disclaimer_pending and self.s.announce_disclaimer:
            self.disclaimer_pending = False
            alerts.append(Alert("disclaimer", KIND_DISCLAIMER,
                                ph.DISCLAIMER_VI if not self.s.language.startswith("en") else ph.DISCLAIMER_EN,
                                Tier.WARNING, Zone.CENTER, Band.IGNORE, 0.0, 0.0, True, t_ms))
            self.last_any_spoken_ms = t_ms

        if describe:
            alerts.append(self._summary(objects, t_ms))
            return FrameResult(alerts, objects, False, self._dropped, t_ms)

        alerts.extend(self._select(objects, t_ms, min_tier))
        heartbeat = self._heartbeat(t_ms, bool(alerts))
        return FrameResult(alerts, objects, heartbeat, self._dropped, t_ms)

    # ------------------------------------------------------------------ tier hysteresis
    def _apply_hysteresis(self, tr: _Track, new: Tier) -> None:
        if new.rank >= tr.tier.rank:
            tr.tier = new
            tr.below_streak = 0
            return
        tr.below_streak += 1
        if tr.below_streak >= BELOW_STREAK_TO_DROP:
            tr.tier = new
            tr.below_streak = 0

    # ------------------------------------------------------------------ debounce
    def _select(self, objects: list[TrackedObject], t_ms: int, min_tier: Tier) -> list[Alert]:
        out: list[Alert] = []
        for o in objects:
            if len(out) >= self.s.max_alerts_per_frame:
                break
            if o.tier.rank < min_tier.rank:
                continue
            tr = self.tracks.get(o.key)
            if tr is None:
                continue
            critical = o.tier is Tier.CRITICAL
            escalated = o.tier.rank > tr.emitted_tier.rank
            cooled = (t_ms - tr.last_spoken_ms) >= self.cooldown.get(o.tier, 5000)
            budget_ok = critical or (t_ms - self.last_any_spoken_ms) >= self.s.min_interval_ms
            if (escalated or cooled) and budget_ok:
                subj = o.to_subject()
                out.append(Alert(
                    key=o.key, kind=KIND_ALERT, text=ph.alert_text(subj, self.s.language),
                    tier=o.tier, zone=o.zone, band=o.band, meters=o.meters, risk=o.risk,
                    preempt=critical, t_ms=t_ms,
                ))
                tr.emitted_tier = o.tier
                tr.last_spoken_ms = t_ms
                tr.cleared = False
                self.last_any_spoken_ms = t_ms
        if len(out) < self.s.max_alerts_per_frame:
            cleared = self._clearances(t_ms)
            if cleared:
                out.extend(cleared)
        return out

    def _clearances(self, t_ms: int) -> list[Alert]:
        """Thông báo 'đã qua' cho vật vừa rời khỏi vùng - tối đa 1 lần/track."""
        out: list[Alert] = []
        if self.s.verbosity != "detailed":
            return out
        if (t_ms - self.last_any_spoken_ms) < self.s.min_interval_ms:
            return out
        for tr in self.tracks.values():
            if tr.cleared or tr.emitted_tier.rank < Tier.WARNING.rank:
                continue
            if (t_ms - tr.last_seen_ms) > MISS_TOLERANCE_MS:
                tr.cleared = True
                out.append(Alert(tr.key, KIND_CLEAR, ph.clear_text(self.s.language),
                                 Tier.INFO, tr.zone, Band.IGNORE, tr.meters, 0.0, False, t_ms))
                self.last_any_spoken_ms = t_ms
                break
        return out

    def _summary(self, objects: list[TrackedObject], t_ms: int) -> Alert:
        top = [o.to_subject() for o in objects if o.band is not Band.IGNORE][:3]
        text = ph.summarize(top, self.s.language)
        worst = objects[0] if objects else None
        return Alert("summary", KIND_SUMMARY, text,
                     worst.tier if worst else Tier.INFO,
                     worst.zone if worst else Zone.CENTER,
                     worst.band if worst else Band.IGNORE,
                     worst.meters if worst else 0.0,
                     worst.risk if worst else 0.0, True, t_ms)

    def _heartbeat(self, t_ms: int, emitted: bool) -> bool:
        """Báo app vẫn đang quét: nếu im lặng quá lâu thì phát nhịp nhỏ."""
        if emitted:
            return False
        quiet = (t_ms - self.last_any_spoken_ms) > 12_000
        fresh = (t_ms - self.last_heartbeat_ms) > 8_000
        if quiet and fresh:
            self.last_heartbeat_ms = t_ms
            return True
        return False

    def _prune(self, t_ms: int) -> None:
        stale = [k for k, tr in self.tracks.items() if t_ms - tr.last_seen_ms > PRUNE_MS]
        for k in stale:
            self.tracks.pop(k, None)

    def reset(self) -> None:
        self.tracks.clear()
        self.last_any_spoken_ms = -10 ** 9
        self.last_heartbeat_ms = -10 ** 9
        self._dropped = 0
        self.disclaimer_pending = bool(self.s.announce_disclaimer)


def _band_of_clamped(meters: float) -> Band:
    from ..vision.geometry import band_of
    return band_of(meters)
