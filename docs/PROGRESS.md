# VocalVision — Tiến độ thực thi

> Cập nhật: **v0.5 — on-device (Flutter), đã đóng bẫy an toàn**. Đặc tả thiết kế ở [SPEC.md](SPEC.md),
> hướng dẫn cài bản thử ở [RELEASE_ANDROID.md](RELEASE_ANDROID.md).

## 1. Trạng thái tổng

| Khối | Trạng thái | Ghi chú |
|---|---|---|
| Thuật toán (classes/geometry/risk/engine/phrasing) | ✅ xong, **đã port Dart** | khớp oracle Python từng con số + từng chuỗi |
| Nhìn trên máy (ONNX Runtime + decode + NMS) | ✅ xong | `flutter_onnxruntime`, đã đối chiếu golden fixture |
| TTS tiếng Việt on-device | ✅ xong | Piper `vi_VN-vais1000-medium` qua `sherpa_onnx` 1.13.8, RTF 0,12–0,17 |
| UI tiếp cận (consent/home/canh/cài đặt/trợ giúp) | ✅ xong | nút ≥96 dp, Semantics, live region, chạm = hỏi |
| Test tự động | ✅ **27/27** xanh | 12 thuật toán + 9 hàng đợi lời nói/rung + 5 UI; `flutter analyze` sạch |
| Chạy trên Windows desktop | ✅ build + launch được | tự kiểm end-to-end: xem §2.4 |
| **APK cho điện thoại** | ⏳ **chờ CI build** | máy anh thiếu JDK 17 + Android cmdline-tools |
| **Nghiệm thu trên điện thoại thật** | ❌ **chưa** | việc của anh — xem §4 |

Đã gỡ khỏi cây làm việc: `backend/` (FastAPI) và `mobile/` (Expo Go). Không còn đường nào
chạy server: app tự chứa. Mã Python vẫn trong git dưới tag **`oracle-last`** (§5).

## 2. Đã kiểm chứng (lệnh chạy được trên máy này)

### 2.1 Test tự động — 27 pass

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
| `speech_queue_test.dart` | hàng đợi lời nói chạy **không cần FFI** (`SpeechSynthesizer` + `AudioOut` là interface). Các bất biến đã chốt: consent 6 câu không mất câu nào; CRITICAL chen ngang cắt lời đang phát và xóa lời thường; Im lặng giữa câu không RangeError; isolate treo thì timeout nhưng hàng đợi còn sống; **isolate chết (`onExit`) phải báo `broken` ngay chứ không đốt 8 s/câu**; Im lặng vẫn rung; `dispose` đóng cả loa lẫn bộ tổng hợp | 9 test |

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

In PASS/FAIL cho 8 bước: nạp YOLO → nạp giọng Piper → mở nguồn khung → suy luận ≥8 khung
→ engine ghi được nhật ký → **ảnh mẫu không đọc cảnh báo vật cản** (xem §2.5) → phát thành
tiếng (`speech.spokenCount > 0`) → WAV tới được loa ở chế độ im lặng, rồi in danh sách vật
đang theo dõi + nhật ký lời đã nói và `exit(0|1)`. Đây là cách chứng minh chuỗi
*camera → tensor → YOLO → engine → Piper → loa* chạy trên **đúng asset đóng gói trong app**,
chứ không chỉ trong test.

`QUIET=true` thay loa bằng `SilentAudioOut` (vẫn nhận đủ byte WAV để chứng minh asset giải
nén còn nguyên) và `selfTrace()` ghi từng mốc ra `%TEMP%\vocal_vision_selftest.log` — bắt
buộc khi chạy từ script, vì stdout của exe Windows GUI không về được shell. Đổi tên file bằng
`--dart-define=SELFTEST_LOG=<đường dẫn>`.

**Cờ phải viết `SELFTEST=true`, không được dùng `SELFTEST=1`**: `bool.fromEnvironment` chỉ
nhận chuỗi `"true"`/`"false"`, nên `=1` bị hiểu ngầm là `false` — đây là lỗi từng làm tài
liệu hướng dẫn sai theo và self-test chưa bao giờ chạy thật như người ta tưởng.

### 2.5 Chế độ kiểm tra (ảnh mẫu) bị khóa cửa cảnh báo

`FrameSource.isLive` phân biệt nguồn thật (`CameraFrameSource`) với nguồn diễn
(`ReplayFrameSource`). Khi `!_liveSource`, `GuardController._process` vẫn chạy engine và vẫn
ghi nhật ký `kind: 'demo'` để đo thuật toán, nhưng **không rung, không đọc cảnh báo vật cản**;
thay vào đó app nói `kDemoNotice` ("Chế độ kiểm tra: đang dùng ảnh mẫu, không phát hiện vật
cản thật") ngay khi mở ca và mỗi lần được chạm hỏi. `alertsSuppressed` đếm số cảnh báo bị giữ
lại, và `healthLine()` nói rõ con số đó.

Lý do tồn tại: camera hỏng → app tự chuyển sang hai tấm ảnh mẫu quay vòng. Nếu vẫn đọc
"tránh ra — xe" rút từ một tấm ảnh xe buýt chụp từ bao giờ, app đang **báo động tự tin trên
dữ liệu bịa**. Với người mù không thể tự kiểm tra bằng mắt, sai lệch đó đắt hơn im lặng rất
nhiều. Vì vậy desktop (nơi không có camera) chỉ chứng minh được pipeline thuật toán, còn
nghiệm thu cảnh báo thật bắt buộc phải có điện thoại — xem §3.

## 3. Chưa kiểm chứng — đọc kỹ mục này trước khi demo

1. **Mọi thứ trên Android.** CameraX, quyền camera, ONNX Runtime arm64, sherpa-onnx
   `.so`, audioplayers, wakelock: mới chỉ xác minh bằng *đọc mã nguồn package + CI*,
   chưa lần nào chạy trên máy thật. Rủi ro cao nhất: hai gói cùng ghi `libonnxruntime.so`
   lên cùng một đường dẫn. Bản của sherpa **không có ký hiệu JNI** (đã đo: 0 symbol
   `Java_ai_onnxruntime` trong file 21 MB), còn YOLO đi qua ONNX Runtime *Java* — chọn sai
   bản là app chết ngay lúc mở. Cách xử lý và cách CI kiểm chứng bằng vân tay file ở §6.
2. **Cảnh báo vật cản thật.** Vì §2.5, self-test desktop không còn phát ra cảnh báo vật cản
   nào. Toàn bộ bằng chứng "app nói đúng câu khi có vật cản" hiện nằm ở fixture oracle
   Python + widget test, **chưa có bằng chứng từ camera thật**.
3. **Độ trễ cảm nhận + pin + nhiệt trên điện thoại** — KPI P1, cần số đo thật.
4. **TalkBack thật** chưa bật trên máy nào; mới kiểm chứng nhãn Semantics bằng widget test.
5. **Ánh xạ FPS** từ ảnh mẫu 640×480 sang camera thật (góc nhìn, độ rung) chưa nghiệm thu.

## 4. Bước tiếp theo — phần của anh

1. Đợi GitHub Actions build xong (xem §6), mở Release **`v0.1.2`**, tải
   **`app-arm64-v8a-release.apk`** (~120–130 MB). Bản `armeabi-v7a` cho máy cũ, còn
   `x86_64` chỉ để chạy trên máy ảo — đừng dùng bản "universal" vì nó mang cả ba ABI.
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
git tag v0.1.2; git push origin v0.1.2    # đẩy workflow chạy build + tự tạo Release
gh run list --workflow android-apk        # theo dõi
```

**Cách tại chỗ** (cần JDK 17 + Android cmdline-tools, ~2 GB tải về — máy anh đang chỉ có
Java 1.8 và SDK 36 chưa nhận license):

```powershell
cd app; flutter build apk --release --split-per-abi
```

**Xung đột `libonnxruntime.so` — cách xử lý thật (đã sửa hai lần vì tưởng sai):**

1. `onnxruntime-android` **1.28.2 không tồn tại trên Maven Central** (probe: 404;
   `maven-metadata.xml` chỉ có 1.28.0). `flutter_onnxruntime 1.9.0` tự khai báo `1.28.0`,
   nên `app/android/app/build.gradle.kts` chốt `val ortVersion = "1.28.0"` dùng chung hai
   chỗ. Đừng "nâng" số này tùy tiện — build sẽ chết ở bước resolve dependency.
2. Task `extractOrtNativeLibs` giải `jni/<abi>/libonnxruntime.so` từ AAR Microsoft về
   `build/ort-native-libs/<abi>/` rồi đăng làm `jniLibs` của module app (source set của app
   có độ ưu tiên cao nhất khi AGP merge). **Không xóa** `jniLibs` của sherpa: xóa là mất luôn
   `libsherpa-onnx-c-api.so`, tức app còn nhìn mà mất tiếng.
3. Bước "Kiểm chứng APK" trong workflow không còn kiểm tra hình thức: với **cả ba ABI**, nó
   tải đúng AAR từ Maven Central rồi so **sha256** của `lib/<abi>/libonnxruntime.so` nằm
   trong APK với file gốc trong AAR, và đòi `>= 1` ký hiệu `Java_ai_onnxruntime`; riêng
   arm64-v8a còn phải thấy `libsherpa-onnx-c-api.so`. Trước đây bước này chỉ `unzip -l | head`
   — tức luôn xanh kể cả khi APK đóng gói sai bản.

**Hai bẫy Gradle đã trả giá** (đều làm *build fail ở CI*, không máy nào builds được tại chỗ):

| Lỗi | Nguyên nhân thật |
|---|---|
| `build.gradle.kts:98:54: Unresolved reference: directories` | `RelativePath.directories` là field **private** trong Gradle 8, Kotlin DSL không biên dịch. Dùng `RelativePath(false, ...)` — an toàn vì `includeEmptyDirs = false` và pattern chỉ khớp file. |
| `Circular dependency: :app:extractOrtNativeLibs --- :app:extractOrtNativeLibs (*)` | `tasks.matching { it.name.contains("NativeLib") }` khớp **chính** task trích xuất, nên nó tự `dependsOn` mình. Phải loại trừ đích danh `t.name != "extractOrtNativeLibs"`. |

## 7. Nhật ký thay đổi

### v0.5 — phiên này: vá 3 Blocker từ code review, khóa cảnh báo từ ảnh mẫu

Phiên làm việc **tự động** (người đặt hàng đi ngủ, toàn quyền test + fix + research). Quy
trình: commit → `code-reviewer` subagent review chính commit đó → fix từng phát hiện →
`flutter analyze` + `flutter test` + self-test Windows → CI build APK xác minh bước cuối.

- **B1 — camera sáng mãi**: `stopGuard()` chạy song song lúc đang `initialize()` thì controller
  mở *sau* đó bị orphan (không còn ai tham chiếu để đóng). `frame_source.dart` thêm
  `_stopRequested` + `_abortIfCancelled()` sau **mỗi** điểm `await`; `stop()`/`dispose()` đặt cờ
  kể cả khi `_controller == null`.
- **B2 — báo động trên dữ liệu bịa**: nguồn diễn vẫn sinh cảnh báo vật cản như thật. Thêm
  `FrameSource.isLive`, gate `!_liveSource` trong `_process`, `kDemoNotice`, `alertsSuppressed`;
  đặt `_liveSource` **trước** `start()` để vài khung đầu của camera thật không bị xử như ảnh diễn.
- **B3 — câm im lặng**: isolate chết (`onExit`/`RemoteError`) chỉ fail câu đang chờ, mỗi câu sau
  đó đốt trọn 8 s timeout → ~24 s app mới nhận ra mình câm. Thêm `SpeechSynthesizer.healthy`,
  `SynthHealth` theo từng worker, `UtteranceCancelled` (thay cho việc đoán lỗi qua chuỗi
  "huy"), và `broken` ngay lập tức + rung mạnh.
- **W1–W8**: watchdog im lặng ở stall 1 / rung vừa ở stall 2 / fail ở stall 4 (trước đây báo
  sai ngay lần đầu); `stopGuard` không đè lý do thất bại bằng "Đã dừng."; `boot()`/`startGuard()`
  re-entrant; `OrtSession` tới muộn sau `timeout` bị dispose thay vì bỏ hoang 60 MB; `_play`
  phân biệt `done`/`cut` nên `_voiceFailures` chỉ reset khi đọc xong **thật**; `healthLine()` nói
  thật số câu đã phát / bị giữ lại.
- **Tensor leak** (từ lô trước, vẫn đang sửa): `OrtValue` vào và ra phải dispose trong `finally`,
  hai bước dispose **độc lập** (để `await value.dispose()` trần trụi nghĩa là lỗi ở đó nuốt mất
  output 2,8 MB); output `[1,84,8400]` ~2,8 MB/khung → quên dispose là rò ~42 MB/giây.
- `HelpScreen` dùng `backlog: true` (lời hướng dẫn 6 dòng bị `maxQueue = 4` cắt im 2 dòng cuối).
- **Sai số build đã sửa bằng research, không đoán**: `onnxruntime-android:1.28.2` **không tồn
  tại** (404) → chốt `1.28.0`; `RelativePath.directories` private → `RelativePath(false, ...)`;
  `tasks.matching { contains("NativeLib") }` tự khớp chính nó → circular dependency.
- **Test**: 26 → **27** (thêm test isolate chết; sửa test chen ngang từng **xanh giả** vì
  `FakeOut.play()` xong ngay nên nhánh cắt lời chưa từng chạy). `flutter analyze` sạch.
- **Tài liệu tự sửa mình**: `qa-verifier.md` và `self_check.dart` đang chép lệnh
  `SELFTEST=1` — cờ đó im lặng thành `false`, nghĩa là self-test **chưa từng chạy** như tài
  liệu khẳng định. Đã viết lại thành `SELFTEST=true` và thêm bất biến "ảnh mẫu không đọc cảnh
  báo vật cản" vào SelfCheck.

### v0.4 — chuyển hẳn sang Flutter, dọn repo, đóng gói APK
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
