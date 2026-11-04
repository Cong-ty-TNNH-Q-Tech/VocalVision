/// Bộ tổng hợp giọng nói lai 3 tầng đóng gói hoàn toàn ở Frontend (`HybridSpeechSynthesizer`):
///
///  1. **Tầng 1 — VieNeu-TTS v3 Turbo (`VieNeuComposer`)**:
///     Giọng đọc tự nhiên chuẩn người thật (Ngọc Huyền) đóng gói sẵn trong
///     `assets/tts/vieneu_voicepack.bin`. Ghép được 100% tổ hợp câu cảnh báo và
///     tóm tắt của `phrasing.dart` + toàn bộ câu hướng dẫn cố định với độ trễ ~1 ms
///     và thuật toán kéo giãn tốc độ giữ nguyên cao độ (**WSOLA**).
///  2. **Tầng 2 — Hệ thống Android (`SystemTtsClient`)**:
///     Gọi trực tiếp `android.speech.tts.TextToSpeech` (Google Speech Services)
///     qua `MethodChannel` trong `MainActivity.kt` cho các câu động (chẩn đoán
///     FPS, tiếng Anh) hoặc khi người dùng chọn ưu tiên Giọng Hệ thống.
///  3. **Tầng 3 — Offline VITS nội bộ (`SpeechWorker` / `sherpa_onnx`)**:
///     Đường dự phòng ngoại tuyến tuyệt đối khi máy ảo Android chưa cài gói giọng
///     tiếng Việt và câu cần đọc nằm ngoài kho từ vựng cố định.
library;

import 'dart:async';

import 'speech_worker.dart';
import 'system_tts.dart';
import 'tts_cache.dart';
import 'vieneu_composer.dart';

/// Chế độ giọng đọc cho phép người dùng chọn ngay trong màn Cài đặt.
enum TtsEngineMode {
  /// Mặc định khuyến nghị: VieNeu Neural cho toàn bộ cảnh báo/hướng dẫn tiếng Việt
  /// + Hệ thống Android / VITS nội bộ cho câu động.
  auto,

  /// Ưu tiên giọng hệ thống Android (Google TTS); tự lùi về VieNeu nếu máy ảo thiếu giọng.
  system,

  /// Dùng thuần mô hình VITS nội bộ (`sherpa_onnx`) đã tinh chỉnh chống méo âm.
  piper;

  static TtsEngineMode parse(String? raw) => switch (raw) {
    'system' => TtsEngineMode.system,
    'piper' => TtsEngineMode.piper,
    _ => TtsEngineMode.auto,
  };
}

const Map<String, String> ttsEngineModeLabel = <String, String>{
  'auto': 'VieNeu Neural (Tự nhiên - Khuyến nghị)',
  'system': 'Giọng Hệ thống Android (Google TTS)',
  'piper': 'Offline VITS nội bộ (Cơ bản)',
};

/// Chuẩn hóa câu tiếng Việt trước khi đưa vào `espeak-ng` (VITS) để tránh đánh
/// vần chữ cái tiếng Anh hoặc đọc sai số thập phân.
String normalizeViTextForTts(String text) {
  var out = text;
  // Số thập phân kiểu 0.85x hoặc 1.5 m -> 0 phẩy 85 lần
  out = out.replaceAllMapped(
    RegExp(r'(\d+)[.,](\d+)\s*x\b', caseSensitive: false),
    (m) => '${m[1]} phẩy ${m[2]} lần',
  );
  out = out.replaceAllMapped(
    RegExp(r'(\d+)[.,](\d+)'),
    (m) => '${m[1]} phẩy ${m[2]}',
  );
  out = out.replaceAllMapped(
    RegExp(r'\b(\d+)\s*-\s*(\d+)\s*%'),
    (m) => 'từ ${m[1]} đến ${m[2]} phần trăm',
  );
  out = out.replaceAll('%', ' phần trăm ');
  out = out.replaceAll(RegExp(r'\bfps\b', caseSensitive: false), 'khung hình mỗi giây');
  out = out.replaceAll(RegExp(r'\bms\b', caseSensitive: false), 'mi li giây');

  // Chuẩn hóa phát âm tự nhiên các từ mượn và đơn vị đo trong Objects365 cho tiếng Việt
  out = out.replaceAll(RegExp(r'\blaptop\b', caseSensitive: false), 'láp tóp');
  out = out.replaceAll(RegExp(r'\bsuv\b', caseSensitive: false), 'ét u vê');
  out = out.replaceAll(RegExp(r'\brouter\b', caseSensitive: false), 'ru tơ');
  out = out.replaceAll(RegExp(r'\bmodem\b', caseSensitive: false), 'mô đem');
  out = out.replaceAll(RegExp(r'\bmicrô\b|\bmicro\b', caseSensitive: false), 'mi crô');
  out = out.replaceAll(RegExp(r'\bkaraoke\b', caseSensitive: false), 'ka ra ô kê');
  out = out.replaceAll(RegExp(r'\bf1\b', caseSensitive: false), 'ép một');
  out = out.replaceAll(RegExp(r'\bcd\b', caseSensitive: false), 'đĩa xê đê');
  out = out.replaceAll(RegExp(r'\bcm\b', caseSensitive: false), 'xăng ti mét');
  out = out.replaceAll(RegExp(r'\bmm\b', caseSensitive: false), 'mi li mét');

  return out.replaceAll(RegExp(r'\s+'), ' ').trim();
}

class HybridSpeechSynthesizer implements SpeechSynthesizer {
  HybridSpeechSynthesizer({
    required this.fallback,
    this.vieneu,
    SystemTtsClient? systemTts,
    this.mode = TtsEngineMode.auto,
    this.language = 'vi',
    TtsAudioCache? cache,
  }) : _systemTts = systemTts ?? SystemTtsClient(),
       cache = cache ?? TtsAudioCache();

  /// Bộ tổng hợp VITS nội bộ (`SpeechWorker` hoặc fake trong test).
  final SpeechSynthesizer fallback;

  /// Bộ ghép giọng đọc tự nhiên VieNeu-TTS đóng gói trong asset.
  final VieNeuComposer? vieneu;

  final SystemTtsClient _systemTts;

  /// Bộ nhớ đệm âm thanh RAM Zero-Latency cho 365 lớp Objects365.
  final TtsAudioCache cache;

  TtsEngineMode mode;
  String language;

  /// Tên tầng thực tế vừa phát câu gần nhất (để hiển thị chẩn đoán).
  String lastBackendUsed = 'vieneu';

  /// Cờ báo câu vừa rồi có được lấy tức thì từ Zero-Latency RAM Cache hay không.
  bool lastFromCache = false;

  /// Số lần trúng cache trong phiên.
  int get cacheHits => cache.hits;

  bool _cancelled = false;

  @override
  int get sampleRate => vieneu?.sampleRate ?? fallback.sampleRate;

  @override
  bool get healthy => (vieneu != null) || fallback.healthy;

  bool get _isVietnamese => !language.toLowerCase().startsWith('en');

  /// Khởi động nạp trước các câu cảnh báo vật thể thông dụng Objects365 vào RAM Cache.
  Future<void> prewarmObjects365Async({double speed = 0.85}) async {
    if (mode == TtsEngineMode.auto && _isVietnamese) {
      const corePhrases = <String>[
        'Cẩn thận. Điện thoại phía trước, rất gần.',
        'Cẩn thận. Con chuột phía trước, rất gần.',
        'Cẩn thận. Chìa khoá phía trước, rất gần.',
        'Cẩn thận. Laptop phía trước, rất gần.',
        'Cẩn thận. Cái cốc phía trước, rất gần.',
        'Cẩn thận. Bàn phím phía trước, rất gần.',
        'Cẩn thận. Tủ lạnh phía trước, cách hai bước.',
        'Cẩn thận. Chậu cây phía trước, rất gần.',
        'Cẩn thận. Bàn làm việc phía trước, cách hai bước.',
        'Cẩn thận. Cái chai phía trước, rất gần.',
        'Cẩn thận. Ví tiền phía trước, rất gần.',
        'Cẩn thận. Bình chữa cháy phía trước, rất gần.',
      ];
      for (final p in corePhrases) {
        if (!cache.contains(p, speed, language)) {
          try {
            await synthesize(p, speed: speed);
          } catch (_) {}
        }
      }
    }
  }

  @override
  Future<SynthesizedAudio> synthesize(String text, {double speed = 1.0}) async {
    _cancelled = false;
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      throw StateError('câu đọc rỗng');
    }

    // 0. Kiểm tra Zero-Latency RAM Cache (0ms độ trễ)
    final cached = cache.get(trimmed, speed, language);
    if (cached != null) {
      lastBackendUsed = 'cache-${cached.originBackend}';
      lastFromCache = true;
      return cached.audio;
    }
    lastFromCache = false;

    SynthesizedAudio audio;

    // 1. Chế độ ưu tiên giọng Hệ thống Android (Google TTS)
    if (mode == TtsEngineMode.system) {
      final normalized = _isVietnamese ? normalizeViTextForTts(trimmed) : trimmed;
      final sysAudio = await _systemTts.trySynthesize(
        normalized,
        speed: speed,
        lang: language,
      );
      if (_cancelled) throw const UtteranceCancelled();
      if (sysAudio != null) {
        lastBackendUsed = 'android-system';
        cache.put(trimmed, speed, language, sysAudio, lastBackendUsed);
        return sysAudio;
      }
      // Máy ảo chưa cài gói giọng tiếng Việt -> tự động lùi về VieNeu Neural
      if (_isVietnamese && vieneu != null) {
        final vnAudio = await vieneu!.synthesize(trimmed, speed: speed);
        if (vnAudio != null) {
          lastBackendUsed = 'vieneu';
          cache.put(trimmed, speed, language, vnAudio, lastBackendUsed);
          return vnAudio;
        }
      }
    }

    // 2. Chế độ mặc định (Auto): ưu tiên VieNeu Neural (0ms trễ, giọng người thật)
    if (mode == TtsEngineMode.auto && _isVietnamese && vieneu != null) {
      final vnAudio = await vieneu!.synthesize(trimmed, speed: speed);
      if (_cancelled) throw const UtteranceCancelled();
      if (vnAudio != null) {
        lastBackendUsed = 'vieneu';
        cache.put(trimmed, speed, language, vnAudio, lastBackendUsed);
        return vnAudio;
      }
      // Câu động ngoài kho từ vựng cố định -> thử giọng Hệ thống Android trước
      final normalized = normalizeViTextForTts(trimmed);
      final sysAudio = await _systemTts.trySynthesize(
        normalized,
        speed: speed,
        lang: language,
      );
      if (_cancelled) throw const UtteranceCancelled();
      if (sysAudio != null) {
        lastBackendUsed = 'android-system';
        cache.put(trimmed, speed, language, sysAudio, lastBackendUsed);
        return sysAudio;
      }
    }

    // 3. Tiếng Anh ở chế độ Auto: thử giọng Hệ thống Android trước khi về VITS
    if (mode == TtsEngineMode.auto && !_isVietnamese) {
      final sysAudio = await _systemTts.trySynthesize(
        trimmed,
        speed: speed,
        lang: language,
      );
      if (_cancelled) throw const UtteranceCancelled();
      if (sysAudio != null) {
        lastBackendUsed = 'android-system';
        cache.put(trimmed, speed, language, sysAudio, lastBackendUsed);
        return sysAudio;
      }
    }

    // 4. Tầng dự phòng cuối cùng: Offline VITS nội bộ (sherpa-onnx)
    if (fallback.healthy) {
      lastBackendUsed = 'piper-vits';
      final normalizedText = _isVietnamese ? normalizeViTextForTts(trimmed) : trimmed;
      audio = await fallback.synthesize(normalizedText, speed: speed);
      cache.put(trimmed, speed, language, audio, lastBackendUsed);
      return audio;
    }

    final normalized = _isVietnamese ? normalizeViTextForTts(trimmed) : trimmed;
    final sysAudio = await _systemTts.trySynthesize(
      normalized,
      speed: speed,
      lang: language,
    );
    if (_cancelled) throw const UtteranceCancelled();
    if (sysAudio != null) {
      lastBackendUsed = 'android-system';
      cache.put(trimmed, speed, language, sysAudio, lastBackendUsed);
      return sysAudio;
    }

    throw StateError('Tầng VITS đã dừng và không còn tầng nào khác tổng hợp được câu này');
  }

  @override
  void cancelPending() {
    _cancelled = true;
    fallback.cancelPending();
  }

  @override
  Future<void> dispose() => fallback.dispose();
}
