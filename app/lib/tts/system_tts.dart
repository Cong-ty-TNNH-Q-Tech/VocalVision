/// Cầu nối gọi bộ máy **TextToSpeech hệ thống Android** (`android.speech.tts.TextToSpeech`)
/// thông qua `MethodChannel('vocal_vision/system_tts')` trong `MainActivity.kt`.
///
/// Lợi ích:
///  * Không cần thêm thư viện ngoài trong `pubspec.yaml` (tránh mọi xung đột
///    Gradle / NDK với `onnxruntime` và `sherpa_onnx`).
///  * Dùng phương thức `synthesizeToFile` của Android để trả về mảng byte WAV chuẩn
///    cho `SpeechService`, giúp giữ nguyên 100% cơ chế hàng đợi an toàn:
///    chen ngang khi có `CRITICAL`, bấm `Im lặng` cắt lời ngay, đếm lỗi loa,
///    và đo thời lượng phát thật.
///  * Trên Windows hoặc máy ảo Android chưa cài gói giọng tiếng Việt, hàm tự
///    trả về `null` để bộ tổng hợp lai (`HybridSpeechSynthesizer`) lùi về
///    `VieNeuComposer` / `SpeechWorker` (Piper VITS).
library;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';

import 'speech_worker.dart';

class SystemTtsClient {
  SystemTtsClient({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('vocal_vision/system_tts');

  final MethodChannel _channel;

  /// Kiểm tra máy Android hiện tại có sẵn giọng hệ thống cho `lang` (`vi` / `en`) không.
  Future<bool> isAvailable({String lang = 'vi'}) async {
    if (!_isAndroidPlatform) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('isAvailable', <String, Object>{
        'lang': lang,
      });
      return ok ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Yêu cầu hệ thống Android tổng hợp `text` thành WAV 16-bit.
  /// Trả về `null` nếu thiết bị không hỗ trợ hoặc đang chạy ngoài Android.
  Future<SynthesizedAudio?> trySynthesize(
    String text, {
    double speed = 0.85,
    String lang = 'vi',
  }) async {
    if (!_isAndroidPlatform) return null;
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'synthesizeToWav',
        <String, Object>{
          'text': trimmed,
          'speed': speed.clamp(0.45, 1.50),
          'lang': lang,
        },
      );
      if (res == null) return null;
      final rawWav = res['wav'];
      if (rawWav is! Uint8List || rawWav.length <= 44) return null;
      final sr = (res['sampleRate'] as num?)?.toInt() ?? 22050;
      final sec = (res['seconds'] as num?)?.toDouble() ??
          ((rawWav.length - 44) / 2.0 / sr);
      final synthMs = (res['synthMs'] as num?)?.toInt() ?? 0;
      return SynthesizedAudio(
        wav: rawWav,
        sampleRate: sr,
        seconds: sec,
        synthMs: synthMs,
      );
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    } catch (_) {
      return null;
    }
  }

  static bool get _isAndroidPlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
}
