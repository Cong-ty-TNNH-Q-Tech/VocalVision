"""Danh mục lớp đối tượng phục vụ cảnh báo cho người khiếm thị.

Mỗi lớp COCO được ánh xạ tới:
  - tên tiếng Việt / tiếng Anh dùng cho TTS,
  - chiều cao vật lý chuẩn (mét) để ước lượng khoảng cách bằng camera đơn,
  - trọng số nguy hiểm (0..1) dùng trong chấm điểm rủi ro,
  - ngưỡng confidence riêng,
  - nhóm (động / tĩnh / bỏ qua) để quyết định có bật mặc định hay không.

Module này cố ý không phụ thuộc torch/ultralytics để unit test chạy nhanh.
"""
from __future__ import annotations

from dataclasses import dataclass
from enum import Enum


class MotionGroup(str, Enum):
    DYNAMIC = "dynamic"   # có thể tự di chuyển -> cần TTC
    STATIC = "static"     # vật cản đứng yên
    IGNORE = "ignore"     # không cảnh báo


@dataclass(frozen=True)
class ClassSpec:
    coco_id: int
    key: str
    vi: str
    en: str
    height_m: float
    danger: float
    group: MotionGroup
    min_conf: float = 0.30
    enabled: bool = True
    #: cảnh báo ngay cả khi không ở vùng giữa (vật thấp dễ vấp)
    low_obstacle: bool = False
    #: vật cản tầm ngực/trên cao (cửa kính, biển treo)
    overhead: bool = False


_REGISTRY: dict[int, ClassSpec] = {}
_BY_KEY: dict[str, ClassSpec] = {}


def _add(spec: ClassSpec) -> ClassSpec:
    _REGISTRY[spec.coco_id] = spec
    _BY_KEY[spec.key] = spec
    return spec


# --- Nhóm động, nguy hiểm cao ------------------------------------------------
PERSON = _add(ClassSpec(0, "person", "người", "person", 1.65, 0.75, MotionGroup.DYNAMIC, 0.25))
BICYCLE = _add(ClassSpec(1, "bicycle", "xe đạp", "bicycle", 1.20, 0.85, MotionGroup.DYNAMIC, 0.30))
CAR = _add(ClassSpec(2, "car", "ô tô", "car", 1.50, 1.00, MotionGroup.DYNAMIC, 0.25))
MOTORCYCLE = _add(ClassSpec(3, "motorcycle", "xe máy", "motorcycle", 1.20, 0.95, MotionGroup.DYNAMIC, 0.25))
AIRPLANE = _add(ClassSpec(4, "airplane", "máy bay", "airplane", 3.0, 0.0, MotionGroup.IGNORE, 0.4, False))
BUS = _add(ClassSpec(5, "bus", "xe buýt", "bus", 2.80, 1.00, MotionGroup.DYNAMIC, 0.25))
TRAIN = _add(ClassSpec(6, "train", "tàu hoả", "train", 3.20, 1.00, MotionGroup.DYNAMIC, 0.28))
TRUCK = _add(ClassSpec(7, "truck", "xe tải", "truck", 2.40, 1.00, MotionGroup.DYNAMIC, 0.25))

# --- Nhóm tĩnh, nguy hiểm trung bình/cao ------------------------------------
BOAT = _add(ClassSpec(8, "boat", "thuyền", "boat", 1.2, 0.0, MotionGroup.IGNORE, 0.4, False))
TRAFFIC_LIGHT = _add(ClassSpec(9, "traffic_light", "đèn tín hiệu", "traffic light", 2.5, 0.0, MotionGroup.IGNORE, 0.4, False))
FIRE_HYDRANT = _add(ClassSpec(10, "fire_hydrant", "trụ cứu hoả", "fire hydrant", 0.7, 0.45, MotionGroup.STATIC, 0.35, low_obstacle=True))
STOP_SIGN = _add(ClassSpec(11, "stop_sign", "biển báo", "stop sign", 1.8, 0.0, MotionGroup.IGNORE, 0.4, False))
PARKING_METER = _add(ClassSpec(12, "parking_meter", "cột thu phí", "parking meter", 1.4, 0.5, MotionGroup.STATIC, 0.4))
BENCH = _add(ClassSpec(13, "bench", "ghế băng", "bench", 0.75, 0.55, MotionGroup.STATIC, 0.32, low_obstacle=True))
BIRD = _add(ClassSpec(14, "bird", "con chim", "bird", 0.3, 0.0, MotionGroup.IGNORE, 0.45, False))
CAT = _add(ClassSpec(15, "cat", "con mèo", "cat", 0.28, 0.40, MotionGroup.DYNAMIC, 0.40, low_obstacle=True))
DOG = _add(ClassSpec(16, "dog", "con chó", "dog", 0.55, 0.55, MotionGroup.DYNAMIC, 0.32, low_obstacle=True))
HORSE = _add(ClassSpec(17, "horse", "con ngựa", "horse", 1.5, 0.7, MotionGroup.DYNAMIC, 0.35))
SHEEP = _add(ClassSpec(18, "sheep", "con cừu", "sheep", 0.9, 0.45, MotionGroup.DYNAMIC, 0.4))
COW = _add(ClassSpec(19, "cow", "con bò", "cow", 1.4, 0.5, MotionGroup.DYNAMIC, 0.4))
ELEPHANT = _add(ClassSpec(20, "elephant", "con voi", "elephant", 2.6, 0.8, MotionGroup.DYNAMIC, 0.4))
BEAR = _add(ClassSpec(21, "bear", "con gấu", "bear", 1.4, 0.9, MotionGroup.DYNAMIC, 0.4))
ZEBRA = _add(ClassSpec(22, "zebra", "ngựa vằn", "zebra", 1.4, 0.6, MotionGroup.DYNAMIC, 0.45, False))
GIRAFFE = _add(ClassSpec(23, "giraffe", "hươu cao cổ", "giraffe", 4.0, 0.5, MotionGroup.DYNAMIC, 0.45, False))

# --- Đồ nội thất / vật cản trong nhà ----------------------------------------
BACKPACK = _add(ClassSpec(24, "backpack", "ba lô", "backpack", 0.45, 0.25, MotionGroup.STATIC, 0.40, low_obstacle=True))
UMBRELLA = _add(ClassSpec(25, "umbrella", "cái ô", "umbrella", 1.1, 0.25, MotionGroup.STATIC, 0.40, False))
HANDBAG = _add(ClassSpec(26, "handbag", "túi xách", "handbag", 0.35, 0.35, MotionGroup.STATIC, 0.38, low_obstacle=True))
TIE = _add(ClassSpec(27, "tie", "cà vạt", "tie", 0.5, 0.0, MotionGroup.IGNORE, 0.5, False))
SUITCASE = _add(ClassSpec(28, "suitcase", "va li", "suitcase", 0.70, 0.40, MotionGroup.STATIC, 0.35, low_obstacle=True))
FRISBEE = _add(ClassSpec(29, "frisbee", "đĩa ném", "frisbee", 0.3, 0.0, MotionGroup.IGNORE, 0.45, False))
SKIS = _add(ClassSpec(30, "skis", "ván trượt", "skis", 1.0, 0.0, MotionGroup.IGNORE, 0.45, False))
SNOWBOARD = _add(ClassSpec(31, "snowboard", "ván tuyết", "snowboard", 1.0, 0.0, MotionGroup.IGNORE, 0.45, False))
SPORTS_BALL = _add(ClassSpec(32, "sports_ball", "quả bóng", "ball", 0.25, 0.40, MotionGroup.STATIC, 0.40, low_obstacle=True))
KITE = _add(ClassSpec(33, "kite", "con diều", "kite", 1.0, 0.0, MotionGroup.IGNORE, 0.45, False))
BASEBALL_BAT = _add(ClassSpec(34, "baseball_bat", "gậy bóng chày", "bat", 0.9, 0.3, MotionGroup.STATIC, 0.45, False))
BASEBALL_GLOVE = _add(ClassSpec(35, "baseball_glove", "găng bóng", "glove", 0.3, 0.0, MotionGroup.IGNORE, 0.45, False))
SKATEBOARD = _add(ClassSpec(36, "skateboard", "ván trượt pa-tin", "skateboard", 0.15, 0.45, MotionGroup.STATIC, 0.40, low_obstacle=True))
SURFBOARD = _add(ClassSpec(37, "surfboard", "ván lướt", "surfboard", 1.0, 0.0, MotionGroup.IGNORE, 0.45, False))
TENNIS_RACKET = _add(ClassSpec(38, "tennis_racket", "vợt tennis", "racket", 0.7, 0.0, MotionGroup.IGNORE, 0.45, False))
BOTTLE = _add(ClassSpec(39, "bottle", "cái chai", "bottle", 0.25, 0.25, MotionGroup.STATIC, 0.42, low_obstacle=True))
# 40..87: phần lớn là đồ vật trên bàn, không phải vật cản khi đi lại -> tắt mặc định
WAREHOUSE = _add(ClassSpec(40, "warehouse", "nhà kho", "warehouse", 4.0, 0.0, MotionGroup.IGNORE, 0.5, False))
DESK = _add(ClassSpec(77, "desk", "cái bàn", "desk", 0.75, 0.50, MotionGroup.STATIC, 0.35, low_obstacle=True))
TABLE = _add(ClassSpec(61, "table", "cái bàn", "table", 0.75, 0.50, MotionGroup.STATIC, 0.32, low_obstacle=True))
CHAIR = _add(ClassSpec(56, "chair", "cái ghế", "chair", 0.90, 0.50, MotionGroup.STATIC, 0.32, low_obstacle=True))
COUCH = _add(ClassSpec(57, "couch", "ghế sofa", "couch", 0.85, 0.55, MotionGroup.STATIC, 0.32, low_obstacle=True))
BED = _add(ClassSpec(58, "bed", "cái giường", "bed", 0.55, 0.60, MotionGroup.STATIC, 0.32, low_obstacle=True))
POTTED_PLANT = _add(ClassSpec(64, "potted_plant", "chậu cây", "potted plant", 0.90, 0.40, MotionGroup.STATIC, 0.35, low_obstacle=True))
TOILET = _add(ClassSpec(71, "toilet", "bồn cầu", "toilet", 0.40, 0.45, MotionGroup.STATIC, 0.40, low_obstacle=True))
TVMONITOR = _add(ClassSpec(73, "tv_monitor", "tivi", "TV", 0.60, 0.45, MotionGroup.STATIC, 0.38, overhead=True))
LAPTOP = _add(ClassSpec(63, "laptop", "laptop", "laptop", 0.25, 0.25, MotionGroup.STATIC, 0.42, False))
REFRIGERATOR = _add(ClassSpec(67, "refrigerator", "tủ lạnh", "refrigerator", 1.80, 0.70, MotionGroup.STATIC, 0.32))
CUP = _add(ClassSpec(41, "cup", "cái cốc", "cup", 0.1, 0.0, MotionGroup.IGNORE, 0.45, False))
# Các id còn lại của COCO (42..80) được đăng ký động với nhóm IGNORE.

_ID_NOISE = {
    42: "fork", 43: "knife", 44: "spoon", 45: "bowl", 46: "wine_glass", 47: "cup",
    48: "sandwich", 49: "broccoli", 50: "carrot", 51: "hot_dog", 52: "pizza", 53: "donut",
    54: "cake", 59: "pottedplant", 60: "tvmonitor", 62: "handbag", 65: "sink",
    66: "scrubbing_brush", 68: "clock", 69: "vase", 70: "scissors", 72: "wine_bottle",
    74: "cell_phone", 75: "microwave", 76: "oven", 78: "book", 79: "clock", 80: "vase",
}
for _cid, _name in _ID_NOISE.items():
    if _cid not in _REGISTRY:
        _add(ClassSpec(_cid, _name, _name.replace("_", " "), _name.replace("_", " "),
                      0.2, 0.0, MotionGroup.IGNORE, 0.5, False))

#: Trọng số nguy hiểm mặc định cho lớp không có trong danh mục (id 81..89 COCO)
UNKNOWN_SPEC = ClassSpec(-1, "object", "vật cản", "object", 0.8, 0.40, MotionGroup.STATIC, 0.40)


def get_spec(coco_id: int) -> ClassSpec:
    """Trả về ClassSpec của một id COCO, dùng spec chung nếu không biết."""
    return _REGISTRY.get(int(coco_id), UNKNOWN_SPEC)


def get_spec_by_key(key: str) -> ClassSpec | None:
    return _BY_KEY.get(key)


def all_specs() -> list[ClassSpec]:
    return sorted(_REGISTRY.values(), key=lambda s: s.coco_id)


def enabled_specs() -> list[ClassSpec]:
    """Các lớp thực sự được cảnh báo - nguồn duy nhất cho UI và sinh câu nói.

    Không lọc ngược qua key: id 26 ("handbag", túi xách) và id 62 (lớp IGNORE
    tên tiếng Anh) trùng key, lọc theo key sẽ nhặt cả tên tiếng Anh vào câu
    tiếng Việt.
    """
    return sorted([s for s in _REGISTRY.values()
                   if s.enabled and s.group is not MotionGroup.IGNORE],
                  key=lambda s: s.coco_id)


def default_enabled_keys() -> list[str]:
    return [s.key for s in enabled_specs()]


#: Dải khoảng cách (mét) - quyết định từ vựng cảnh báo.
BAND_NEAR_M = 1.5
BAND_MID_M = 3.0
BAND_FAR_M = 6.0
#: Không bao giờ cảnh báo xa hơn ngưỡng này.
MAX_RANGE_M = 6.0
#: Bỏ detection nhỏ hơn ngưỡng này (tỉ lệ chiều cao khung hình) - lọc nhiễu xa vô ích.
MIN_BOX_H_RATIO = 0.035
