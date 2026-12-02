/// Bản IO giải nén asset giọng Piper từ asset bundle ra thư mục hỗ trợ của hệ thống.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

import 'tts_assets.dart';

const String _assetPrefix = 'assets/tts/';

String _join(String a, String b) => '$a${Platform.pathSeparator}$b';

String _relPath(String assetKey) => assetKey.substring(_assetPrefix.length);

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

Future<TtsPaths> stageTtsAssetsImpl({void Function(int done, int total)? onProgress}) async {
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
    final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    await target.writeAsBytes(bytes, flush: true);
    sizes[rel] = bytes.length;
    done++;
    onProgress?.call(done, kTtsAssets.length);
  }

  await stamp.writeAsString(jsonEncode({'voice': kVoiceName, 'files': sizes}));
  return paths;
}

Future<void> clearStagedTtsImpl() async {
  final support = await getApplicationSupportDirectory();
  final dir = Directory(_join(support.path, 'tts-$kVoiceName'));
  if (dir.existsSync()) await dir.delete(recursive: true);
}
