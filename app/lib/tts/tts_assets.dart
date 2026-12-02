/// Giải giọng Piper từ asset bundle ra thư mục thật trên máy.
///
/// Vì sao phải làm bước này: sherpa-onnx chỉ nhận **đường dẫn file**, còn asset
/// của Flutter nằm nén trong APK (Android) / assembly (Windows) - không có path
/// thật. Lần chạy đầu phải copy voice 63 MB + espeak-ng-data 1 MB ra
/// app-support-dir; các lần sau chỉ so dung lượng trong manifest rồi bỏ qua.
///
/// Không tự tải từ mạng: toàn bộ model đã nằm trong app theo yêu cầu "chạy hết ở
/// frontend".
library;

import 'tts_assets_stub.dart' if (dart.library.io) 'tts_assets_io.dart' as impl;

/// Tên giọng nói đã stage trong `app/assets/tts` (xem tools/stage_app_assets.py).
const String kVoiceName = 'vi_VN-vais1000-medium';

/// Các asset phải copy ra đĩa. Đường dẫn asset và tên file đích trùng nhau để
/// `espeak-ng-data` giữ được cấu trúc thư mục mà espeak đòi hỏi.
const List<String> kTtsAssets = <String>[
  'assets/tts/$kVoiceName.onnx',
  'assets/tts/$kVoiceName.tokens.txt',
  'assets/tts/espeak-ng-data/phontab',
  'assets/tts/espeak-ng-data/phonindex',
  'assets/tts/espeak-ng-data/phondata',
  'assets/tts/espeak-ng-data/phondata-manifest',
  'assets/tts/espeak-ng-data/intonations',
  'assets/tts/espeak-ng-data/vi_dict',
  'assets/tts/espeak-ng-data/en_dict',
  'assets/tts/espeak-ng-data/lang/aav/vi',
  'assets/tts/espeak-ng-data/lang/aav/vi-VN-x-central',
  'assets/tts/espeak-ng-data/lang/aav/vi-VN-x-south',
  'assets/tts/espeak-ng-data/lang/gmw/en',
  'assets/tts/espeak-ng-data/lang/gmw/en-US',
];

/// Đường dẫn tuyệt đối sherpa cần.
class TtsPaths {
  const TtsPaths({required this.root, required this.model, required this.tokens, required this.dataDir});

  /// Thư mục chứa toàn bộ asset đã giải nén.
  final String root;
  final String model;
  final String tokens;

  /// Thư mục espeak-ng-data (sherpa gọi là `vits-data-dir`).
  final String dataDir;
}

/// Copy asset ra đĩa nếu chưa có. `onProgress(đã xong, tổng số)` cho UI hiển thị.
Future<TtsPaths> stageTtsAssets({void Function(int done, int total)? onProgress}) =>
    impl.stageTtsAssetsImpl(onProgress: onProgress);

/// Xoá bản đã stage (dùng khi đổi giọng hoặc sửa model trong assets).
Future<void> clearStagedTts() => impl.clearStagedTtsImpl();
