# 🛡️ ObjectGuard

**Ứng dụng di động cảnh báo vật cản bằng giọng nói cho người khiếm thị**
YOLOv8 phát hiện đối tượng · FastAPI suy luận trên máy tính · Expo Go đọc cảnh báo.

| | |
|---|---|
| Đề bài | App hỗ trợ cảnh báo cho người khiếm thị (YOLO + Text-to-Speech) |
| Stack | Expo SDK 51 (React Native/TypeScript) · Python FastAPI · Ultralytics YOLOv8n |
| Tài liệu | [đặc tả kỹ thuật](docs/SPEC.md) · [tiến độ](docs/PROGRESS.md) |
| Trạng thái | MVP code xong — 111 test xanh — chờ đo trên điện thoại thật |

> ⚠️ **Ứng dụng chỉ hỗ trợ nhận biết, KHÔNG đảm bảo an toàn.** Gậy trắng vẫn là công cụ chính.
> App im lặng **không có nghĩa** đường trống.

---

## Chạy trong 3 phút

Cần: Python 3.11+, Node 18+, một điện thoại Android có app **Expo Go**, và **cùng một mạng WiFi**.

**Cửa sổ 1 — máy chủ suy luận (chạy trên laptop):**
```powershell
cd backend
python -m pip install -r requirements.txt
python run.py
```
Lần đầu tự tải `yolov8n.pt` (~6 MB). Console sẽ in ra địa chỉ cần dùng:
```
==== ObjectGuard API ===============================
  Docs   : http://127.0.0.1:8000/docs
  Health : http://127.0.0.1:8000/health
  Điền vào app (Cài đặt -> Máy chủ), điện thoại phải cùng WiFi:
    http://192.168.1.23:8000
  Lưu ý: Expo Go trên Android KHÔNG gọi được localhost của PC.
====================================================
```

**Cửa sổ 2 — app trên điện thoại:**
```powershell
cd mobile
npm install
npx expo start
```
Quét QR bằng Expo Go → trong app vào **Cài đặt → Máy chủ**, dán `http://192.168.1.23:8000`
→ **Lưu địa chỉ** → **Kiểm tra máy chủ** (app đọc to kết quả) → về **Home** → **BẮT ĐẦU BẢO VỆ**.

Cầm máy ngang ngực, camera hướng về phía trước. Đứng cách một người ~2 m, app sẽ đọc:

> 🔊 *"Cẩn thận. Người phía trước, cách hai bước."*

Không có điện thoại? Chạy `python tools\demo_client.py` để xem toàn bộ luồng cảnh báo trên máy tính — xem mục **Kiểm chứng nhanh**.

---

## Nó hoạt động thế nào

```
Điện thoại (Expo Go)                      Máy tính (FastAPI)
Camera ──JPEG 640px──▶ HTTP/LAN ──▶ YOLOv8n + tracking
   ▲                                        │  ước lượng khoảng cách (hình học 1 camera)
   │  câu nói ≤12 âm tiết                   │  chấm điểm rủi ro → INFO / WARNING / CRITICAL
   └── expo-speech ◀── AlertEngine ◀────────┘  (debounce, cooldown, ngân sách lời nói)
       + earcon + rung
```

**Server là bộ não** — quyết định *im lặng hay lên tiếng* và nói câu nào.
**App là thiết bị đầu cuối** — nhịp gửi ảnh 500 ms, hàng đợi đọc, UI cho người không nhìn.

Ba ràng buộc định hình toàn bộ thiết kế (chi tiết trong [SPEC §1.2](docs/SPEC.md)):
1. Tai người nghe **một câu một lúc** → phải chọn lọc, có cooldown, không "thấy gì đọc nấy".
2. **Cảnh báo sai/sót phí tổn lớn** → không bao giờ nói "an toàn"; khoảng cách là *dải*, không phải mét.
3. **Camera đơn không đo được mét** → hợp nhất hai ước lượng (chiều cao bbox + chiếu mặt đất),
   khi mâu thuẫn thì chọn dải **gần hơn** — thà báo sớm còn hơn báo muộn.

---

## Kiểm chứng nhanh trên máy anh

```powershell
# Test tự động
cd backend; python -m pytest                        # 108 test nhanh, ~2 s, không cần torch
cd backend; python -m pytest -m slow -o addopts=""  # 3 test chạy YOLO thật

# End-to-end (cần `python run.py` chạy ở cửa sổ khác)
cd backend; python tools\demo_client.py             # mở phiên, gửi ảnh, in câu sẽ đọc

# Đo độ trễ
cd backend; python tools\bench_latency.py --frames 60

# Kiểm tra app
cd mobile;  npx tsc --noEmit
```

Số đã đo trên máy này (CPU): **p50 56,5 ms / p95 130 ms** mỗi khung, round-trip **50–102 ms**.

---

## Tính năng

- **20+ lớp có nguy cơ** (người, xe máy, ô tô, xe đạp, chó, cột, ghế, hàng rào, cây chậu…),
  80 lớp COCO ánh xạ sang tên tiếng Việt + chiều cao vật lý + trọng số nguy hiểm + ngưỡng tin cậy riêng.
- **3 mức cảnh báo** — INFO / WARNING / CRITICAL — mỗi mức có câu, âm báo (earcon) và rung khác nhau.
- **Chống báo lặp**: debounce theo từng vật đang theo dõi, cooldown theo mức, nghỉ ≥1,5 s giữa hai câu.
- **Nút "Quanh tôi có gì?"** — hỏi chủ động, luôn trả một câu tóm tắt tối đa 3 vật.
- **Hiệu chuẩn tiêu cự** bằng cách đứng cách một người thật đúng khoảng cách đã biết.
- **Giao diện tiếp cận**: nút ≥64 dp, tương phản ≥7:1, phân biệt mức bằng *màu + ký tự + lời*,
  TalkBack-friendly, điều khiển được hoàn toàn bằng giọng đọc.
- **Riêng tư**: ảnh chỉ đi qua RAM rồi bỏ; SQLite chỉ ghi số liệu thống kê; không internet, không telemetry.
- Bật/tắt từng lớp vật, đổi ngôn ngữ vi/en, đổi độ nhạy và lượng thông tin đọc.

---

## Cấu trúc thư mục

```
backend/            Python FastAPI — bộ não
  app/vision/       classes · geometry · risk · detector   (nhìn + đo + chấm rủi ro)
  app/alerting/     engine · phrasing                      (chọn câu, chống lặp)
  app/session/      settings, cooldown, phiên
  app/api/v1.py     12 route
  tools/            bench_latency · demo_client · gen_earcons
  tests/            111 test
mobile/             Expo Go — thiết bị đầu cuối
  src/engine/       guardController (vòng lặp 500 ms) · frameSource (camera)
  src/services/     api · speech (hàng đợi TTS) · earcon · haptics · storage
  src/screens/      Consent · Home · Guard · Settings · Help
  assets/sounds/    8 WAV sinh bằng Python stdlib
docs/               SPEC.md · PROGRESS.md · demo_output.txt
```

---

## Tùy chọn khi chạy

Tạo `backend/.env` từ `backend/.env.example` (mọi thứ đều có mặc định hợp lý). Hay dùng:

| Biến | Mặc định | Ý nghĩa |
|---|---|---|
| `GUARD_DETECTOR` | `auto` | `stub` = chạy không cần YOLO (test luồng app, CI) |
| `GUARD_IMGSZ` | `640` | 416 nhanh gấp 2 nhưng **mất ~1/3 số vật** — xem ADR-07 |
| `GUARD_DEVICE` | `auto` | `cuda` nếu máy có GPU |
| `GUARD_MIN_INTERVAL_MS` | `1500` | ngân sách lời nói: số ms tối thiểu giữa 2 câu |
| `GUARD_MAX_SESSIONS` | `8` | số điện thoại kết nối cùng lúc |

```powershell
cd backend; python run.py --stub    # server giả lập: app vẫn chạy trọn luồng, không cần YOLO
```

---

## Giới hạn đã biết (nói thẳng)

- **Mất WiFi = mất cảnh báo.** App có đọc to khi rớt mạng, nhưng khoảng trống đó vẫn nguy hiểm.
- Kém hiệu quả ban đêm / ngược sáng / kính trong suốt.
- Không phát hiện vật thấp < 20 cm (bậc thang, dây dưới chân) — phase 2.
- Chưa nhận dạng chữ / biển báo giao thông — phase 2.
- **Chưa đo trên điện thoại thật** — xem [PROGRESS §3](docs/PROGRESS.md).

---

## Lộ trình

| Phase | Nội dung |
|---|---|
| **P0** | ✅ MVP: YOLO server-LAN + app Expo Go, tiếng Việt, 3 mức cảnh báo |
| **P1** | ⏳ Dò thực địa: độ trễ cảm nhận, nhiệt/pin 45 phút, tinh chỉnh ngưỡng |
| **P2** | OCR biển báo, vật thấp, gậy thông minh qua BLE |
| **P3** | YOLO on-device (TFLite/CoreML), TLS + pairing |
| **P4** | Đánh giá lâm sàng với người khiếm thị thật |
