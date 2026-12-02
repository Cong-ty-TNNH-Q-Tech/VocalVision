/// Bản stub cho Flutter Web (Piper FFI không chạy trên Web; fallback về VieNeu).
library;

import 'tts_assets.dart';

Future<TtsPaths> stageTtsAssetsImpl({void Function(int done, int total)? onProgress}) =>
    Future.error(UnsupportedError('Piper FFI TTS không hỗ trợ trên Web'));

Future<void> clearStagedTtsImpl() async {}
