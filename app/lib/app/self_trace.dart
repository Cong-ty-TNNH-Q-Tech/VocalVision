/// Cờ và dấu vết cho chế độ tự kiểm end-to-end (chỉ bật bằng --dart-define).
///
/// File này cố ý không import tầng nghiệp vụ của app để mọi tầng - tts, vision,
/// controller - đều gọi được `selfTrace` mà không tạo vòng import.
library;

import 'self_trace_stub.dart' if (dart.library.io) 'self_trace_io.dart' as platform;

/// Bật self-test: `flutter run -d windows --dart-define=SELFTEST=true`.
///
/// `bool.fromEnvironment('X')` CHỈ nhận chuỗi `"true"`/`"false"`: khai báo
/// `--dart-define=SELFTEST=1` (cái mà mọi tài liệu trong repo từng ghi) bị hiểu
/// âm thầm thành `false`, tức self-test không chạy mà không báo gì cả.
///
/// Danh sách BẬT (whitelist), không phải danh sách TẮT: đọc kiểu "chỉ `false` là
/// tắt" thì `SELFTEST=0`, `SELFTEST=off` hay một cái typo đều thành BẬT - mà bật
/// nhầm self-test nghĩa là `SelfCheck.finish()` gọi `exit()` và app của người dùng
/// tự tắt sau vài chục giây. Rủi ro đó chỉ có thể xảy ra ở bản release, nên thà
/// đòi hỏi viết đúng còn hơn.
///
/// Chuỗi `==` nối dài là bắt buộc: `Set.contains()` không phải biểu thức hằng nên
/// không dùng được ở đây (hằng số môi trường phải fold được lúc biên dịch thì
/// đường code self-test mới bị loại khỏi bản release).
const bool kSelfTest =
    bool.hasEnvironment('SELFTEST') &&
    (_flagSelf == 'true' || _flagSelf == '1' || _flagSelf == 'yes' || _flagSelf == 'on' || _flagSelf == '');

const String _flagSelf = String.fromEnvironment('SELFTEST');

/// Self-test chạy im lặng (không phát ra loa): thêm `--dart-define=QUIET=true`.
const bool kQuietSelfTest =
    bool.hasEnvironment('QUIET') &&
    (_flagQuiet == 'true' ||
        _flagQuiet == '1' ||
        _flagQuiet == 'yes' ||
        _flagQuiet == 'on' ||
        _flagQuiet == '');

const String _flagQuiet = String.fromEnvironment('QUIET');

/// Đường dẫn file dấu vết. `--dart-define=SELFTEST_LOG=<duong dan>` để CI hoặc
/// script đổi chỗ ghi; mặc định nằm trong thư mục tạm của hệ điều hành.
const String _logOverride = String.fromEnvironment('SELFTEST_LOG');

/// Dấu vết từng bước ra file.
///
/// Lý do tồn tại: trên Windows bản debug, `debugPrint` của app không chắc đi tới
/// ống stdout của shell, nên khi app kẹt lúc khởi động thì người lập trình không
/// có bằng chứng nào. File này cho biết bước cuối cùng chạy xong là bước nào.
/// Chỉ ghi khi `SELFTEST=1`, tức bản phát hành của người dùng không có đường code
/// này và cũng không tốn một lần gọi nào (hàm return ngay dòng đầu).
void selfTrace(String step) {
  if (!kSelfTest) return;
  platform.writeSelfTrace(_logOverride, step);
}

void exitSelfTest(int code) => platform.exitSelfTest(code);
