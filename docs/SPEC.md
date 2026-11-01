# ObjectGuard — Đặc tả kỹ thuật

**Ứng dụng di động cảnh báo vật cản cho người khiếm thị (YOLO + Text-to-Speech)**

| | |
|---|---|
| Phiên bản | v0.3 (đo lại độ trễ bằng 60 frame, cập nhật kết quả thật) |
| Trạng thái | Backend xong + 111 test xanh; App Expo typecheck/bundle sạch; **chưa cắm máy thật** |
| Phạm vi | MVP Android chạy trong Expo Go, suy luận trên máy tính LAN |
| Công nghệ | Expo SDK 51 (React Native) · Python FastAPI · Ultralytics YOLOv8n · expo-speech |
| Ngôn ngữ | Tiếng Việt (mặc định) · Tiếng Anh |

> File này là **nguồn sự thật duy nhất** về thiết kế. Mọi con số ghi ở đây đều lấy
> thẳng từ code hoặc từ phép đo đã chạy lại; tiến độ thực thi nằm ở `PROGRESS.md`.

---

## 1. Phân tích bài toán

### 1.1 Vấn đề
Gậy trắng và chó dẫn đường chỉ xử lý được vật cản **sát mặt đất, trong tầm với ~1,0–1,2 m**.
Chúng không cảnh báo được:

- vật thể **động đang lao tới** (xe máy cắt ngang vỉa hè),
- vật cản **tầm ngực/trên đầu** (cửa kính, biển hiệu treo thấp, cành cây, ô cửa mở hé),
- **bản chất** của vật ("đây là người, cột điện hay ô tô đang đỗ?"),
- vật ở khoảng **1,5–6 m phía trước** — đúng vùng mà người đi bộ còn đủ thời gian đổi hướng.

Điện thoại người dùng đang có sẵn đã có camera + speaker + rung + WiFi. Bài toán là biến nó
thành thiết bị cảnh báo **thời gian thực, bằng lời nói, không gây nhiễu quá mức**.

### 1.2 Ba ràng buộc làm đổi toàn bộ thiết kế
| Ràng buộc | Hệ quả thiết kế |
|---|---|
| **Tai là kênh tuần tự** — TTS không đọc hai câu cùng lúc | Bộ máy cảnh báo phải **chọn 1 câu** để nói, có ngân sách lời nói + cooldown + hàng đợi ưu tiên, chứ không "thấy gì đọc nấy" |
| **Sai lầm phí tổn lớn** — cảnh báo sai làm người dùng mất niềm tin, cảnh báo sót làm họ gặp nạn | Không bao giờ nói "an toàn", không nói "không có vật cản"; im lặng = "không có gì đáng nói", không phải "đường trống" |
| **Camera đơn không đo được mét** | Không cố trả về khoảng cách chính xác; trả về **dải** (rất gần / hai bước / phía xa) + độ tin cậy, đủ để câu nói ngắn và không tạo cảm giác an toàn giả |

### 1.3 Câu trả lời của hệ thống
"Mỗi ~0,5 s, camera gửi một khung hình về máy tính; YOLOv8n tìm vật, hình học một camera
 ước lượng dải khoảng cách, bộ máy cảnh báo quyết định **im lặng hay lên tiếng** và nói câu
 nào; app đọc câu đó bằng TTS kèm âm báo và rung."

---

## 2. Mục tiêu và tiêu chí đo

### 2.1 Chức năng
- F1. Phát hiện + phân loại vật cản từ 20 lớp có nguy cơ (người, xe, chó, cột, thùng, hàng rào…).
- F2. Ước lượng **dải** khoảng cách và **hướng** (trái / giữa / phải).
- F3. Cảnh báo bằng giọng nói tiếng Việt, câu ≤ 12 âm tiết.
- F4. Ba mức rủi ro (INFO / WARNING / CRITICAL) với âm báo và rung khác nhau.
- F5. Chống cảnh báo lặp: debounce theo từng đối tượng đang theo dõi + cooldown theo mức.
- F6. Người dùng chủ động hỏi "quanh tôi có gì?" (một câu mô tả).
- F7. Bật/tắt từng lớp vật, đổi ngôn ngữ, đổi độ nhạy, đổi lượng thông tin đọc.
- F8. Hiệu chuẩn tiêu cự camera để ước lượng khoảng cách đúng với máy đang dùng.
- F9. Toàn bộ thao tác chính dùng được **không cần nhìn** (TalkBack).

### 2.2 Phi chức năng (KPI đã cam kết)
| Mã | Chỉ tiêu | Ngưỡng | Đã đo |
|---|---|---|---|
| NF1 | Độ trễ suy luận / khung (CPU, imgsz 640, bật tracking) | p95 ≤ 200 ms | **p50 56,5 ms · p95 130 ms** (60 frame, i5/CPU, xem ADR-07) |
| NF2 | Thời gian round-trip app↔server | p95 ≤ 250 ms | **50–102 ms** (WiFi LAN, JPEG 69 KB → payload 93 KB) |
| NF3 | "Vật cản -> nghe thấy cảnh báo" | ≤ 1,5 s | ước 0,9–1,4 s (chưa đo trên máy thật) |
| NF4 | Mật độ cảnh báo khi đi bộ bình thường | ≤ 1 câu / 8 s | kiểm soát bởi `min_interval_ms` + cooldown |
| NF5 | Không gửi ảnh lên internet | 0 request ra ngoài | kiến trúc LAN-only, không telemetry |
| NF6 | Chạy liên tục | ≥ 45 phút không nóng treo | chưa đo (mục P1 trong PROGRESS) |

### 2.3 Phi-mục tiêu (cố ý loại khỏi MVP)
- ❌ Nhận dạng chữ/quang cảnh (OCR), đọc biển số, đọc biển báo giao thông.
- ❌ Phát hiện vật thấp < 20 cm (bậc thang, dây dưới chân) — cần camera góc chúc/touch, để cho phase 2.
- ❌ Chạy 100% on-device (TFLite/NPU) — phase 3.
- ❌ Điều hướng từng bước "rẽ trái 20 m" — cần bản đồ + LaMa/OSM.
- ❌ Đa người dùng, đăng nhập, cloud.

---

## 3. Kiến trúc

### 3.1 Sơ đồ
```
┌──────────────────── Điện thoại (Expo Go / RN) ────────────────────┐
│ Camera view  ──> frameSource ──> GuardController ──> GuardApi     │
│  (JPEG 640, q0.45)  base64       vòng lặp 0,5 s     fetch LAN     │
│                                     │                             │
│                     ┌───────────────┼───────────────┐             │
│                     ▼               ▼               ▼             │
│                 expo-speech      expo-av         expo-haptics     │
│                 (TTS hàng đợi)   (earcon)         (rung)          │
└─────────────────────────────────┬─────────────────────────────────┘
                              HTTP/JSON (LAN, không internet)
┌─────────────────────────────────▼─────────────────────────────────┐
│ FastAPI (uvicorn, threadpool)                                     │
│  /health /v1/catalog /v1/sessions* /v1/sessions/{id}/analyze      │
│  /v1/sessions/{id}/describe /mute /reset /v1/calibrate            │
│      │                                                            │
│      ▼                                                            │
│  Detector(YOLOv8n + tracking) → geometry → risk → AlertEngine     │
│      │                                     (debounce, hysteresis, │
│      │                                      ngân sách lời nói)    │
│      ▼                                                            │
│  phrasing (vi/en) → Alert[] → JSON                                │
│  SQLite: chỉ log số liệu, KHÔNG lưu ảnh                           │
└───────────────────────────────────────────────────────────────────┘
```

### 3.2 Vì sao đặt YOLO ở backend mà không chạy trên máy
| Tiêu chí | On-device (TFLite/CoreML) | Backend LAN (đã chọn) |
|---|---|---|
| Độ trễ | 80–250 ms, phụ thuộc máy | **50–100 ms**, máy tính ổn định |
| Chất lượng model | bị giảm (quantize) | giữ nguyên YOLOv8n FP32/FP16 |
| Pin/nhiệt điện thoại | nóng, tụt pin nhanh | điện thoại chỉ chụp + gửi |
| Cần build native | có (không chạy được Expo Go) | **không** — chạy ngay trong Expo Go |
| Phụ thuộc WiFi | không | **có** (rủi ro chính, xem §12) |

Quyết định này cho phép demo chạy bằng Expo Go — đúng ràng buộc "sinh viên, không App Store".

### 3.3 Phân công trách nhiệm
- **Server là bộ não nghiệp vụ**: quyết định *cảnh báo hay không*, *câu nào*. Toàn bộ
  debounce/cooldown/hysteresis nằm ở server để nhiều client cùng dùng một logic và để
  test được bằng đồng hồ giả.
- **App là thiết bị đầu cuối**: nhịp gửi ảnh, hàng đợi phátเสียง (vì TTS là tài nguyên
  cục bộ của máy), UI tiếp cận, cảm biến rung. App **không tự quyết định** có cảnh báo hay không.

---

## 4. Hợp đồng API

Base URL: `http://<IP_LAN>:8000`. Mọi payload JSON, ảnh JPEG mã base64 (app) hoặc multipart (script).

| Method | Đường dẫn | Ý nghĩa | Thân request | Phản hồi |
|---|---|---|---|---|
| GET | `/health` | sống/chết, model đã nạp chưa | – | `HealthResponse` |
| GET | `/v1/catalog` | danh mục lớp để dựng màn bật/tắt | – | `{classes[], default_enabled[]}` |
| POST | `/v1/sessions` | mở phiên (một điện thoại = một phiên) | `device_id, language, verbosity, sensitivity, camera?, frame_size?` | `session_id, settings, detector, min_interval_ms` |
| POST | `/v1/sessions/{sid}/analyze` | **đường nóng**: 1 khung hình → danh sách cảnh báo | `{image_b64, width?, height?, describe?, debug?}` | `AnalyzeResponse` |
| POST | `/v1/sessions/{sid}/describe` | "quanh tôi có gì?" — luôn trả câu mô tả | như trên | `AnalyzeResponse` |
| PATCH | `/v1/sessions/{sid}/settings` | đổi ngôn ngữ/độ nhạy/danh mục giữa phiên | `SettingsPatch` | `settings` |
| POST | `/v1/sessions/{sid}/mute` | im lặng có thời hạn (server vẫn tính) | `{duration_ms}` | ok |
| POST | `/v1/sessions/{sid}/reset` | sang khu vực mới: quên mọi theo dõi | – | ok |
| GET | `/v1/sessions/{sid}` | trạng thái phiên (debug) | – | `SessionStateResponse` |
| GET | `/v1/sessions/{sid}/events` | log cảnh báo đã lưu | `?limit` | `events[]` |
| DELETE | `/v1/sessions/{sid}` | đóng phiên | – | `stats` |
| POST | `/v1/calibrate?sid=` | hiệu chuẩn tiêu cự từ chiều cao người | `{distance_m, image_b64, class_key}` | `CalibrateResponse` |

`AnalyzeResponse.alerts[]` (mỗi phần tử app sẽ phát):
```json
{ "key": "trk-7", "kind": "alert|clear|summary|disclaimer",
  "text": "Cẩn thận. Người phía trước, cách hai bước.",
  "tier": "warning", "zone": "center", "band": "mid",
  "meters": 2.1, "risk": 0.63, "preempt": false, "t_ms": 1722508800123 }
```
`objects[]` cho overlay/thống kê: `key, coco_id, class_key, name, zone, band, tier, meters,
risk, conf, closing, overhead, age_s, box[x,y,w,h]` (box theo tỉ lệ 0..1).

Quy ước lỗi: `400` ảnh lỗi/thiếu, `404` phiên hết hạn (client **tự tạo phiên mới**),
`413` ảnh > `max_image_kb`, `429` quá `max_sessions`.

---

## 5. Pipeline thị giác & nghiệp vụ

### 5.1 Detector (`app/vision/detector.py` → `Detector`)
- Model: **YOLOv8n** (`yolov8n.pt`, ~6,3 MB, tự tải vào `backend/models/` lần đầu).
  Cấm `yolov8s` trở lên trong cấu hình chuẩn vì vượt NF1.
- `imgsz=640`, `conf=0.30` (sàn toàn cục), `iou=0.45`, device `auto` (CUDA nếu có).
- **Không hạ `imgsz` xuống 416 dù nhanh gấp 2 lần** (p50 29,7 ms) vì đo trên cùng ảnh thật
  cho thấy số vật phát hiện được giảm 6 → 4. Mất vật là lỗi an toàn, chậm 70 ms thì
  không; xem ADR-07.
- **Tracking**: dùng `model.track(persist=True)` để có `track_id` ổn định theo khung hình;
  `use_tracking=false` thì tự sinh id từ centroid (fallback cho debug).
- `StubDetector`: trả detection giả lập theo nhịp, để test luồng app/CI không cần torch.
  Chọn bằng `GUARD_DETECTOR=stub`.
- Ảnh vào: JPEG bytes → numpy (cv2), kiểm tra `max_image_kb`.
- Mọi lần suy luận được **nối tiếp bằng một lock** (Ultralytics không thread-safe). Khi hàng
  đợi dài, hệ thống thà bỏ khung hình (đếm `dropped_frames`) còn hơn trả lời chậm.

### 5.2 Danh mục lớp (`classes.py`)
80 lớp COCO được ánh xạ thành `ClassSpec`:

| Trường | Dùng để |
|---|---|
| `vi`, `en` | từ trong câu cảnh báo |
| `height_m` | chiều cao vật lý chuẩn → ước lượng khoảng cách |
| `danger` (0..1) | trọng số nguy hiểm trong điểm rủi ro |
| `min_conf` | ngưỡng tin cậy riêng từng lớp (xe 0.30, người 0.35, cọc 0.45…) |
| `group` | `dynamic` (16 lớp) / `static` (21 lớp) / `ignore` (43 lớp không cảnh báo) |
| `low_obstacle`, `overhead` | phân loại vật thấp / vật trên cao |
| `enabled` | 32 lớp bật mặc định |

Trích số lớp quan trọng: `person 1.75m d0.85`, `motorcycle 1.50m d0.90`, `bicycle 1.10m d0.75`,
`car 1.50m d0.80`, `bus 3.0m d0.85`, `truck 2.8m d0.85`, `dog 0.60m d0.60`,
`bench 0.80m d0.50`, `chair 0.90m d0.30`, `potted plant 0.80m d0.25`, `traffic light 3.0m d0.30`.

### 5.3 Hình học camera đơn (`geometry.py`)
Hai phương pháp hợp nhất, kết quả là **dải** chứ không phải mét tuyệt đối:

1. **Theo chiều cao bbox** (dùng cho mọi vật):
   \( d_{h} = \dfrac{f_y \cdot H_{vật}}{h_{px}} \) với \( f_y = \dfrac{(W/2)}{\tan(hfov/2)} \cdot aspect\_corr \)
2. **Chiếu xuống mặt đất** (chính xác hơn với vật thấp, cần `pitch`, `height_cam`):
   \( \alpha = \arctan\frac{y_{bottom}-c_y}{f_y} \), \( d_g = \dfrac{h_{cam}}{\tan(pitch + \alpha)} \)

Hợp nhất trong `estimate_distance()`:
- bỏ phương pháp `ground` khi `height_m > 1.7` (vật cao thì đáy bbox không đại diện cho khoảng cách);
- dùng cả hai khi được: `fused = 0.65·d_g + 0.35·d_h` cho vật thấp (`height_m ≤ 1.0`),
  `0.45·d_g + 0.55·d_h` cho vật cao hơn;
- độ tin cậy: **0.85** nếu hai phương pháp cho cùng một dải, **0.5** nếu khác dải — và khi
  mâu thuẫn thì **chọn dải gần hơn** (thiên về an toàn, thà báo sớm còn hơn báo muộn);
- mỗi phương pháp trả `None` nếu kết quả ngoài [0.05, 20] m; `ground` cũng trả `None` khi tia
  nhìn thấp hơn đường chân trời quá ít (góc ≤ 2°).

Hằng số: `BAND_NEAR_M=1.5`, `BAND_MID_M=3.0`, `BAND_FAR_M=6.0`, `MAX_RANGE_M=6.0`,
`MIN_BOX_H_RATIO=0.035` (bbox cao < 3,5% khung hình → không đủ tin cậy để ước lượng).
Kết quả cuối cùng được kẹp trong [0.2, 6.5] m; vượt `MAX_RANGE_M` thì gắn cờ `Band.IGNORE`.

Camera mặc định: `hfov=70°`, `pitch=15°`, `height=1.30 m` (ngang ngực), `f_px=null`
(tính từ hfov cho tới khi người dùng hiệu chuẩn §8.4).

`zone_of(box, img_w, danger)`: lấy centroid ngang `r = cx/img_w`.
Vật ít nguy hiểm chia 3 đều (LEFT < 1/3, RIGHT > 2/3). Vật có `danger ≥ 0.8` dùng
`[0.25, 0.75]` cho CENTER — tức là **rộng hơn**, vì một cái xe lệch 30° vẫn nằm trong
quỹ đạo đi và nói "bên trái" sẽ khiến người dùng né sai hướng.

`is_overhead(box, cam, img_h, margin=0.06)`: so đỉnh bbox với đường chân trời dự kiến
\( y_{hz} = c_y - f_y\tan(pitch) \); đỉnh cao hơn \(y_{hz} + 0{,}06\,H\) ⇒ "vật cản trên cao"
cần cảnh báo khác (né ngang người, không né sát đất).

### 5.4 Chấm điểm rủi ro (`risk.py`)
\[
R = 0{,}35\,danger + 0{,}25\,proximity + 0{,}20\,approach + 0{,}15\,center + 0{,}05\,persistence
\]
- `proximity`: NEAR=1.0, MID=0.6, FAR=0.25 (nội suy theo mét đã làm trơn).
- `approach`: tốc độ đóng khoảng cách chuẩn hoá theo `APPROACH_NORM=1.5 m/s`.
- `center`: 1.0 ở trục giữa, giảm dần ra biên theo `zone` + vị trí centroid.
- `persistence`: `min(1, age_s / 0.8)` — vật xuất hiện nhiều khung đáng tin hơn.

Ngưỡng mức: `CRITICAL ≥ 0.70`, `WARNING ≥ 0.45`, `INFO ≥ 0.25`, dưới là `NONE`.
**Ghi đè an toàn**: `TTC < 2.0 s` ⇒ ép `CRITICAL` bất kể R; `TTC < 1.5 s` ⇒ câu "Dừng lại".

### 5.5 Bộ máy cảnh báo (`alerting/engine.py`)
Trình tự xử lý một khung hình:

```
detection ─► TrackState (ESM làm trơn meters, cửa sổ tốc độ 900 ms)
        ─► RiskEngine → tier thô
        ─► hysteresis: chỉ hạ mức sau 3 khung liên tiếp thấp hơn (chống nhấp nháy)
        ─► debounce theo track (cần ≥2 khung thấy vật mới báo)
        ─► cooldown: INFO 8 s · WARNING 5 s · CRITICAL 2 s
        ─► ngân sách lời nói toàn cục: ≥1,5 s giữa 2 câu (min_interval_ms)
        ─► Alert (kèm preempt cho CRITICAL)
```
- `MISS_TOLERANCE_MS=700`: vật mất 0,7 s vẫn giữ state (YOLO rung nhịp không gây "hết cản trở").
- `PRUNE_MS=2500`: quá 2,5 s không thấy → xoá track, phát `kind="clear"` ("Đã qua.").
- `heartbeat`: nếu đang có vật theo dõi mà không phát câu nào > 8 s → trả `heartbeat=true`
  để app phát một tiếng "bíp" siêu nhỏ, báo "app còn sống" mà không nói lời nào.
- `describe=true`: bỏ mọi cooldown, trả một câu tóm tắt tối đa 3 vật (ưu tiên theo tier rồi khoảng cách).
- `disclaimer`: câu miễn trừ được phát đúng **một lần/phiên**, ưu tiên cao nhất ở khung đầu.

### 5.6 Ngôn ngữ cảnh báo (`alerting/phrasing.py`)
Cấu trúc cố định: `[mào đầu] [tên vật] [hướng] [, khoảng cách]`. Dấu chấm cuối câu là bắt buộc
(nó là chỗ TTS ngắt hơi) và có test bất biến cho chuyện này.

| Tier | Khuôn tiếng Việt | Ví dụ |
|---|---|---|
| CRITICAL | `Dừng lại. <vật> <hướng>, <dải>.`; nếu đang lao tới thì thay `<dải>` bằng `đang tới rất nhanh` | `Dừng lại. Xe máy phía trước, đang tới rất nhanh.` |
| WARNING | `Cẩn thận. <vật> <hướng>, <dải>.` | `Cẩn thận. Người phía trước, cách hai bước.` |
| INFO | `<Vật> <hướng>.` — **không đọc khoảng cách**, vì dải XA chưa đủ để hành động | `Ghế bên phải.` |
| CLEAR | `Đã qua.` (ngắn nhất có thể, 3 âm tiết) | `Đã qua.` |
| Disclaimer | `Ứng dụng chỉ hỗ trợ nhận biết, không đảm bảo an toàn. Gậy vẫn là công cụ chính.` | phát 1 lần/phiên |

Ngân sách: **≤ 12 âm tiết** tiếng Việt / ≤ 9 từ tiếng Anh (TTS đọc ~110–140 ms/âm tiết);
có test sinh câu dài nhất có thể để chứng minh vẫn trong ngân sách.
Cấm kỵ đã test: không câu nào được chứa từ gây cảm giác an toàn giả ("an toàn", "không nguy
hiểm", "đi được rồi"). Tiếng Anh: `Stop.` / `Careful.` / không mào đầu, hướng `on your left|right`,
`ahead`, dải `very close` / `two steps away` / `far ahead`.

Tiền tố ngữ cảnh: `overhead` ⇒ "vật cản trên cao, X"; `low` + dải NEAR ⇒ "vật thấp, X".
Truy vấn mô tả (`summarize` cho nút "quanh tôi có gì?") mở đầu bằng `Một/Hai/Ba vật cản:`,
tối đa 3 vật, không thấy gì thì nói `Không thấy vật cản.` chứ không nói "an toàn".

---

## 6. phía App Expo

### 6.1 Vòng lặp (`src/engine/guardController.ts`)
```
start(deviceId) → voice.probe() → earcons.load() → đọc hướng dẫn cầm máy
loop mỗi capturePeriodMs (mặc định 500 ms):
    if chưa có sid → connect(): /health (chờ ready) → POST /v1/sessions
    if đang có request chưa về → BỎ khung hình này (không xếp hàng)
    frame = getFrame()   // camera → JPEG base64
    res = POST /analyze
    dispatch(res.alerts, res.heartbeat, res.muted)
```
Bất biến:
1. **Không bao giờ hai request song song** — thà bỏ khung còn hiệu lực hơn là trễ 1 s.
2. **Mất kết nối phải được nói ra** (sau 3 lần lỗi: "Mất kết nối máy chủ. Cảnh báo đang ngừng
   hoạt động." + earcon `offline`), và nói lại khi khôi phục. Im lặng vì server chết nguy hiểm
   hơn một cảnh báo sai.
3. Mọi lời gọi âm thanh bọc `try` — âm thanh không được làm chết vòng lặp.
Backoff khi offline: 1 → 2 → 4 → 8 s.

### 6.2 Kênh âm thanh
- `voice` (expo-speech): hàng đợi ≤ 3 câu; CRITICAL `speakNow()` cắt ngang câu đang đọc;
  câu `clear`/`summary` chỉ đọc khi hàng đợi trống; nghỉ 350 ms giữa 2 câu;
  tốc độ đọc +0,18 khi CRITICAL. Không có TTS → giả lập thời gian đọc để hàng đợi không kẹt.
- `earcons` (expo-av): 8 file WAV (~83 KB, sinh bằng `backend/tools/gen_earcons.py`),
  một tiếng=INFO, hai tiếng=WARNING, ba tiếng chói=CRITICAL, trượt xuống=CLEAR,
  bíp 50 ms=heartbeat. Audio mode `DoNotMix` (Android) để cảnh báo chen được vào nhạc.
- `buzz` (expo-haptics): 1 nhịp nhẹ / 1 nhịp mạnh / 3 nhịp Error.

### 6.3 Giao diện tiếp cận
Nguyên tắc: tương phản ≥ 7:1, mọi phần tử chạm ≥ 64 dp, phân biệt mức bằng
**màu + ký tự + lời** (không chỉ màu), banner là `accessibilityLiveRegion="polite"`,
mọi control có `accessibilityLabel` + `accessibilityHint`.

5 màn hình (điều hướng bằng state, không dùng react-navigation — xem ADR-03):
`Consent` (miễn trừ, hiện 1 lần, tự đọc to) → `Home` (nút BẮT ĐẦU to + kiểm tra server +
chỉnh nhanh độ nhạy/lượng đọc) → `Guard` (banner + bản đồ 3 hướng + 6 nút: tạm dừng, dừng,
tắt tiếng 30 s, "quanh tôi có gì?", khu vực mới, về home) → `Settings` (máy chủ, âm thanh,
quét hình, nghiệp vụ, hiệu chuẩn, danh mục 32 lớp) → `Help` (cách cầm máy, bảng âm, giới hạn).

---

## 7. Yêu cầu phi chức năng đã cài đặt

| Hạng mục | Cách hiện thực |
|---|---|
| **Riêng tư** | Ảnh chỉ đi qua RAM rồi bỏ; SQLite chỉ ghi `sessions` + `events` (số liệu + câu đã đọc). Không lưu ảnh, không telemetry, không internet. |
| **Định tuyến** | Server bind `0.0.0.0`, app dùng IP LAN; không có TLS trong MVP (chỉ dùng trong mạng tin cậy) — ghi rõ ở §12. |
| **Tài nguyên** | `max_sessions=8`, `session_ttl_s=900`, `max_image_kb=400`, lock suy luận nối tiếp. |
| **Cấu hình** | 100% qua env `GUARD_*` / `backend/.env`, không sửa code. |
| **Quan trắc** | `/health` báo `ready`, `avg_infer_ms`, `sessions`; log uvicorn lọc đường `/analyze` (2–5 lần/giây). |
| **Khởi động** | Warm-up model ở lifespan startup + 1 khung hình mẫu để lần gửi đầu không chậm. |

---

## 8. Cài đặt & chạy

### 8.1 Backend
```powershell
cd backend
python -m pip install -r requirements.txt
Copy-Item .env.example .env
python run.py            # in ra IP LAN để điền vào app; --stub để test không cần YOLO
python -m pytest         # 108 test nhanh (không cần torch)
python -m pytest -m slow -o addopts=""   # 3 test YOLO thật
python tools\bench_latency.py            # đo p50/p95
python tools\demo_client.py              # e2e: mở phiên, gửi ảnh, in câu sẽ đọc
python tools\gen_earcons.py              # sinh mobile\assets\sounds\*.wav
```

### 8.2 App (Expo Go)
```powershell
cd mobile
npm install
npx expo start           # quét QR bằng app Expo Go trên Android
```
Điện thoại và máy tính **phải cùng WiFi**; vào Cài đặt → điền `http://<IP>:8000` mà console
`run.py` in ra → Kiểm tra máy chủ → BẮT ĐẦU BẢO VỆ.

```powershell
npx tsc --noEmit                     # kiểm tra kiểu
npx expo export --platform android    # kiểm tra bundle Metro
```

### 8.3 Kiểm thử
- **Đơn vị (không cần torch)**: `test_geometry.py` (dải/vật trên cao/tiêu cự), `test_risk.py`
  (trọng số, ngưỡng, ghi đè TTC), `test_phrasing.py` (định dạng câu, ngân sách âm tiết,
  cấm từ "an toàn"), `test_alert_engine.py` (debounce, cooldown, escalation, heartbeat,
  ngân sách lời nói) với đồng hồ giả.
- **Tích hợp**: `test_api.py` qua `TestClient` + `StubDetector` (toàn bộ route, lỗi, hết hạn phiên).
- **Thật**: `test_yolo_smoke.py` (`-m slow`) chạy `yolov8n.pt` trên ảnh tổng hợp, kiểm tra
  có detection + không crash tracking.

### 8.4 Hiệu chuẩn (nút trong Cài đặt)
Đứng cách một người thật đúng `distance_m` đã biết (1–6 m) → server giải
\( f_{px} = \dfrac{D \cdot h_{px}}{H_{person}} \) rồi gắn vào `camera.f_px` của phiên.
Sau hiệu chuẩn, ước lượng khoảng cách bám đúng máy đang dùng thay vì giả định hfov 70°.

---

## 9. Quyết định kỹ thuật (ADR rút gọn)

- **ADR-01 — YOLO ở server LAN, không on-device.** Đổi lấy độ trễ ổn định + chất lượng
  model + chạy được trong Expo Go; đánh đổi là phụ thuộc WiFi (§12).
- **ADR-02 — Toàn bộ logic quyết định cảnh báo ở server.** Một bộ test, nhiều client,
  chỉnh tham số không cần build lại app. App chỉ quyết định *phát âm lúc nào*.
- **ADR-03 — Không dùng react-navigation.** Luồng 5 màn hình, router chỉ thêm vấn đề
  focus-order cho TalkBack. Điều hướng bằng state trong `App.tsx`.
- **ADR-04 — Earcon sinh bằng Python stdlib (`wave`)** thay vì tải pack âm thanh: 83 KB,
  tái lập được, không phụ thuộc bản quyền.
- **ADR-05 — Không dùng TLS trong MVP.** Chỉ chạy trong mạng WiFi nội bộ của trình diễn/đề
  tài; triển khai thật cần mTLS + pairing QR (phase 3).
- **ADR-06 — Khoảng cách là dải, không phải mét.** Nói sai số mét còn tệ hơn nói dải đúng.
- **ADR-07 — Ưu tiên recall hơn độ trễ trong ngân sách 500 ms.** Nhịp gửi ảnh 500 ms nên
  suy luận 130 ms vẫn dư. Đo `imgsz` 640 vs 416 trên cùng khung hình: 416 nhanh hơn 1,9×
  (p50 29,7 ms) nhưng giảm số vật từ 6 xuống 4 ⇒ giữ 640, và nới ngưỡng NF1 cho CPU lên
  200 ms thay vì vi phạm chỉ tiêu để rồi đánh đổi bằng chất lượng phát hiện.

---

## 10. Rủi ro & giới hạn đã biết

| Rủi ro | Xác suất | Ảnh hưởng | Giảm thiểu |
|---|---|---|---|
| Mất WiFi = mất cảnh báo | Cao | Người dùng tưởng đường trống | nói to khi mất kết nối + earcon riêng + backoff; phase 3 có fallback on-device |
| Quá tải cảnh báo ở nơi đông | Cao | người dùng tắt app | độ nhạy/verbosity, cooldown, `min_interval_ms`, tắt bớt lớp trong Cài đặt |
| Ban đêm/ngược sáng | Cao | không phát hiện | ghi rõ trong Help; phase 2 thêm flash/IR |
| Kính trong, vật < 20 cm | Cao | bỏ sót | phi-mục tiêu MVP, nói thẳng trong Help + Consent |
| Điện thoại nóng/tụt pin | Trung bình | sập app giữ máy | nhịp 500 ms, JPEG 45%, ảnh 640 px; chưa đo NF6 (P1) |
| TalkBack đọc trùng với TTS app | Trung bình | loạn âm | `liveRegion=polite`, label ngắn hơn câu TTS |
| Ảnh cá nhân đi qua LAN | Thấp | riêng tư | không lưu ảnh, không ghi đĩa, HTTP chỉ trong LAN |

---

## 11. Lộ trình

| Phase | Nội dung | Status |
|---|---|---|
| **P0 – MVP** | Backend + app Expo, 20 lớp, 3 mức cảnh báo, tiếng Việt | ✅ code xong + e2e trên server thật |
| **P1 – Dò thực địa** | NF3/NF6 trên 5 máy Android, tuning ngưỡng, chỉnh ngân sách lời nói | ⏳ tiếp theo — cần anh cắm điện thoại thật |
| **P2 – Mở rộng nhận biết** | OCR biển báo, vật thấp (camera chúc/độ sâu), gậy thông minh qua BLE | 📋 |
| **P3 – Độc lập thiết bị** | YOLOv8n → TFLite/CoreML on-device + LAN làm fallback, TLS + pairing | 📋 |
| **P4 – Sản phẩm** | Tài khoản, cấu hình theo ngữ cảnh (nhà/đường/chợ), đánh giá lâm sàng với người khiếm thị thật | 📋 |

---

## 12. Tham chiếu nhanh vào code

| Khái niệm | File |
|---|---|
| Danh mục lớp + dải khoảng cách | `backend/app/vision/classes.py` |
| Ước lượng khoảng cách, zone, overhead | `backend/app/vision/geometry.py` |
| Trọng số rủi ro, ngưỡng tier, TTC | `backend/app/vision/risk.py` |
| YOLO + tracking, stub | `backend/app/vision/detector.py` |
| Debounce/hysteresis/heartbeat | `backend/app/alerting/engine.py` |
| Câu cảnh báo vi/en | `backend/app/alerting/phrasing.py` |
| Session, cooldown, verbosity | `backend/app/session/models.py` |
| Route API | `backend/app/api/v1.py` |
| Vòng lặp phía app | `mobile/src/engine/guardController.ts` |
| Nguồn khung hình camera | `mobile/src/engine/frameSource.ts` |
| Hàng đợi TTS | `mobile/src/services/speech.ts` |
| Earcon | `mobile/src/services/earcon.ts`, `backend/tools/gen_earcons.py` |
| Màn hình bảo vệ | `mobile/src/screens/GuardScreen.tsx` |
