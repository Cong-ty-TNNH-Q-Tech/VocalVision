# VocalVision — Tiến độ thực thi

> Cập nhật: **v0.4 — kiến trúc on-device (Flutter)**. Đặc tả thiết kế ở [SPEC.md](SPEC.md),
> hướng dẫn cài bản thử ở [RELEASE_ANDROID.md](RELEASE_ANDROID.md).

## 1. Trạng thái tổng

| Khối | Trạng thái | Ghi chú |
|---|---|---|
| Thuật toán (classes/geometry/risk/engine/phrasing) | ✅ xong, **đã port Dart** | khớp oracle Python từng con số + từng chuỗi |
| Nhìn trên máy (ONNX Runtime + decode + NMS) | ✅ xong | `flutter_onnxruntime`, đã đối chiếu golden fixture |
| TTS tiếng Việt on-device | ✅ xong | Piper `vi_VN-vais1000-medium` qua `sherpa_onnx` 1.13.8, RTF 0,12–0,17 |
| UI tiếp cận (consent/home/canh/cài đặt/trợ giúp) | ✅ xong | nút ≥96 dp, Semantics, live region, chạm = hỏi |
| Test tự động | ✅ 17/17 xanh | 12 thuật toán + 5 UI; `flutter analyze` sạch |
| Chạy trên Windows desktop | ✅ build + launch được | tự kiểm end-to-end: xem §2.4 |
| **APK cho điện thoại** | ⏳ **chờ CI build** | máy anh thiếu JDK 17 + Android cmdline-tools |
| **Nghiệm thu trên điện thoại thật** | ❌ **chưa** | việc của anh — xem §4 |

Đã gỡ khỏi cây làm việc: `backend/` (FastAPI) và `mobile/` (Expo Go). Không còn đường nào
chạy server: app tự chứa. Mã Python vẫn trong git dưới tag **`oracle-last`** (§5).

## 2. Đã kiểm chứng (lệnh chạy được trên máy này)

### 2.1 Test tự động — 17 pass

```powershell
cd app; flutter test
```

| Test | Nội dung | Số liệu |
|---|---|---|
| `oracle_test.dart` | registry Dart khớp `classes.jsonl` | 81 lớp |
| | geometry khớp Python | 1200 hộp random |
| | risk khớp Python | 1200 tổ hợp |
| | phrasing khớp **từng câu** vi + en | **10 584 câu** |
| | AlertEngine replay kịch bản quay camera | 8 kịch bản |
| | câu nói không bao giờ cắt chữ giữa chừng | bất biến trên mọi câu |
| `detector_test.dart` | letterbox + decode tensor + NMS khớp golden | `golden_detector.json` |
| `widget_test.dart` | consent lưu + về home; 4 nút lớn; nhãn Semantics cho TalkBack; `GuardScope` nhìn xuyên Navigator; cài đặt đổi là lưu | 5 test |

```powershell
cd app; flutter analyze --no-pub   # No issues found!
```

### 2.2 Tài sản đóng gói

```powershell
python app/tool/stage_app_assets.py
```

In ra: `yolo 12,9 MB / voice 63,2 MB / espeak 11 file / 2 ảnh mẫu / total 77,0 MB`.
Toàn bộ đã commit trong `app/assets/` nên clone về build được ngay, **không tải gì từ mạng**.

### 2.3 Build + chạy desktop

```powershell
cd app; flutter build windows --debug   # √ Built build\windows\x64\runner\Debug\vocal_vision.exe
cd app; flutter run -d windows          # giao diện chạy được, dùng ảnh mẫu vì Windows không có camera
```

Số đo trên Windows (CPU): suy luận **110–190 ms/khung**, Piper tổng hợp câu 2 s audio
trong **~250 ms** (RTF 0,12–0,17).

### 2.4 Tự kiểm end-to-end (`SELFTEST`)

```powershell
cd app; flutter run -d windows --dart-define=SELFTEST=true --dart-define=QUIET=true
```

In PASS/FAIL cho 6 bước: nạp YOLO → nạp giọng Piper → mở nguồn khung → suy luận ≥8 khung
→ sinh được cảnh báo → phát thành tiếng (`speech.spokenCount > 0`), rồi in danh sách vật
đang theo dõi + nhật ký lời đã nói và `exit(0|1)`. Đây là cách chứng minh chuỗi
*camera → tensor → YOLO → engine → Piper → loa* chạy trên **đúng asset đóng gói trong app**,
chứ không chỉ trong test.

## 3. Chưa kiểm chứng — đọc kỹ mục này trước khi demo

1. **Mọi thứ trên Android.** CameraX, quyền camera, ONNX Runtime arm64, sherpa-onnx
   `.so`, audioplayers, wakelock: mới chỉ xác minh bằng *đọc mã nguồn package + tài liệu*,
   chưa lần nào chạy trên máy thật. Rủi ro cao nhất: hai gói cùng nạp `libonnxruntime.so`
   (1.28.0 và 1.28.2) — em đã đặt `pickFirsts` trong `android/app/build.gradle.kts`, nhưng
   chỉ điện thoại mới trả lời được.
2. **Độ trễ cảm nhận + pin + nhiệt trên điện thoại** — KPI P1, cần số đo thật.
3. **TalkBack thật** chưa bật trên máy nào; mới kiểm chứng nhãn Semantics bằng widget test.
4. **Ánh xạ FPS** từ ảnh mẫu 640×480 sang camera thật (góc nhìn, độ rung) chưa nghiệm thu.

## 4. Bước tiếp theo — phần của anh

1. Đợi GitHub Actions build xong (xem §6), mở Release `v0.1.0`, tải
   **`app-arm64-v8a-release.apk`** (~130 MB).
2. Cài + mở app, bấm "Tôi hiểu", bấm **BẮT ĐẦU**, cấp quyền Camera.
3. Làm 6 phép thử trong [RELEASE_ANDROID.md §3](RELEASE_ANDROID.md) — rồi báo em:
   fps cảm nhận, câu nói có lặp không, máy nóng đến đâu sau 15 phút, và app **nói gì** khi lỗi.

## 5. Khôi phục oracle Python khi cần

```powershell
cd d:\STEM_1
git checkout oracle-last -- backend
python -m pip install -r backend/requirements.txt
cd backend; python tools/gen_flutter_fixtures.py   # sinh *.jsonl.gz
python tools/export_onnx.py                        # sinh golden_detector.json + yolov8n.onnx
```

Sau đó copy từ `backend/test_fixtures/` (hoặc đường script in ra) sang `app/test/fixtures/`.
Chỉ cần làm khi **đổi thuật toán**; còn thì fixture đã commit nên `flutter test` chạy ngay.

## 6. Build APK

**Cách đang dùng (không cần cài gì thêm):**

```powershell
cd d:\STEM_1
git tag v0.1.0; git push origin v0.1.0    # đẩy workflow chạy build + tự tạo Release
gh run list --workflow android-apk        # theo dõi
```

**Cách tại chỗ** (cần JDK 17 + Android cmdline-tools, ~2 GB tải về — máy anh đang chỉ có
Java 1.8 và SDK 36 chưa nhận license):

```powershell
cd app; flutter build apk --release --split-per-abi
```

## 7. Nhật ký thay đổi

### v0.4 — phiên này: chuyển hẳn sang Flutter, dọn repo, đóng gói APK
- UI hoàn thiện: `guard_screen.dart` (overlay hộp theo mức + chạm để hỏi + `PopScope` dừng
  canh), `settings_screen.dart` (ngôn ngữ/lượng thông tin/độ nhạy/tốc độ/định kỳ mô tả/
  nguồn khung hình/từng lớp vật), `main.dart` dựng cây `MaterialApp.builder` đặt
  `GuardScope` **bên trên Navigator** (route push không phải con của `home`; đổi `home`
  sẽ đá người dùng về trang chủ).
- `self_check.dart` thêm chế độ `SELFTEST` để nghiệm thu end-to-end không cần điện thoại.
- 5 widget test tìm ra **lỗi thật**: `StatusChip` tràn hàng ở bề rộng 360 dp → `Flexible`.
- Android: thêm quyền `CAMERA`/`VIBRATE`, nhãn app `VocalVision`, khoá portrait;
  `pickFirsts` cho `libonnxruntime.so`; giữ `gradlew` + wrapper jar trong git (CI cần).
- `.gitignore` viết lại cho Flutter. **Hai lỗi chết người đã bắt được khi dry-run**: rule
  `tts/` ăn luôn `app/assets/tts/` (63 MB giọng nói sẽ không lên git → APK câm), và bản
  backup repo cũ của Expo 97 MB định vào lịch sử git.
- Gỡ `backend/` + `mobile/`; chuyển công cụ staging asset sang `app/tool/stage_app_assets.py`
  (giữ nguyên cách vá metadata Piper — tri thức không có chỗ nào khác ghi lại).
- `wakelock_plus` để màn hình không tắt khi đang canh; `permission_handler` hỏi camera.
- `version: 0.1.0+1`, workflow `android-apk.yml`, `docs/RELEASE_ANDROID.md`, SPEC §13.

### v0.3
Backend + Expo Go, 111 test Python, đo độ trễ 60 frame, e2e trên server thật.

### v0.1–v0.2
Phân tích bài toán, đặc tả, pipeline thị giác + AlertEngine + phrasing bằng Python.

## 8. Lỗi thường gặp

| Hiện tượng | Nguyên nhân đã biết | Cách xử lý |
|---|---|---|
| App im bặt ngay từ đầu | thiếu asset TTS trong bundle | `python app/tool/stage_app_assets.py` rồi build lại |
| Lỗi `"Failed to set eSpeak-ng voice"` | metadata `voice` trong ONNX không phải `vi` | chạy lại script staging (schema 2) |
| TTS không phonemize dấu tiếng Việt | `sherpa_onnx` ≥ 2.0 bỏ qua `vits-data-dir` | chốt 1.13.8 trong pubspec |
| `flutter build apk` báo trùng `libonnxruntime.so` | sherpa + flutter_onnxruntime cùng gói | `packaging.jniLibs.pickFirsts` (đã cấu hình) |
| Không mở được camera trên desktop | plugin `camera` không có bản Windows | app tự chuyển sang chế độ phát lại ảnh mẫu |
| PowerShell báo exit 1 khi build Windows thành công | stderr "Nuget.exe not found" bị coi là lỗi | nhìn dòng `√ Built ...exe` là đủ |
| Log tiếng Việt bị lỗi font | console không phải UTF-8 | `[Console]::OutputEncoding = UTF8` |

## 9. Bản thư mục

```
app/            26 file Dart + 77 MB asset — toàn bộ sản phẩm
docs/           SPEC.md · PROGRESS.md · RELEASE_ANDROID.md · demo_output.txt · flutter_doctor.txt
.github/        workflows/android-apk.yml
```
