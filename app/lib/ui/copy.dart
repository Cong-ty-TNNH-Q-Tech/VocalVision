/// Toàn bộ câu chữ tiếng Việt của app, gom một chỗ để đọc soát và để TTS nói đúng
/// những gì in trên màn hình.
///
/// Văn phong: câu ngắn, không phủ định kép, không thuật ngữ. Người nghe có thể
/// đang đứng ngoài đường và chỉ nghe được một lần.
library;

class HelpSection {
  const HelpSection(this.title, this.spoken, this.points);

  final String title;

  /// Bản đọc bằng TTS - gọn hơn bản in, vì nghe dài rất mệt.
  final List<String> spoken;
  final List<String> points;
}

/// Nhãn các lựa chọn cài đặt, dịch khỏi khoá tiếng Anh dùng trong engine.
const Map<String, String> verbosityLabel = {
  'minimal': 'Tối thiểu - chỉ khi khẩn cấp',
  'standard': 'Tiêu chuẩn - cảnh báo và vật gần',
  'detailed': 'Chi tiết - kể cả vật xa và mô tả',
};

const Map<String, String> sensitivityLabel = {
  'low': 'Thấp - ít nói, ít báo động giả',
  'medium': 'Vừa - khuyến nghị',
  'high': 'Cao - nhạy hơn, nhiều hơn',
};

const Map<String, String> languageLabel = {
  'vi': 'Tiếng Việt',
  'en': 'English',
};

/// Trang consent - người dùng phải nghe/xem hết rồi mới được dùng app.
const String consentTitle = 'VocalVision biết gì và không biết gì';

const List<String> consentBody = <String>[
  'Đây là công cụ hỗ trợ qua camera. App KHÔNG thay thế gậy dò đường, chó dẫn đường hay sự cẩn thận của bạn.',
  'App nhìn bằng camera nên chỉ hữu ích khi có ánh sáng đủ và camera hướng về phía trước, không bị che.',
  'App KHÔNG phát hiện được: kính cường lực, vũng nước, bậc thang đi xuống, hố ga, vật sát chân dưới nửa mét, dây chùng ngang tầm chân.',
  'Khoảng cách là ước lượng từ chiều cao vật trong ảnh, sai số có thể tới một phần tư, nên đừng tin vào con số chính xác.',
  'App chỉ nói về vật trong khoảng sáu mét đổ lại và ưu tiên vật giữa khung hình.',
  'App không có GPS, không ghi ảnh, không gửi gì lên mạng. Mọi thứ chạy trong máy bạn.',
];

/// Bản đọc thành tiếng: tách thành từng câu ngắn, hàng đợi TTS tự xếp lượt.
const List<String> consentSpoken = <String>[
  'VocalVision là kính hỗ trợ, không thay thế gậy dò đường.',
  'App cần ánh sáng, và camera phải hướng về phía trước.',
  'App không nhìn thấy kính, vũng nước, bậc xuống, hay vật sát chân.',
  'Khoảng cách chỉ là ước lượng. Hãy đi chậm và giữ gậy dò đường.',
  'App không gửi dữ liệu nào đi đâu. Mọi thứ chạy trong máy.',
  'Bấm nút bên dưới để bắt đầu.',
];

const List<HelpSection> helpSections = <HelpSection>[
  HelpSection(
    'Cầm máy thế nào',
    <String>[
      'Cầm máy ngang tầm ngực, ống kính hướng thẳng về phía trước.',
      'Đừng để tay che ống kính. Đừng đeo túi đè lên camera.',
    ],
    <String>[
      'Cầm máy ngang tầm ngực, ống kính hướng thẳng về phía trước, khuỷu tay hơi ép vào người để ít rung.',
      'Túi xách, khăn, dây tai nghe che ống kính là app mù hoàn toàn - nó sẽ nói "không thấy gì", chứ không phải "đường thoáng".',
      'Đi chậm hơn bình thường 20-30%: mỗi cảnh báo cần một giây để nghe và một giây để bạn phản ứng.',
    ],
  ),
  HelpSection(
    'Nghe và phản ứng',
    <String>[
      'Dừng lại nghĩa là đứng yên ngay, giăng gậy ra trước.',
      'Cẩn thận nghĩa là giảm tốc độ và dò hai bên.',
      'Chạm vào màn hình để nghe mô tả trước mặt.',
    ],
    <String>[
      '"Dừng lại" là mức khẩn cấp: đứng yên ngay, giăng gậy ra trước, không đi tiếp cho tới khi nghe nói đã qua.',
      '"Cẩn thận" nghĩa là giảm tốc độ và dò hai bên trước khi bước.',
      'Nghe một câu rồi hãy bước một bước. App đọc chậm hơn bạn đi, nên đừng rượt theo lời nó.',
    ],
  ),
  HelpSection(
    'Khi nào app im lặng',
    <String>[
      'App im khi không có vật nào trong sáu mét, hoặc khi bạn tắt tiếng.',
      'Nếu im lâu, một nhịp rung nhẹ báo app vẫn đang quét.',
    ],
    <String>[
      'App cố tình im nhiều hơn nói: cảnh báo liên tục khiến người ta bỏ tai.',
      'Một nhịp rung nhẹ nghĩa là "vẫn đang quét, không có gì mới". Không rung và không nói gì trong lúc camera bị che là dấu hiệu phải kiểm tra máy.',
      'Bật "Tối thiểu" nếu bạn chỉ muốn nghe khi thật sự nguy hiểm.',
    ],
  ),
  HelpSection(
    'Pin và nhiệt',
    <String>[
      'App chạy mô hình liên tục nên nóng và tốn pin hơn app thường.',
      'Đi dài nên mang sạc dự phòng.',
    ],
    <String>[
      'Dự kiến 25-40 phút một lần sạc đầy tùy máy; máy nóng thì app tự giảm nhịp khung hình.',
      'Tháo ốp dày khi dùng, hoặc để máy trong túi trước rồi lấy ra khi cần.',
    ],
  ),
  HelpSection(
    'Sự cố thường gặp',
    <String>[
      'Không nghe thấy tiếng: kiểm tra nút im lặng và âm lượng.',
      'App nói "chưa được cấp quyền camera": vào Cài đặt ứng dụng cho phép camera.',
      'App báo thiếu giọng nói: cài lại app để lấy bộ giọng nói.',
    ],
    <String>[
      'Không có tiếng: nút "Im lặng" trên màn hình chính, âm lượng media của máy, và tai nghe bluetooth (đôi khi chiếm luồng âm thanh).',
      'Camera báo lỗi: app sẽ tự chuyển sang ảnh mẫu và nói rõ đang ở chế độ nào.',
      'Thiếu asset giọng nói: app không tự tải từ mạng, phải cài lại gói app.',
    ],
  ),
];

/// Câu ngắn hướng dẫn trên màn hình canh đường.
const String guardTapHint = 'Chạm: mô tả • Chạm đúp: tắt/bật tiếng • Giữ: giọng nói • Vuốt dọc: tốc độ';
const String guardStopHint = 'Dừng camera và về trang chủ';
