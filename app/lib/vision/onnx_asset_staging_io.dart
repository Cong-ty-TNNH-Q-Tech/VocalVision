/// Bản IO giải nén model ONNX an toàn vào `getApplicationSupportDirectory()/onnx_models`
/// có khóa theo `assetKey`, ghi tệp tạm riêng và kiểm tra kích thước trước khi tái sử dụng.
library;

import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

final Map<String, Future<String>> _inFlight = <String, Future<String>>{};

Future<String> stageOnnxAssetImpl(String assetKey, {bool forceRefresh = false}) {
  final inflight = _inFlight[assetKey];
  if (inflight != null) return inflight;
  final f = _stageImpl(assetKey, forceRefresh: forceRefresh);
  _inFlight[assetKey] = f;
  return f.whenComplete(() {
    if (identical(_inFlight[assetKey], f)) {
      _inFlight.remove(assetKey);
    }
  });
}

Future<String> _stageImpl(String assetKey, {required bool forceRefresh}) async {
  final support = await getApplicationSupportDirectory();
  final dir = Directory('${support.path}${Platform.pathSeparator}onnx_models');
  await dir.create(recursive: true);

  final fileName = assetKey.split('/').last;
  final dest = File('${dir.path}${Platform.pathSeparator}$fileName');
  final sizeFile = File('${dest.path}.size');

  if (!forceRefresh && dest.existsSync() && sizeFile.existsSync()) {
    final expected = int.tryParse(sizeFile.readAsStringSync().trim());
    if (expected != null && expected > 0 && dest.lengthSync() == expected) {
      return dest.path;
    }
  }

  final data = await rootBundle.load(assetKey);
  final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  final tempFile = File('${dest.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');

  try {
    await tempFile.writeAsBytes(bytes, flush: true);
    try {
      await tempFile.rename(dest.path);
    } on FileSystemException {
      if (await dest.exists()) {
        await dest.delete();
      }
      await tempFile.rename(dest.path);
    }
    await sizeFile.writeAsString('${bytes.length}', flush: true);
    return dest.path;
  } catch (e) {
    try {
      if (await tempFile.exists()) await tempFile.delete();
    } catch (_) {}
    rethrow;
  }
}
