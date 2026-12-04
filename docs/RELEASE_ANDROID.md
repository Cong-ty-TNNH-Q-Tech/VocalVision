# VocalVision v0.2.5 — Hướng dẫn cài APK & Release Notes

## Bản vá khẩn cấp nạp model ONNX khi mở app (v0.2.5)
- **Khắc phục lỗi `PathNotFoundException: yolo26m.onnx.tmp` trên Android**: cố định cây widget gốc trong `VocalVisionApp` (chấm dứt tình trạng `_AppShell` chạy `boot()` 2 lần song song khi gắn `ThemeMode`) và tự giải nén model ONNX có khóa an toàn vào bộ nhớ bền vững `app_flutter/onnx_models/` thay cho thư mục `cache/` dùng chung tệp tạm của plugin.

## Chế độ giao diện Sáng / Tối / Tự động theo máy (v0.2.4)
- **Hệ thống bảng màu kép WCAG AAA (>= 7.29:1)**: bổ sung giao diện Sáng (*Daylight Arctic Porcelain*) bên cạnh giao diện Tối (*Obsidian Midnight*), bảo đảm mọi cặp chữ–nền và nút đều đạt độ tương phản >= 7.0:1 cho người giảm thị lực lẫn sử dụng ngoài trời nắng.
- **Đổi giao diện linh hoạt**: nút pill chuyển nhanh 1 chạm ngay trên góc phải màn hình Chính và thanh HUD màn hình Canh đường (`Tự động` / `Sáng` / `Tối`), mục chọn trong *Cài đặt → Tiện ích*, và hỗ trợ ra lệnh giọng nói (*"Chế độ sáng"*, *"Chế độ tối"*, *"Giao diện tự động"*).
- **Ký APK cố định (`CN=VocalVision`)**: cài đè cập nhật trực tiếp từ `v0.2.3` mà không cần gỡ app (chỉ cần gỡ nếu máy vẫn đang cài các bản cũ `v0.2.0`–`v0.2.2`).

## Khắc phục cài đặt Android & Ký Release chính thức (v0.2.3)
- **Ký APK bằng Release Keystore cố định (`CN=VocalVision`)**: khắc phục tình trạng các bản `v0.2.0`–`v0.2.2` trước đây bị lùi về chứng chỉ `Android Debug` ngẫu nhiên mỗi lần build CI, đồng thời bật đủ cả **3 chuẩn chữ ký v1 + v2 + v3** và xác thực tự động bằng `apksigner verify` để tương thích mọi dòng máy Android 7–16.
- **Lưu ý cài lần đầu lên v0.2.3**: vui lòng **gỡ hoàn toàn** bản cũ (`v0.2.0`–`v0.2.2` nếu có) trước khi cài `v0.2.3` vì chứng chỉ cũ là debug ngẫu nhiên; từ `v0.2.3` trở đi mọi bản mới đều giữ cùng chữ ký cố định để cài đè cập nhật thẳng.

## Nâng cấp trải nghiệm đọc & hiển thị Detect trong v0.2.2
- **Đọc trọn câu, không ngắt ngang giữa chừng**: sửa race-condition `stop()`/`play()` trong `PlayerAudioOut`, giới hạn tối đa **1 cảnh báo mỗi khung hình** (`emitLiveAlerts`), và khi đang đọc dở cảnh báo vật cản thì cảnh báo `CRITICAL` mới sẽ rung ngay và **xếp chờ kế tiếp duy nhất** (thay thế câu chờ cũ) thay vì cắt cụt câu đang nói hoặc dồn hàng loạt câu cũ.
- **Khung Detect gọn gàng, hết rối mắt**: lọc bỏ các vật thể `Tier.none` / `Band.ignore`, giới hạn tối đa **4 hộp quan trọng nhất**, phân cấp rõ hộp ưu tiên số 1 vs hộp phụ, thêm thuật toán chống chồng lấn nhãn pill, làm gọn lưới radar trên Camera thật (chỉ giữ lưới khoảng cách đầy đủ ở chế độ **Radar OLED**), và ẩn cụm Đèn giao thông khi không có đèn.
- **Ổn định hộp & giảm nhiễu chớp tắt**: tinh chỉnh `DetectionStabilizer`, `crossClassIouThr = 0.55`, giãn nhịp nghỉ đọc giữa các câu và cập nhật HUD mượt hơn (`160ms`).

## Bản vá ổn định di động v0.2.1 (Hotfix Android thực tế)
- **ONNX Runtime CPU thuần (ARM64 NEON + KleidiAI)**: gỡ `NNAPI` và `XNNPACK` để tránh treo/crash với các op `TopK`/`Mod` của YOLO26 và op `ConvInteger`/`MatMulInteger` của Depth trên nhiều chip MediaTek/Exynos/Snapdragon.
- **Giảm RAM khởi động & Nạp lười Depth**: mặc định tắt `Depth Anything V2` lúc khởi động (bật/nạp ngay trong *Cài đặt -> Thị giác* khi cần và tự giải phóng bộ nhớ khi tắt).
- **Không tắt camera khi hiện hộp thoại hệ thống**: phân biệt `AppLifecycleState.inactive` (popup xin quyền Camera/Micro, thanh âm lượng) với `AppLifecycleState.paused`.
- **Camera nhẹ mượt & đúng tỉ lệ**: hạ `ResolutionPreset.medium` (giảm 3–4× tải chuyển đổi YUV→NV21), khóa `CameraPreview` chung `AspectRatio` dọc với lớp vẽ hộp AI, tách vùng bấm thanh HUD khỏi Blind Touchpad, và nới nhịp Watchdog (16s/32s).

## 1. Tải file nào

Release gồm 3 file APK tách theo kiến trúc CPU (`split-per-abi`). **Hầu hết điện thoại Android tải `app-arm64-v8a-release.apk`**:

| File | Dành cho |
|---|---|
| `app-arm64-v8a-release.apk` | **Điện thoại Android hiện đại 64-bit (Khuyến nghị)** |
| `app-armeabi-v7a-release.apk` | Máy Android đời cũ 32-bit |
| `app-x86_64-release.apk` | Máy giả lập Android trên PC |

> Dung lượng APK khoảng **~240–260 MB** do nhúng trọn vẹn bộ não AI ngoại tuyến 100% bên trong máy (không cần mạng / server):
> - `yolo26m.onnx` (~78.2 MB, COCO 80 lớp độ chính xác cao, End-to-End NMS-free)
> - `yolo26s_o365.onnx` (~36.9 MB, Objects365 365 lớp mở rộng)
> - `depth_anything_v2_small.onnx` (~26.0 MB, bản đồ độ sâu phát hiện tường/cửa kính/hố sâu & đo khoảng cách)
> - Bộ giọng đọc Tiếng Việt **VieNeu/Piper TTS** (~63 MB) + **espeak-ng-data** + **ONNX Runtime Android (CPU ARM64 NEON + KleidiAI)**

---

## 2. Những nâng cấp nổi bật trong v0.2.0

1. **Nâng cấp lõi thị giác YOLO26 + Độ chính xác cao**:
   - Chuyển sang **YOLO26m** (80 lớp) & **YOLO26s** (365 lớp) End-to-End `[1, 300, 6]`.
   - **Cross-Class NMS chọn lọc**: giữ nguyên cảnh báo cả *Người* lẫn *Xe máy / Xe đạp / Ô tô* khi chồng lấn.
   - **DetectionStabilizer thế hệ mới**: không rớt track khung tự tin cao, khớp khoảng cách tâm cho xe chạy nhanh, làm mượt hộp EMA, ngưỡng tin cậy theo nhóm lớp.
   - Chuẩn hóa **JFIF Full-Range NV21 → RGB**, tăng tương phản thông minh khi thiếu sáng, tự ưu tiên **XNNPACK / NNAPI** trên Android.
2. **Depth Anything V2 Small ONNX (100% Offline)**:
   - Hợp nhất bản đồ độ sâu với hình học bounding box để đo mét chuẩn hơn.
   - Quét 3 hành lang cảnh báo vật cản không nằm trong tập nhãn (tường, vách kính, rào sắt) và phát hiện **bậc tụt xuống / hố sâu**.
3. **Mở rộng hỗ trợ đường phố Việt Nam 86 lớp (`YOLO26m-VN`)**:
   - Hỗ trợ sẵn bảng 86 lớp (+6 lớp VN: *cầu thang, ổ gà, cột điện, cọc tiêu, rào chắn, cửa kính*) và bộ công cụ fine-tune tại `tool/vn_street_finetune/`.
4. **Chế độ Màn hình Đen Tiết Kiệm Pin (Black Screen / Pocket Mode)**:
   - Hạ sáng xuống tối thiểu + phủ OLED đen `#000000` để đút túi quần / cầm tay đi ngoài đường cả ngày vẫn quét & đọc cảnh báo liên tục; mở lại bằng chạm 3 lần, nhấn giữ, hoặc nút Back.
5. **Tự động bật Flash trợ sáng ban đêm**:
   - Kết hợp cảm biến ánh sáng (`Sensor.TYPE_LIGHT`) và độ sáng khung hình NV21 (kèm hysteresis + chống nháy 8 giây) hỗ trợ chế độ *Tự động / BẬT / TẮT*.
6. **Giao diện Arctic Midnight WCAG AAA + Radar HUD + Demo 10 kịch bản**:
   - Độ tương phản chữ >= 7.6:1, Radar 3 luồng tràn màn hình, Âm thanh vòm **3D Binaural Sonar**, điều khiển rảnh tay bằng giọng nói offline / phím cứng Âm lượng đúp, hỗ trợ Flutter Web + Web Demo (`tool/web_demo.py`).

---

## 3. Cách cài trên điện thoại

1. Tải `app-arm64-v8a-release.apk` về điện thoại.
2. Mở file APK → cho phép **"Cài đặt ứng dụng từ nguồn này"** nếu Android hỏi.
3. Mở **VocalVision**, đọc nhanh màn hình chào và bấm **"Tôi hiểu"** → cấp quyền **Camera** (và **Micro** nếu dùng lệnh giọng nói).
4. Lần mở đầu app tự chuẩn bị giọng đọc (~63 MB) mất **5–15 giây**.

---

## 4. Build lại thủ công hoặc chạy CI Release

```powershell
cd app
flutter pub get
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --release --split-per-abi     # cần JDK 17 + Android SDK
```

Nếu máy cục bộ chưa cài Android SDK, đẩy tag `v*` lên GitHub để GitHub Actions (`.github/workflows/android-apk.yml`) tự build đủ 3 APK, kiểm chứng native `.so` và phát hành GitHub Release.
