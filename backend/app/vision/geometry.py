"""Hình học camera đơn mắt: ước lượng khoảng cách, chia dải và chia vùng hướng.

Không cố gắng đo mét chính xác. Mục tiêu là trả về **dải khoảng cách**
(GẦN / VỪA / XA) kèm độ tin cậy, đủ để câu cảnh báo ngắn và an toàn.

Hai phương pháp được hợp nhất:
  1. ``height``  - dựa vào chiều cao pixel của bbox và chiều cao vật lý chuẩn của lớp.
                   Làm việc với mọi vật, kể cả vật cao không chạm đất trong khung hình.
  2. ``ground``  - chiếu đáy bbox xuống mặt phẳng đất, dùng góc chúi và chiều cao camera.
                   Chính xác hơn với vật thấp (chó, bậc thềm, cọc).
"""
from __future__ import annotations

import math
from dataclasses import dataclass
from enum import Enum

from .classes import BAND_FAR_M, BAND_MID_M, BAND_NEAR_M, MAX_RANGE_M, ClassSpec


class Band(str, Enum):
    NEAR = "near"    # < 1.5 m  - trong với phản ứng
    MID = "mid"      # 1.5-3 m  - vùng cảnh báo chính
    FAR = "far"      # 3-6 m    - chỉ INFO / truy vấn
    IGNORE = "ignore"


class Zone(str, Enum):
    LEFT = "left"
    CENTER = "center"
    RIGHT = "right"


class Method(str, Enum):
    HEIGHT = "height"
    GROUND = "ground"
    FUSED = "fused"
    NONE = "none"


@dataclass(frozen=True)
class Box:
    """Hình chữ nhật trong hệ pixel gốc của ảnh đã giải mã."""
    x1: float
    y1: float
    x2: float
    y2: float

    @property
    def w(self) -> float:
        return max(0.0, self.x2 - self.x1)

    @property
    def h(self) -> float:
        return max(0.0, self.y2 - self.y1)

    @property
    def cx(self) -> float:
        return (self.x1 + self.x2) / 2.0

    @property
    def bottom(self) -> float:
        return self.y2

    @property
    def top(self) -> float:
        return self.y1

    def normalized(self, img_w: int, img_h: int) -> tuple[float, float, float, float]:
        """(x, y, w, h) theo tỉ lệ 0..1, phục vụ vẽ đè lên preview trên điện thoại."""
        if img_w <= 0 or img_h <= 0:
            return (0.0, 0.0, 0.0, 0.0)
        return (self.x1 / img_w, self.y1 / img_h, self.w / img_w, self.h / img_h)


@dataclass
class CameraModel:
    """Thông số máy ảnh đơn giản hoá, hiệu chỉnh được từ phía client."""
    hfov_deg: float = 70.0
    pitch_deg: float = 15.0        # dương = chúi xuống dưới
    height_m: float = 1.30         # độ cao camera so với mặt đất
    f_px: float | None = None      # tiêu đo hiệu chuẩn sẵn (theo chiều cao ảnh); ưu tiên cao hơn hfov
    aspect: float = 4.0 / 3.0      # w/h của khung ảnh

    def fy(self, img_h: int) -> float:
        """Tiêu cự theo trục đứng, tính bằng pixel."""
        if self.f_px:
            return float(self.f_px)
        fx = (img_h * self.aspect) / 2.0 / math.tan(math.radians(self.hfov_deg) / 2.0)
        return fx

    def cy(self, img_h: int) -> float:
        return img_h / 2.0


@dataclass(frozen=True)
class DistanceEstimate:
    meters: float
    band: Band
    method: Method
    #: 0..1 - thấp nghĩa là hai phương pháp mâu thuẫn, câu nói sẽ bớt khẳng định
    confidence: float


# ----------------------------------------------------------------------------- dải & vùng
def band_of(meters: float) -> Band:
    if meters <= 0 or math.isnan(meters) or math.isinf(meters):
        return Band.IGNORE
    if meters < BAND_NEAR_M:
        return Band.NEAR
    if meters < BAND_MID_M:
        return Band.MID
    if meters <= BAND_FAR_M:
        return Band.FAR
    return Band.IGNORE


def zone_of(box: Box, img_w: int, danger: float) -> Zone:
    """Chia ba phần theo chiều ngang.

    Với lớp nguy hiểm cao (>=0.8), vùng CENTER được mở rộng ra 50% giữa ảnh
    để tránh nói sai trái/phải cho vật rất cần cảnh báo.
    """
    if img_w <= 0:
        return Zone.CENTER
    r = box.cx / img_w
    if danger >= 0.8:
        lo, hi = 0.25, 0.75
    else:
        lo, hi = 1.0 / 3.0, 2.0 / 3.0
    if r < lo:
        return Zone.LEFT
    if r > hi:
        return Zone.RIGHT
    return Zone.CENTER


# ----------------------------------------------------------------------------- các phương pháp
def _clamp(v: float, lo: float, hi: float) -> float:
    return max(lo, min(hi, v))


def distance_by_height(box: Box, spec: ClassSpec, cam: CameraModel, img_w: int, img_h: int) -> float | None:
    """D = f_y * H_vật / h_box.  Trả về None nếu bbox quá nhỏ hoặc chiều cao vô lý."""
    if box.h <= 2.0 or img_h <= 0:
        return None
    fy = cam.fy(img_h)
    d = fy * spec.height_m / box.h
    if d <= 0.05 or d > 20.0:
        return None
    return d


def distance_by_ground(box: Box, cam: CameraModel, img_w: int, img_h: int) -> float | None:
    """Giao tia qua đáy bbox với mặt phẳng đất.

    Chỉ hợp lệ khi vật thực sự chạm đất trong khung hình và camera chúi xuống.
    """
    pitch = math.radians(cam.pitch_deg)
    fy = cam.fy(img_h)
    cy = cam.cy(img_h)
    # góc của tia so với trục quang, dương khi điểm nằm dưới tâm ảnh
    alpha = math.atan((box.bottom - cy) / fy)
    below_horizon = pitch + alpha
    if below_horizon <= math.radians(2.0):
        # vật nằm trên/tiệm cận đường chân trời -> khoảng cách vô nghĩa
        return None
    d = cam.height_m / math.tan(below_horizon)
    if d <= 0.05 or d > 20.0:
        return None
    return d


def estimate_distance(box: Box, spec: ClassSpec, cam: CameraModel,
                      img_w: int, img_h: int,
                      min_box_h_ratio: float = 0.0) -> DistanceEstimate:
    """Hợp nhất hai phương pháp thành một ước lượng khoảng cách."""
    if img_h <= 0:
        return DistanceEstimate(0.0, Band.IGNORE, Method.NONE, 0.0)
    if min_box_h_ratio > 0 and box.h < min_box_h_ratio * img_h:
        return DistanceEstimate(0.0, Band.IGNORE, Method.NONE, 0.0)

    d_h = distance_by_height(box, spec, cam, img_w, img_h)
    # vật thấp (con chó, cái ghế) thì đáy bbox gần đất -> ground đáng tin hơn
    d_g = distance_by_ground(box, cam, img_w, img_h) if spec.height_m <= 1.7 else None

    if d_h is None and d_g is None:
        return DistanceEstimate(0.0, Band.IGNORE, Method.NONE, 0.0)
    if d_h is None:
        return _finish(d_g, Method.GROUND, 0.6)
    if d_g is None:
        return _finish(d_h, Method.HEIGHT, 0.7)

    # cả hai: lấy trung bình có trọng số, ưu tiên ground cho vật thấp
    w_g = 0.65 if spec.height_m <= 1.0 else 0.45
    fused = w_g * d_g + (1.0 - w_g) * d_h
    band_h, band_g = band_of(d_h), band_of(d_g)
    confidence = 0.85 if band_h is band_g else 0.55
    if band_h is not band_g:
        # thiên về an toàn: khi mâu thuẫn, chọn dải gần hơn
        order = {Band.NEAR: 0, Band.MID: 1, Band.FAR: 2, Band.IGNORE: 3}
        if order[band_h] <= order[band_g]:
            fused = min(fused, d_h)
        else:
            fused = min(fused, d_g)
        confidence = 0.5
    return _finish(fused, Method.FUSED, confidence)


def _finish(meters: float, method: Method, confidence: float) -> DistanceEstimate:
    m = _clamp(meters, 0.2, MAX_RANGE_M + 0.5)
    band = band_of(m)
    if band is Band.IGNORE and m > MAX_RANGE_M:
        # vượt tầm: giữ khoảng cách thật để log, nhưng gắn cờ BỎ QUA
        return DistanceEstimate(m, Band.IGNORE, method, confidence)
    return DistanceEstimate(m, band, method, round(_clamp(confidence, 0.0, 1.0), 2))


def is_overhead(box: Box, cam: CameraModel, img_h: int, margin: float = 0.06) -> bool:
    """Đỉnh bbox nằm cao hơn đường chân trời dự kiến -> vật cản tầm ngực/trên đầu."""
    horizon = cam.cy(img_h) - cam.fy(img_h) * math.tan(math.radians(cam.pitch_deg))
    return box.top < horizon + margin * img_h
