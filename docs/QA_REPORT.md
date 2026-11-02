# VocalVision — Báo cáo QA (bản có bằng chứng, không có lời khẳng định)

> Viết cho commit **`561084c4`** (= tag **`v0.1.3`**), bản đầu tiên có Release APK.
> Mọi dòng trong bảng "Đã kiểm chứng" đều là **output của một lệnh chạy được trên máy này**
> hoặc số liệu GitHub Actions tải lại được. Cái gì chưa chứng minh thì ghi rõ ở §3,
> không tráng men.

## 1. Kết luận ngắn

| Câu hỏi | Trả lời | Bằng chứng |
|---|---|---|
| Có APK để cài chưa? | **Có** — Release mới nhất **`v0.1.3`**: 3 file `.apk` + `verify_apk.txt` | §2.4 |
| APK có đủ cả hai đường ONNX Runtime không? | **Đủ**: core `libonnxruntime.so` **và** `libonnxruntime4j_jni.so`, cả 3 ABI | `verify_apk.txt` đính kèm Release (§2.4) |
| Pipeline camera → tensor → YOLO → engine → Piper → loa chạy thật chưa? | Rồi, **trên Windows + asset đóng gói trong app** | self-test 8/8 PASS (§2.3) |
| Giao diện an toàn cho người khiếm thị chưa? | 44 test xanh, trong đó 11 test tiếp cận (§2.1) | `test/accessibility_test.dart` |
| App báo đúng câu khi có vật cản **trên điện thoại**? | **CHƯA** — chưa có lần chạy nào trên máy thật | §3 |

## 2. Đã kiểm chứng

### 2.1 Test tự động — 44/44, chạy ngày 02/11/2026

```powershell
cd app; flutter analyze --no-pub   # No issues found!
cd app; flutter test               # 00:03 +44: All tests passed!
```

| File | Số test | Chốt điều gì |
|---|---|---|
| `oracle_test.dart` + `detector_test.dart` | 12 | Khớp oracle Python **từng con số, từng chuỗi**: 81 lớp, 1200 hộp, 1200 tổ hợp risk, **10 584 câu** vi+en, letterbox/decode/NMS khớp `golden_detector.json` |
| `speech_queue_test.dart` | 10 | Bất biến hàng đợi lời nói không cần FFI: không mất câu, CRITICAL chen ngang, isolate treo → timeout, isolate **chết** → `broken` ngay, Im lặng vẫn rung, `dispose` đóng cả loa lẫn bộ tổng hợp |
| `robustness_test.dart` | 6 | Biên đầu vào xấu: không NaN/Infinity, đếm đủ byte đệm, tensor không đeo bám ảnh cũ, chịu tensor rỗng |
| `widget_test.dart` | 5 | Consent lưu, 4 nút lớn, nhãn Semantics, `GuardScope` nhìn xuyên Navigator, cài đặt đổi là lưu |
| `accessibility_test.dart` | 11 | Tương phản WCAG 4.5:1 của 9 cặp chữ/nền; nút outline không vô hình; **không `RenderFlex overflow`** ở 7 kịch bản (chữ 1.0x→3.0x × ngang 320/360 dp) với 3 câu CRITICAL; khung hình chỉ **một** node chạm |

### 2.2 Lỗi đã bắt và đã sửa trong phiên này

| # | Lỗi | Vì sao nguy hiểm với người khiếm thị | Cách chặn lại |
|---|---|---|---|
| 1 | `letterboxParams(0,0)` ném NaN→exception | Một khung hình méo **dừng hẳn ca trực** | Kẹp biên, hàm thành toàn phần + test |
| 2 | Đọc quá cuối đệm ảnh → `RangeError` | Như trên, giữa vòng 409k điểm ảnh | `RawFrame.isUsable` là **cửa duy nhất** mọi nguồn khung |
| 3 | Tensor giữ ảnh khung tốt trước | App **đọc lại cảnh báo của vật cản đã không còn** | `fillTensor` tô lại pad, xóa `buf.applied` |
| 4 | Isolate TTS chết nhưng không biết | Đốt 8 s timeout cho từng câu, im lặng giữa ngã tư | `onExit` → đánh dấu `broken` ngay + rung |
| 5 | Ảnh mẫu phát cảnh báo vật cản | Báo động tự tin trên tấm ảnh xe buýt chụp từ bao giờ | `FrameSource.isLive`, `alertsSuppressed`, nói `kDemoNotice` |
| 6 | 7 nút vẽ chữ trùng màu nền (1,05:1) | Người còn chút thị lực **không thấy** nút "Im lặng" | Lưới an toàn tương phản trong `kit.dart` + test |
| 7 | `Semantics(onTap:)` bao `GestureDetector(onTap:)` | TalkBack đọc đúp "chạm hai lần để kích hoạt" | `excludeFromSemantics` + test đếm node |
| 8 | Màn hình tràn 62 px **ngay ở chữ 1.0x** trên 360×640 dp | Nút "Kết thúc ca trực" bị đẩy một phần ra ngoài | Xếp chồng nút, chip một dòng, trần chiều cao theo cỡ chữ |

### 2.3 Tự kiểm end-to-end trên desktop (asset đóng gói trong app)

```powershell
cd app; flutter run -d windows --dart-define=SELFTEST=true --dart-define=QUIET=true
```

Output thật của lần chạy gần nhất (commit `561084c4`), 8/8 PASS, exit 0:

```text
PASS  model YOLO nạp được từ asset          (status=Sẵn sàng)
PASS  giọng nói Piper nạp được              (phase=ready)
PASS  mở được nguồn khung hình               (phase=running)
PASS  suy luận chạy trên khung thật          (8 khung, 2.5 fps, 196 ms/suy luận, bỏ 0)
PASS  engine phát hiện vật thể và ghi nhật ký (Stop. Person ahead two steps away.)
PASS  ảnh mẫu không đọc cảnh báo vật cản      (4 cảnh báo bị giữ lại, 0 câu vật cản vào hàng đợi)
PASS  Piper tổng hợp + phát thành tiếng       (câu gần nhất 566 ms / 3.27 s audio)
PASS  WAV tới được loa (chế độ im lặng)       (1 lần phát, 144428 byte, 3.27 s)
=== SELFTEST OK ===
```

`QUIET=true` thay loa bằng `SilentAudioOut` để chạy từ script không bật tiếng, và
`selfTrace()` ghi từng mốc ra `%TEMP%\vocal_vision_selftest.log`. Windows **không có camera**,
nên nguồn khung ở đây là ảnh mẫu — vì thế dòng "không đọc cảnh báo vật cản" là PASS bắt buộc,
không phải lỗi.

### 2.4 CI + Release (bằng chứng ngoài máy này)

| Run | Tag/commit | Kết quả |
|---|---|---|
| `41404439343` | `539cd4a5` | ❌ fail ở bước "Kiểm chứng APK" — **bản build vốn đúng**, bộ kiểm chứng tự viết sai tiền đề (xem PROGRESS §6) |
| `41424609964` | `6eb18298` = **`v0.1.2`** | ✅ success, Release có APK (arm64 125.638.460 B) |
| `41436517514` | `561084c4` = **`v0.1.3`** | ✅ success 11:32Z, **Release có APK**: `app-arm64-v8a-release.apk` 125.704.000 B (sha256 `d564518a0fad…`), `armeabi-v7a` 113.381.816 B, `x86_64` 133.584.686 B + `verify_apk.txt` |

`verify_apk.txt` của `v0.1.3` **giống hệt** bản `v0.1.2` từng byte (sha256
`f752f864bd30…`) — đúng như mong đợi: đợt này chỉ sửa UI, không đụng đóng gói native.

`verify_apk.txt` đính kèm Release `v0.1.2` — đo trực tiếp file `.so` **bên trong APK**:

```text
arm64-v8a:    core=28637280 byte (AAR=28637280), JNI tren core: nm_D=0 grep_a=0, file 4j_jni=1
armeabi-v7a:  core=20388524 byte (AAR=20388560), ... file 4j_jni=1
WARN: armeabi-v7a: khong khop ban AAR (20388524 vs 20388560)
x86_64:       core=34640104 byte (AAR=34640104), ... file 4j_jni=1
tai san models/tts trong APK arm64-v8a: 18
KET LUAN KIEM CHUNG: DAT - APK du dieu kien ly thuyet de chay
```

Đọc ra ba điều:
1. **arm64-v8a và x86_64 khớp size từng byte** với AAR `onnxruntime-android 1.28.0` → bản
   core mà YOLO/sherpa nhận là bản ORT chuẩn, không bị sherpa (22.249.560 byte) chèn.
2. `file 4j_jni=1` trên cả ba ABI → `libonnxruntime4j_jni.so` **đã vào được APK**. Đây chính
   là thứ bản `v0.1.1` và hai run fail đầu tiên bị thiếu, vì `extractOrtNativeLibs` chỉ trích
   `jni/*/libonnxruntime.so`; `flutter_onnxruntime` gọi ORT qua Java API nên cần file này.
3. dòng WARN 32-bit là **hạn chế của phép đo**, không phải bằng chứng lỗi: AGP `strip` trên
   armeabi-v7a lấy đi 36 byte nên "kích thước = vân tay" không còn exact ở ABI đó (arm64/x86_64
   thì giữ nguyên size). Bước này chạy `continue-on-error`: nó đo và báo cáo, **không có quyền
   chặn Release**.

## 3. CHƯA kiểm chứng — phần này mới là phần đáng đọc

1. **Chưa một lần chạy trên điện thoại thật.** CameraX, quyền camera, `.so` arm64 khi nạp
   lúc chạy, audioplayers, wakelock: mới chỉ xác minh bằng *đọc mã nguồn package + CI*.
   "Đủ điều kiện lý thuyết" trong `verify_apk.txt` nghĩa là file có trong APK — **không**
   nghĩa là `dlopen` thành công và OrtSession mở được model.
2. **Cảnh báo vật cản thật**: toàn bộ bằng chứng "app nói đúng câu" nằm ở fixture + widget
   test + self-test ảnh mẫu. Chưa có khung camera thật nào.
3. **TalkBack thật** chưa bật trên máy nào. Nhãn Semantics và số node chạm đã được test;
   cách TalkBack đọc và di chuyển tiêu điểm trên thiết bị vẫn là ẩn số.
4. **Độ trễ cảm nhận, pin, nhiệt** trên điện thoại — KPI P1, cần số đo thật.
5. **armeabi-v7a**: mới khớp ở mức "có file JNI + size lệch 36 byte sau strip"; máy 32-bit
   chưa phải mục tiêu nghiệm thu.

## 4. Cách anh tự kiểm trong 10 phút

1. Mở <https://github.com/Cong-ty-TNNH-Q-Tech/VocalVision/releases/tag/v0.1.3> (hoặc
   `v0.1.2` nếu bản mới chưa build xong), tải `app-arm64-v8a-release.apk` (~120–130 MB).
2. Cài file đó, mở app, bấm "Tôi hiểu", bấm **BẮT ĐẦU**, cấp quyền Camera.
3. Bật TalkBack nếu máy anh có. Làm 6 phép thử ở [RELEASE_ANDROID.md §3](RELEASE_ANDROID.md).
4. Báo em bốn số: fps cảm nhận, câu nói có lặp không, máy nóng đến đâu sau 15 phút, và app
   **nói gì** khi bị lỗi.

## 5. Cách tái dựng mọi con số ở trên (trên máy anh)

```powershell
cd d:\STEM_1\app; flutter analyze --no-pub                 # 0 issue
cd d:\STEM_1\app; flutter test                             # 44/44
cd d:\STEM_1\app; flutter test test/accessibility_test.dart # 11/11 (_overflow_ 7 kịch bản)
cd d:\STEM_1; gh run view 41424609964 --log                 # CI in ra gì (bước Chẩn đoán/Kiểm chứng)
cd d:\STEM_1; gh release download v0.1.2 --pattern verify_apk.txt
```
