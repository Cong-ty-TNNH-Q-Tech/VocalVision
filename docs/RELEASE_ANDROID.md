# VocalVision v0.1.0 — cài APK để anh thử trên điện thoại

## 1. Tải file nào

Release có ba APK, khác nhau ở kiến trúc chip. **Điện thoại thì tải `app-arm64-v8a-release.apk`** —
gần như mọi điện thoại Android bán từ 2017 đều là arm64.

| File | Dành cho |
|---|---|
| `app-arm64-v8a-release.apk` | **điện thoại Android (chọn file này)** |
| `app-armeabi-v7a-release.apk` | máy rất cũ 32 bit (2015 trở về trước) |
| `app-x86_64-release.apk` | giả lập Android trên PC — không cài cho điện thoại |

APK nặng ~130 MB vì hai model AI nằm bên trong app (YOLOv8n 12 MB + giọng Piper 63 MB
+ dữ liệu phát âm 1 MB + thư viện ONNX Runtime). App **không cần internet** sau khi cài.

## 2. Cài

1. Tải file APK bằng trình duyệt trên điện thoại.
2. Mở file → Android cảnh báo "ứng dụng không rõ nguồn gốc" → **Cài đặt ứng dụng này** /
   cho phép "cài app không xác minh" với trình quản lý file. Đây là app ký bằng debug
   keystore (chưa lên CH Play) nên Android sẽ hỏi bước này, là bình thường.
3. Mở **VocalVision**.

Lần mở đầu app chép model từ trong gói ra bộ nhớ riêng (~77 MB) nên **chờ 5–15 giây**.
App sẽ đọc to tiến trình; nếu im lặng quá 1 phút thì quay ra mở lại.

## 3. Test gì (15 phút)

1. **Trang chào** — bấm "Tôi hiểu" để xác nhận đã đọc cảnh báo rủi ro.
2. **BẮT ĐẦU** — cấp quyền Camera khi được hỏi. Cầm điện thoại ngang ngực, camera hướng
   về phía trước (không cần nhìn màn hình).
3. Đứng cách một người ~2–3 m → app phải nói dạng *"Cẩn thận. Người phía trước, cách hai bước."*
4. **Chạm vào màn hình** bất kỳ lúc nào = "trước mặt tôi có gì?" → app tóm tắt tối đa 3 vật.
5. **Cài đặt** — đổi *Lượng thông tin* (Ngắn/Đầy đủ), *Độ nhạy*, tốc độ đọc, bật/tắt từng
   lớp vật; *Im lặng* để tắt tiếng (app vẫn rung).
6. **Nút Dừng** hoặc phím Lưng để thoát chế độ canh.

Cần chú ý khi test:
- **Độ trễ**: mỗi khung hình mất bao lâu để nghe thấy câu nói (mục tiêu < 1 s).
- **Nóng/pin**: chạy liên tục 15 phút xem máy ấm lên bao nhiêu — đây là dữ liệu thật đầu tiên.
- Ban đêm / ngược sáng / kính cường lực trong suốt / vật thấp dưới 20 cm: app **bỏ sót**, vẫn phải dùng gậy.

## 4. App báo lỗi thì làm gì

App được thiết kế để *đọc to* mọi lỗi (vì người dùng không nhìn được màn hình). Nếu nghe
một câu lạ hoặc app im bặt, chụp/ghi lại đúng câu đó và báo em, kèm:

- dòng máy + phiên bản Android (Cài đặt → Giới thiệu máy),
- vừa bấm nút nào,
- lần mở đầu hay đã dùng rồi.

Trên máy tính có thể lấy log chi tiết bằng ADB (không bắt buộc):

```powershell
adb logcat -s flutter:V | Select-String "VocalVision|sherpa|onnx|CameraX"
```

## 5. build lại từ mã nguồn (nếu muốn)

```powershell
cd app
flutter pub get
flutter build apk --release --split-per-abi     # cần JDK 17 + Android SDK
```

Máy nào thiếu JDK 17/cmdline-tools thì đẩy tag `v*` lên GitHub để Actions build hộ —
xem `.github/workflows/android-apk.yml`.
