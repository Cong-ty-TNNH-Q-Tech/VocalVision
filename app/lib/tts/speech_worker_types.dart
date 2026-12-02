/// Kiểu dữ liệu và giao diện chung cho các bộ tổng hợp giọng nói (thuần Dart).
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// Kết quả một lần tổng hợp: WAV 16-bit mono sẵn cho audioplayers.
class SynthesizedAudio {
  const SynthesizedAudio({
    required this.wav,
    required this.sampleRate,
    required this.seconds,
    required this.synthMs,
  });

  final Uint8List wav;
  final int sampleRate;

  /// Độ dài phát thật - dùng để ước lượng ngân sách lời nói tiếp theo.
  final double seconds;
  final int synthMs;
}

/// Câu bị hủy vì chen ngang hoặc vì người dùng tắt tiếng - KHÔNG phải lỗi.
class UtteranceCancelled implements Exception {
  const UtteranceCancelled();

  @override
  String toString() => 'UtteranceCancelled: câu đọc đã bị hủy';
}

/// Hợp đồng của một bộ tổng hợp giọng nói.
abstract interface class SpeechSynthesizer {
  /// Tần số lấy mẫu của giọng, để tính ngân sách thời lượng câu tiếp theo.
  int get sampleRate;

  /// `false` ngay khi bộ tổng hợp không còn khả năng trả lời (isolate chết, đã
  /// dispose).
  bool get healthy;

  Future<SynthesizedAudio> synthesize(String text, {double speed = 1.0});

  /// Hủy mọi câu đang chờ (CRITICAL chen ngang, người dùng tắt tiếng).
  void cancelPending();

  Future<void> dispose();
}

/// Ô chứa cờ "isolate đã chết".
class SynthHealth {
  bool dead = false;
}

/// Quy đổi tốc độ người dùng chọn (0.5x..1.4x, mặc định ~0.85x) sang tham số
/// `speed` thực tế của VITS (`vi_VN-vais1000-medium`).
double effectiveVitsSpeed(double userSpeed) {
  final clamped = userSpeed.clamp(0.45, 1.5);
  const baseAtOne = 0.74;
  if (clamped <= 1.0) {
    return (baseAtOne * math.pow(clamped, 1.65)).clamp(0.22, 1.2);
  }
  return (baseAtOne * math.pow(clamped, 1.25)).clamp(0.22, 1.35);
}

/// Quy đổi tốc độ người dùng sang khoảng nghỉ giữa các mệnh đề (`silenceScale`).
double effectiveSilenceScale(double userSpeed) {
  final clamped = userSpeed.clamp(0.45, 1.5);
  return (1.15 / clamped).clamp(0.75, 2.4);
}
