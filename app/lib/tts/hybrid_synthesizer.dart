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
  return out.replaceAll(RegExp(r'\s+'), ' ').trim();
}

class HybridSpeechSynthesizer implements SpeechSynthesizer {
  HybridSpeechSynthesizer({
    required this.fallback,
    this.vieneu,
    SystemTtsClient? systemTts,
    this.mode = TtsEngineMode.auto,
    this.language = 'vi',
  }) : _systemTts = systemTts ?? SystemTtsClient();

  /// Bộ tổng hợp VITS nội bộ (`SpeechWorker` hoặc fake trong test).
  final SpeechSynthesizer fallback;

  /// Bộ ghép giọng đọc tự nhiên VieNeu-TTS đóng gói trong asset.
  final VieNeuComposer? vieneu;

  final SystemTtsClient _systemTts;

  TtsEngineMode mode;
  String language;

  /// Tên tầng thực tế vừa phát câu gần nhất (để hiển thị chẩn đoán).
  String lastBackendUsed = 'vieneu';

  bool _cancelled = false;

  @override
  int get sampleRate => vieneu?.sampleRate ?? fallback.sampleRate;

  @override
  bool get healthy => (vieneu != null) || fallback.healthy;

  bool get _isVietnamese => !language.toLowerCase().startsWith('en');

  @override
  Future<SynthesizedAudio> synthesize(String text, {double speed = 1.0}) async {
    _cancelled = false;
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      throw StateError('câu đọc rỗng');
    }

    // 1. Chế độ ưu tiên giọng Hệ thống Android (Google TTS)
    if (mode == TtsEngineMode.system) {
      final sysAudio = await _systemTts.trySynthesize(
        trimmed,
        speed: speed,
        lang: language,
      );
      if (_cancelled) throw const UtteranceCancelled();
      if (sysAudio != null) {
        lastBackendUsed = 'android-system';
        return sysAudio;
      }
      // Máy ảo chưa cài gói giọng tiếng Việt -> tự động lùi về VieNeu Neural
      if (_isVietnamese && vieneu != null) {
        final vnAudio = await vieneu!.synthesize(trimmed, speed: speed);
        if (vnAudio != null) {
          lastBackendUsed = 'vieneu';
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
        return vnAudio;
      }
      // Câu động ngoài kho từ vựng cố định -> thử giọng Hệ thống Android trước
      final sysAudio = await _systemTts.trySynthesize(
        trimmed,
        speed: speed,
        lang: language,
      );
      if (_cancelled) throw const UtteranceCancelled();
      if (sysAudio != null) {
        lastBackendUsed = 'android-system';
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
        return sysAudio;
      }
    }

    // 4. Tầng dự phòng cuối cùng: Offline VITS nội bộ (sherpa-onnx)
    if (fallback.healthy) {
      lastBackendUsed = 'piper-vits';
      final normalizedText = _isVietnamese ? normalizeViTextForTts(trimmed) : trimmed;
      return fallback.synthesize(normalizedText, speed: speed);
    }

    final sysAudio = await _systemTts.trySynthesize(
      trimmed,
      speed: speed,
      lang: language,
    );
    if (_cancelled) throw const UtteranceCancelled();
    if (sysAudio != null) {
      lastBackendUsed = 'android-system';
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
