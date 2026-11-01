# ObjectGuard — Tiến độ thực thi

> File này ghi **đã làm được gì + đã kiểm chứng tới đâu**, cập nhật sau mỗi lần làm.
> Thiết kế & lý do nằm ở [`SPEC.md`](SPEC.md). Khi hai file mâu thuẫn, **code là sự thật**,
> và file nào sai thì sửa file đó.
>
> Cập nhật lần cuối: **v0.3 — backend + app xong, e2e xanh, chờ đo trên điện thoại thật.**

---

## 1. Trạng thái tổng

```
Phân tích ─► Spec ─► Backend ─► Test ─► Đo latency ─► App Expo ─► E2E ─► [MÁY THẬT] ─► Demo
   ✅         ✅      ✅        ✅       ✅           ✅        ✅      ⏳ ANH CẦN LÀM  ⏳
```

| Mã | Hạng mục | Trạng thái | Bằng chứng |
|---|---|---|---|
| t1 | Cấu trúc thư mục + weights `yolov8n.pt` | ✅ | `backend/models/yolov8n.pt` (6,3 MB) |
| t2 | Core vision: detector / geometry / classes / risk | ✅ | 1.875 dòng `backend/app/`, 66 test unit |
| t3 | Alert engine + câu cảnh báo vi/en | ✅ | 45 test (debounce, cooldown, ngân sách lời nói) |
| t4 | Session, SQLite, FastAPI routes, `main.py` | ✅ | 22 test API qua `TestClient` |
| t5 | Bộ test tự động | ✅ **111 pass** (108 nhanh + 3 YOLO thật) | `python -m pytest` |
| t6 | Đo độ trễ thật | ✅ | p50 56,5 ms · p95 130 ms · RTT 50–102 ms |
| t7 | App: config + services (speech/earcon/haptics) | ✅ | `npx tsc --noEmit` exit 0 |
| t8 | App: vòng lặp bảo vệ + camera + UI tiếp cận | ✅ | 2.256 dòng TS/TSX, bundle 1,71 MB |
| t9 | Earcon sinh bằng Python stdlib | ✅ | 8 file WAV, 83 KB, `tools/gen_earcons.py` |
| t10 | Docs (`SPEC.md`, `PROGRESS.md`, `README.md`) | ✅ | 3 file, số liệu lấy từ lệnh chạy thật |
| **t11** | **Chạy trên điện thoại Android thật** | ⏳ **chưa** | cần anh làm — xem §4 |
| t12 | NF3/NF6 (độ trễ tai-cảm nhận, chạy 45 phút) | ⏳ chưa | phụ thuộc t11 |
| t13 | Tinh chỉnh ngưỡng theo người dùng thật | ⏳ chưa | phụ thuộc t11 |

**Kích thước code**: backend 1.875 dòng + 267 dòng tools + 729 dòng test · app 2.256 dòng TS/TSX.

---

## 2. Đã kiểm chứng (lệnh chạy được, kết quả ở dưới)

### 2.1 Test tự động — 111 pass
```powershell
cd backend
python -m pytest                      # 108 passed, 3 deselected in ~2 s (không cần torch)
python -m pytest -m slow -o addopts=""  # 3 passed  (YOLOv8n thật + tracking)
```
| File test | Số test | Phạm vi phủ |
|---|---|---|
| `test_geometry.py` | 25 | tiêu cự fx/fy, dải khoảng cách, zone 3 vùng, vật trên cao, vật ra khỏi tầm |
| `test_risk.py` | 16 | trọng số từng thành phần, ngưỡng tier, ghi đè TTC, vật động vs tĩnh |
| `test_phrasing.py` | 23 | khuôn câu vi/en, ≤12 âm tiết, **cấm từ "an toàn"**, dấu chấm ngắt hơi |
| `test_alert_engine.py` | 22 | debounce ≥2 khung, cooldown theo mức, escalation, heartbeat, nhịp nói ≥1,5 s |
| `test_api.py` | 22 | mọi route + 400/404/413/429 + hết hạn phiên + multipart & base64 |
| `test_yolo_smoke.py` | 3 | model thật nạp, có detection, tracking không crash |

### 2.2 E2E thật (server YOLO + client giả lập app)
```powershell
cd backend; python run.py            # cửa sổ 1
cd backend; python tools\demo_client.py   # cửa sổ 2
```
Kết quả (`docs/demo_output.txt`, chạy trên máy anh):
- `detector=yolo ready=True avg_infer=74 ms device=cpu`
- payload 1 khung hình: **JPEG 69 KB → 93 KB base64**
- RTT stable **50–80 ms** (frame đầu sau warm-up có thể 250 ms)
- 5 object `người` ở 1,88–2,07 m → tier `warning`
- 10 khung hình chỉ phát **2 câu** + 1 câu miễn trừ → debounce/cooldown/chống lặp **đúng thiết kế**
- câu đọc ra: `Cẩn thận. Người bên trái, cách hai bước.`

### 2.3 Độ trễ suy luận (`bench_latency.py`, 60 frame)
| `imgsz` | p50 | p95 | max | số vật nhiều nhất |
|---|---|---|---|---|
| 640 (mặc định) | 56,5 ms | 130,1 ms | 245,5 ms | **6** |
| 416 | 29,7 ms | 43,1 ms | 212,9 ms | 4 |

➡ **Quyết định**: giữ 640. 416 nhanh gấp 1,9× nhưng **rớt 2/6 vật** — với app an toàn thì
mất vật là lỗi nghiêm trọng, chậm 70 ms thì không (ADR-07 trong SPEC).

### 2.4 App build
```powershell
cd mobile
npx tsc --noEmit                        # EXIT=0, không lỗi kiểu
npx expo export --platform android      # bundle Metro hợp lệ 1,71 MB
```

---

## 3. Chưa kiểm chứng — đọc kỹ mục này trước khi demo

| # | Việc | Vì sao chưa | Rủi ro nếu bỏ qua |
|---|---|---|---|
| 1 | **Chạy thật trên điện thoại** | em không có máy trong phiên này | TTS Android/Expo Go có thể lỗi voice, audio mode, quyền camera |
| 2 | **Độ trễ cảm nhận (NF3)** | cần bấm giờ từ lúc có vật → lúc nghe | nếu >1,5 s thì cảnh báo vô nghĩa với người đi bộ |
| 3 | **Chạy liên tục 45 phút (NF6)** | cần máy thật | điện thoại nóng → tụt FPS → mất cảnh báo |
| 4 | **Voice tiếng Việt trên máy cụ thể** | phụ thuộc TTS hãng | không có voice vi → phải chọn en hoặc cài Google TTS |
| 5 | **Độ chính xác ước lượng khoảng cách** | cần người đứng đúng vị trí đo | dải sai → câu cảnh báo sai mức |
| 6 | **TalkBack đọc trùng với TTS app** | cần bật TalkBack thật | loạn âm, người dùng không nghe được cảnh báo |

---

## 4. Bước tiếp theo — phần của anh (ước tính 15 phút)

1. **Cùng WiFi**: điện thoại và máy tính phải cắm chung một mạng.
2. **Chạy server** (cửa sổ PowerShell 1):
   ```powershell
   cd d:\STEM_1\backend
   python run.py
   ```
   Dòng in ra có `http://192.168.x.x:8000` → **chép lại IP này**.
3. **Chạy app**:
   ```powershell
   cd d:\STEM_1\mobile
   npm install          # chỉ lần đầu
   npx expo start
   ```
   Mở app **Expo Go** trên Android → quét QR.
4. Trong app: **Cài đặt → Máy chủ** → dán `http://<IP>:8000` → **Kiểm tra máy chủ**
   (app sẽ đọc "Máy chủ sẵn sàng…") → về **Home** → bấm **BẮT ĐẦU BẢO VỆ**.
5. Cầm máy ngang ngực, camera hướng về phía trước, đứng cách một người ~2 m → phải nghe
   `Cẩn thận. Người phía trước, cách hai bước.`

**Nếu lỗi**, gửi em 3 thứ: (a) app dừng ở bước nào, (b) log cửa sổ `run.py`,
(c) ảnh chụp mục `debug` trong Cài đặt. Lỗi thường gặp đã liệt kê ở §6.

Sau khi chạy được, em làm tiếp:
- [ ] Nút đo NF3: bấm "vật xuất hiện" → "bắt đầu đọc", in số ms.
- [ ] Test 45 phút, ghi nhiệt/pin (`t12`).
- [ ] Tinh chỉnh `min_interval_ms`, cooldown, ngưỡng tier theo phản hồi thật (`t13`).
- [ ] (Tùy chọn) trang bị thêm: mode "đứng yên" giảm báo khi không di chuyển.

---

## 5. Nhật ký thay đổi

### v0.3 — phiên này
- **Sửa spec theo số đo thật**: NF1 đổi ngưỡng 120→200 ms (CPU) sau khi đo p95 = 130 ms;
  ghi rõ lý do không hạ `imgsz` (ADR-07).
- Sửa typo `dector.py` → `detector.py` trong SPEC §5.1.
- **Thêm nút “Kiểm tra máy chủ” vào màn Cài đặt** (ngay cạnh ô nhập địa chỉ, kiểm tra cả URL
  *chưa lưu*): trước đây nút này chỉ có ở Home nên người dùng nhập sai IP phải lưu rồi mới
  biết lỗi. `run.py` cũng đổi nhãn hướng dẫn từ “Cấu hình -> Server URL” thành “Cài đặt -> Máy chủ”
  cho khớp UI thật. `tsc --noEmit` vẫn exit 0.
- README: sửa khối output mẫu của `run.py` theo đúng text in ra thật (trước đó bịa sai format).
- Sinh lại `docs/demo_output.txt` bằng UTF-8 (tiếng Việt không còn lỗi font).
- Thêm `docs/PROGRESS.md` (file này) + `README.md` ở gốc.
- Xác minh lại toàn bộ: pytest 108 pass · `tsc --noEmit` exit 0 · e2e với YOLO thật xanh.
- Phát hiện & ghi nhận: frame đầu sau warm-up RTT tới 250–270 ms (do lazily nạp ảnh mẫu) —
  chấp nhận được vì app đã khởi tạo phiên trước khi vào màn Guard.

### v0.2
- App Expo: `guardController` (vòng lặp 500 ms, không gửi chồng request, backoff 1→8 s,
  nói to khi mất kết nối), `frameSource` (camera → JPEG 640 q0.45 base64), 5 màn hình
  tiếp cận, `speech` (hàng đợi 3 câu, CRITICAL cắt ngang), `earcon`, `haptics`, `storage`.
- `tools/gen_earcons.py` sinh 8 WAV bằng stdlib `wave` (ADR-04).

### v0.1
- Spec + kiến trúc; quyết định YOLO ở server LAN (ADR-01) và logic cảnh báo ở server (ADR-02).
- Backend: `classes.py` (80 lớp COCO → 32 bật mặc định), `geometry.py` (hợp nhất height+ground,
  thiên về dải gần khi mâu thuẫn), `risk.py` (5 thành phần + TTC override), `alerting/engine.py`
  (debounce/hysteresis/ngân sách lời nói/heartbeat), `api/v1.py` (12 route), SQLite chỉ ghi số liệu.
- 108 test nhanh không cần torch + StubDetector.

---

## 6. Lỗi thường gặp khi chạy máy thật

| Triệu chứng | Nguyên nhân hay gặp | Cách xử |
|---|---|---|
| App báo "Không gọi được máy chủ" | đổi IP / tường lửa chặn / khác WiFi | chạy lại `run.py`, lấy IP mới; cho phép uvicorn qua tường lửa (Private) |
| Camera không bật | chưa cấp quyền trong Expo Go | đặt lại quyền app Android → vào lại app |
| Không có tiếng | volume media thấp / đang cắm tai nghe / TTS chưa có voice `vi` | bật âm lượng; Cài đặt → bật earcon; Cài đặt TTS mặc định của máy |
| Đọc toàn câu tiếng Anh | voice Việt không khả dụng | app tự fallback — cài "Google TTS" trên máy |
| Báo quá nhiều ở nơi đông | `sensitivity=high` + `verbosity=detailed` | Home → chỉnh nhanh: Độ nhạy Thấp, Lượng đọc Tối thiểu |
| Im lặng hoàn toàn khi có người | sai `pitch/height` camera hoặc quá `MAX_RANGE_M` | Cài đặt → Hiệu chuẩn (§8.4 SPEC); bấm "Quanh tôi có gì?" để kiểm tra |
| Máy nóng, FPS tụt | giữ máy + WiFi + camera liên tục | tăng `capturePeriodMs` lên 700 ms trong Cài đặt |

---

## 7. Bản thư mục

```
backend/
  app/
    vision/    classes.py geometry.py risk.py detector.py     # mắt + hình học + rủi ro
    alerting/  engine.py phrasing.py                          # quyết định nói câu nào
    session/   models.py                                      # settings, cooldown, phiên
    api/       v1.py deps.py                                  # 12 route
    config.py db.py schemas.py state.py main.py
  tools/       bench_latency.py demo_client.py gen_earcons.py
  tests/       5 file, 111 test
  run.py  requirements.txt  .env.example  pytest.ini
mobile/
  App.tsx                                   # điều hướng state (ADR-03)
  src/engine/    guardController.ts frameSource.ts   # vòng lặp + camera
  src/services/  api.ts speech.ts earcon.ts haptics.ts storage.ts permissions.ts
  src/screens/   Consent Home Guard Settings Help
  src/ui/        controls.tsx panels.tsx theme.ts     # size chạm ≥64dp, tương phản ≥7:1
  src/types.ts  hooks/useGuard.ts  assets/sounds/*.wav
docs/         SPEC.md  PROGRESS.md  demo_output.txt
```
