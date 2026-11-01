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

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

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
  // en_dict: espeak-ng nạp `en` làm bản dự phòng cho âm tiết lạ. Thiếu nó thì mỗi
  // câu nói in một dòng lỗi "Can't read dictionary file" vào stderr, và chế độ
  // tiếng Anh trong Cài đặt không nói được.
  'assets/tts/espeak-ng-data/en_dict',
  'assets/tts/espeak-ng-data/lang/aav/vi',
  'assets/tts/espeak-ng-data/lang/aav/vi-VN-x-central',
  'assets/tts/espeak-ng-data/lang/aav/vi-VN-x-south',
  'assets/tts/espeak-ng-data/lang/gmw/en',
  'assets/tts/espeak-ng-data/lang/gmw/en-US',
];

/// Prefix chung bị cắt khi ghi ra đĩa.
const String _assetPrefix = 'assets/tts/';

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

String _join(String a, String b) => '$a${Platform.pathSeparator}$b';

String _relPath(String assetKey) => assetKey.substring(_assetPrefix.length);

/// `true` nếu **mọi file mà app đòi hiện tại** đã có trên đĩa đúng dung lượng.
///
/// Duyệt theo `kTtsAssets` chứ không theo manifest: nếu chỉ tin manifest thì thêm
/// một file mới (như `en_dict`) sẽ bị ẩn sau manifest cũ vẫn hợp lệ, và đĩa sẽ
/// thiếu file đó mãi mãi.
bool _matchesManifest(String root, Map<String, dynamic> files) {
  if (files.length != kTtsAssets.length) return false;
  for (final key in kTtsAssets) {
    final rel = _relPath(key);
    final f = File(_join(root, rel));
    if (!f.existsSync()) return false;
    if (f.lengthSync() != files[rel]) return false;
  }
  return true;
}

/// Copy asset ra đĩa nếu chưa có. `onProgress(đã xong, tổng số)` cho UI hiển thị.
///
/// Ném `StateError` kèm mô tả nếu asset thiếu trong bundle - thà báo rõ còn hơn
/// để TTS im lặng giữa đường.
Future<TtsPaths> stageTtsAssets({void Function(int done, int total)? onProgress}) async {
  final support = await getApplicationSupportDirectory();
  final root = _join(support.path, 'tts-$kVoiceName');
  final dir = Directory(root);
  await dir.create(recursive: true);

  final model = _join(root, '$kVoiceName.onnx');
  final tokens = _join(root, '$kVoiceName.tokens.txt');
  final dataDir = _join(root, 'espeak-ng-data');
  final paths = TtsPaths(root: root, model: model, tokens: tokens, dataDir: dataDir);

  final stamp = File(_join(root, '.staged.json'));
  if (stamp.existsSync()) {
    try {
      final manifest = jsonDecode(stamp.readAsStringSync()) as Map<String, dynamic>;
      if (manifest['voice'] == kVoiceName &&
          _matchesManifest(root, manifest['files'] as Map<String, dynamic>)) {
        onProgress?.call(kTtsAssets.length, kTtsAssets.length);
        return paths;
      }
    } on FormatException {
      // manifest hỏng -> stage lại từ đầu
    }
  }

  final sizes = <String, int>{};
  var done = 0;
  for (final key in kTtsAssets) {
    final rel = _relPath(key);
    final target = File(_join(root, rel));
    await target.parent.create(recursive: true);
    final ByteData data;
    try {
      data = await rootBundle.load(key);
    } catch (e) {
      throw StateError('asset $key không có trong bundle - chạy '
          'python app/tool/stage_app_assets.py rồi build lại app ($e)');
    }
    // PHẢI cắt theo offsetInBytes/lengthInBytes: `ByteData` có thể là một CỬA SỔ
    // nhìn vào buffer lớn hơn (asset bundle ghép nhiều tài sản). Ghi nguyên
    // `data.buffer` là file 63 MB trên đĩa lệch nội dung, sherpa nạp hỏng và TTS
    // câm - mà manifest chỉ so độ dài nên không phát hiện ra.
    final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    await target.writeAsBytes(bytes, flush: true);
    sizes[rel] = bytes.length;
    done++;
    onProgress?.call(done, kTtsAssets.length);
  }

  // ghi manifest sau cùng: dở dang thì lần sau stage lại, không bao giờ tin
  // manifest của lần trước khi file chưa đủ
  await stamp.writeAsString(jsonEncode({'voice': kVoiceName, 'files': sizes}));
  return paths;
}

/// Xoá bản đã stage (dùng khi đổi giọng hoặc sửa model trong assets).
Future<void> clearStagedTts() async {
  final support = await getApplicationSupportDirectory();
  final dir = Directory(_join(support.path, 'tts-$kVoiceName'));
  if (dir.existsSync()) await dir.delete(recursive: true);
}
