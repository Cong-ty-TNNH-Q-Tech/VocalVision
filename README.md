# 🛡️ VocalVision

**Ứng dụng điện thoại cảnh báo vật cản bằng giọng nói cho người khiếm thị — chạy hoàn toàn trên máy.**
YOLOv8 nhìn chướng ngại vật · Piper đọc cảnh báo tiếng Việt · **không backend, không internet, không tài khoản.**

| | |
|---|---|
| Đề bài | App hỗ trợ cảnh báo cho người khiếm thị (YOLO + Text-to-Speech) |
| Stack | Flutter 3.38 (Dart) · ONNX Runtime qua `flutter_onnxruntime` · `sherpa_onnx` + giọng Piper `vi_VN-vais1000-medium` |
| Kiến trúc | Mọi thứ nhúng trong app: 2 model AI + toàn bộ thuật toán chạy trên thiết bị (ADR-08) |
| Tài liệu | [đặc tả kỹ thuật](docs/SPEC.md) · [tiến độ](docs/PROGRESS.md) · [hướng dẫn cài APK](docs/RELEASE_ANDROID.md) |
| Trạng thái | Build chạy được trên Windows desktop + APK release từ GitHub Actions · 17 test xanh · **chưa đo trên điện thoại thật** |

> ⚠️ **Ứng dụng chỉ hỗ trợ nhận biết, KHÔNG đảm bảo an toàn.** Gậy trắng vẫn là công cụ chính.
> App im lặng **không có nghĩa** đường trống.

---

## Chạy trong 3 phút

Cần: Flutter 3.38 (đã có ở `D:\flutter`), Windows có Visual Studio Build Tools **hoặc** Android SDK + JDK 17.

```powershell
cd app
flutter pub get
flutter run -d windows      # bản desktop: không có camera nên app dùng ảnh mẫu
```

Desktop không có plugin camera, nên mặc định app chạy **chế độ phát lại** (2 ảnh mẫu
`bus.jpg`, `zidane.jpg`) — vẫn đi qua đúng pipeline thuật toán: tensor → YOLO → chấm rủi ro
→ AlertEngine → Piper → loa. Trên điện thoại thì camera thật được dùng tự động.

```powershell
flutter run -d android                  # cắm điện thoại qua USB
flutter build apk --release --split-per-abi
```

Muốn có APK mà máy chưa có JDK 17 + Android cmdline-tools: push tag `v*` lên GitHub,
Actions build và đính vào Release (xem `.github/workflows/android-apk.yml`).

---

## Luồng xử lý (tất cả trong một tiến trình trên máy)

```
Camera/CameraX ──YUV──▶ isolate tiền xử lý ──▶ tensor 1x3x640x640 (letterbox)
                                                      │ ONNX Runtime CPU, 8,4 triệu tham số
                                                      ▼
                       geometry (dải khoảng cách + vùng trái/giữa/phải)
                                                      │ risk 5 thành phần + TTC
                                                      ▼
AlertEngine (debounce · cooldown 8/5/2 s · ngân sách 1,5 s giữa 2 câu · CRITICAL chen ngang)
                                                      │ câu ≤12 âm tiết, thang rút thông tin
                                                      ▼
   Piper VITS (sherpa-onnx, espeak-ng phonemize) ──▶ PCM 22,05 kHz ──▶ loa + rung
```

Không có một dòng network nào ở runtime. Ảnh không rời khỏi RAM của app.

Ba ràng buộc định hình toàn bộ thiết kế (chi tiết trong [SPEC §1.2](docs/SPEC.md)):
1. Tai người nghe **một câu một lúc** → phải chọn lọc, có cooldown, không "thấy gì đọc nấy".
2. **Cảnh báo sai/sót phí tổn lớn** → không bao giờ nói "an toàn"; khoảng cách là *dải*, không phải mét.
3. **Camera đơn không đo được mét** → hợp nhất hai ước lượng (chiều cao bbox + chiếu mặt đất),
   khi mâu thuẫn thì chọn dải **gần hơn** — thà báo sớm còn hơn báo muộn.

---

## Kiểm chứng trên máy này

```powershell
cd app
flutter analyze --no-pub    # No issues found!
flutter test                # 17 test: 12 thuật toán + 5 UI, ~2 s
flutter build windows --debug
flutter run -d windows --dart-define=SELFTEST=true --dart-define=QUIET=true   # tự kiểm end-to-end, in PASS/FAIL từng bước (QUIET: không phát ra loa)
```

`flutter test` replay **fixture của oracle Python** (`app/test/fixtures/`): 81 lớp vật,
1200 ca geometry, 1200 ca risk, **10 584 câu nói**, 8 kịch bản quay camera — Dart phải khớp
từng con số và từng chuỗi. Oracle đã được gỡ khỏi cây làm việc khi chuyển sang Flutter;
toàn bộ mã Python vẫn nằm trong lịch sử git dưới tag `oracle-last`.

Số đã đo trên Windows (CPU, ảnh mẫu 640×640): suy luận ~110–190 ms/khung, Piper TTS
RTF 0,12–0,17 (câu 2 s audio tổng hợp trong ~250 ms).

---

## Cấu trúc thư mục

```
app/                    toàn bộ ứng dụng Flutter
  lib/engine/           class_spec · geometry · risk · alert_engine · phrasing · settings
                        (thuật toán, thuần Dart, không phụ thuộc Flutter)
  lib/vision/           detector (ONNX) · postprocess (decode+NMS) · preprocess · frame_source
  lib/tts/              speech_service · speech_worker (isolate sherpa) · tts_assets · wav
  lib/app/              guard_controller (điều phối) · settings_store · self_check
  lib/ui/               screens (consent/home/help) · guard_screen · settings_screen · kit · copy
  assets/models/        yolov8n.onnx (12 MB)
  assets/tts/           vi_VN-vais1000-medium.onnx (60 MB) + espeak-ng-data (bản cắt cho tiếng Việt)
  assets/samples/       ảnh mẫu cho chế độ phát lại
  tool/stage_app_assets.py  sinh/ vá metadata asset (chỉ cần khi đổi model)
docs/                   SPEC.md · PROGRESS.md · RELEASE_ANDROID.md · demo_output.txt · flutter_doctor.txt
```

Model và giọng nói **đã commit trong repo** nên clone về là build được ngay, không tải gì từ mạng.

---

## Tính năng

- **20+ lớp có nguy cơ** (người, xe máy, ô tô, xe đạp, chó, cột, ghế, hàng rào, cây chậu…),
  80 lớp COCO ánh xạ sang tên tiếng Việt + chiều cao vật lý + trọng số nguy hiểm + ngưỡng tin cậy riêng.
- **3 mức cảnh báo** INFO / WARNING / CRITICAL — khác nhau ở câu nói, màu, và kiểu rung.
- **Chống báo lặp**: debounce theo từng vật đang theo dõi, cooldown theo mức, nghỉ ≥1,5 s giữa hai câu.
- **Chạm màn hình = "quanh tôi có gì?"** — luôn trả một câu tóm tắt tối đa 3 vật.
- **Định kỳ tự mô tả** (tắt/mỗi 10/20/30 s) cho lúc đứng yên.
- **Giao diện tiếp cận**: nút ≥96 dp, tương phản ≥7:1, phân biệt mức bằng *màu + ký tự + lời*,
  nhãn Semantics cho TalkBack, màn hình đọc được bằng một chạm.
- **Cài đặt đổi được**: ngôn ngữ vi/en, lượng thông tin, độ nhạy, tốc độ đọc, mute, từng lớp vật.
- **Riêng tư**: không internet, không telemetry, không tài khoản; chỉ lưu cấu hình trên máy.

---

## Giới hạn đã biết (nói thẳng)

- **Chưa chạy trên điện thoại thật** — đây là việc cần anh nghiệm thu (độ trễ cảm nhận, nhiệt, pin).
- Kém hiệu quả ban đêm / ngược sáng / kính cường lực trong suốt / vật thấp < 20 cm (bậc thang, dây).
- Không nhận dạng chữ / biển báo giao thông — phase 2.
- ONNX Runtime chạy CPU; chưa bật GPU NNAPI/XNNPACK tuning.
- App tự thức màn hình khi canh (wakelock) nên **tốn pin**; chưa đo con số cụ thể.

---

## Lộ trình

| Phase | Nội dung |
|---|---|
| P0 | ✅ Thuật toán + TTS on-device, UI tiếp cận, test khớp oracle |
| **P1** | ⏳ **Dò thực địa trên điện thoại**: độ trễ, nhiệt/pin 45 phút, tinh chỉnh ngưỡng |
| P2 | OCR biển báo, vật thấp, gậy thông minh qua BLE |
| P3 | Tăng tốc suy luận (NNAPI/GPU), app bundle AAB để lên CH Play |
| P4 | Đánh giá lâm sàng với người khiếm thị thật |
