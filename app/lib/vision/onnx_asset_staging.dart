/// Giải nén model ONNX từ Flutter asset ra thư mục bền vững trên thiết bị
/// trước khi tạo `OrtSession` (tránh lỗi race-condition và dọn cache của plugin).
library;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

import 'onnx_asset_staging_stub.dart'
    if (dart.library.io) 'onnx_asset_staging_io.dart' as impl;

/// Trả về đường dẫn tệp model đã sẵn sàng cho ONNX Runtime (hoặc `assetKey` trên Web).
Future<String> stageOnnxAsset(String assetKey, {bool forceRefresh = false}) =>
    impl.stageOnnxAssetImpl(assetKey, forceRefresh: forceRefresh);

/// Tạo `OrtSession` từ asset model đã được stage an toàn; nếu mở phiên thất bại
/// do tệp trên đĩa từng bị hỏng thì tự giải nén lại 1 lần.
Future<OrtSession> createOrtSessionFromStagedAsset(
  OnnxRuntime ort,
  String assetKey, {
  OrtSessionOptions? options,
}) async {
  var modelPath = await stageOnnxAsset(assetKey);
  try {
    return await ort.createSession(modelPath, options: options);
  } catch (e) {
    if (kIsWeb) rethrow;
    if (e is PlatformException &&
        const {
          'SESSION_OPTIONS_ERROR',
          'INVALID_PROVIDER',
          'PROVIDER_ERROR',
          'ENV_NOT_INITIALIZED',
        }.contains(e.code)) {
      rethrow;
    }
    modelPath = await stageOnnxAsset(assetKey, forceRefresh: true);
    return await ort.createSession(modelPath, options: options);
  }
}
