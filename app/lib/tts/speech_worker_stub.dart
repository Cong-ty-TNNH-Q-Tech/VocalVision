/// Bản stub SpeechWorker cho Flutter Web (sherpa-onnx FFI không hỗ trợ trên Web).
library;

import 'speech_worker_types.dart';
import 'tts_assets.dart';

class SpeechWorker implements SpeechSynthesizer {
  SpeechWorker._();

  @override
  int get sampleRate => 24000;

  @override
  bool get healthy => false;

  static Future<SpeechWorker> start(TtsPaths paths, {int threads = 2}) =>
      Future.error(UnsupportedError('sherpa-onnx FFI không hỗ trợ trên Web'));

  @override
  Future<SynthesizedAudio> synthesize(String text, {double speed = 1.0}) =>
      Future.error(UnsupportedError('sherpa-onnx FFI không hỗ trợ trên Web'));

  @override
  void cancelPending() {}

  @override
  Future<void> dispose() async {}
}
