/// Làm tròn thập phân cho khớp `round()` của Python từng bit một.
///
/// KHÔNG dùng công thức `(v * 10**n).round() / 10**n`: bản thân phép nhân
/// trung gian đã làm tròn và đẩy giá trị sát biên lên nửa đơn vị. Ví dụ có thật
/// trong kịch bản `flicker_moto`: 0.95*0.9*0.9 = 0.7695 (hơn nhẹ dưới mốc),
/// nhân 1000 ra đúng 769.5 -> Dart làm tròn lên 0.77 trong khi Python ra 0.769.
/// `toStringAsFixed` cắt thập phân từ giá trị nhị phân thật của double nên hai
/// bên luôn cho cùng kết quả; mốc hoà toàn chắn (x.xxx5) không biểu diễn được
/// trong nhị phân nên cũng không còn bài toán "làm tròn về chẵn".
library;

double roundTo(double v, int digits) => double.parse(v.toStringAsFixed(digits));

/// Hai chữ số: mét, tuổi track, độ tin cậy ước lượng.
double round2(double v) => roundTo(v, 2);

/// Ba chữ số: điểm rủi ro, conf đã làm trơn, tốc độ đóng khoảng cách.
double round3(double v) => roundTo(v, 3);

/// Bốn chữ số: toạ độ hộp đã chuẩn hoá.
double round4(double v) => roundTo(v, 4);
