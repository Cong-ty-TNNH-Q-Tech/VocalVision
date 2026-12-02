/// Phân tích độ sáng khung hình (YUV/RGBA Luma) & điều khiển bật/tắt đèn Flash
/// tự động ban đêm có ngưỡng trễ (hysteresis + anti-flicker) để tránh nhấp nháy.
library;

import 'dart:math' as math;

import 'preprocess.dart';

/// Chế độ đèn Flash trợ sáng ban đêm.
enum TorchMode {
  /// Tự động bật khi trời tối (Luma camera / cảm biến ánh sáng) và tắt khi đủ sáng.
  auto,

  /// Luôn bật đèn pin (FlashMode.torch) khi đang quét bằng camera sau.
  on,

  /// Tắt hoàn toàn.
  off;

  static TorchMode parse(String? raw) => switch (raw) {
    'on' => TorchMode.on,
    'off' => TorchMode.off,
    _ => TorchMode.auto,
  };
}

/// Ước lượng độ sáng trung bình (0.0..255.0) của [frame] bằng cách lấy mẫu thưa
/// ~16x16 điểm ảnh (không cấp phát bộ nhớ, chạy < 0.05 ms mỗi khung).
double estimateFrameLuma(RawFrame frame) {
  if (!frame.isUsable) return 128.0;
  final w = frame.width;
  final h = frame.height;
  final stepX = math.max(1, w ~/ 16);
  final stepY = math.max(1, h ~/ 16);

  var sum = 0;
  var count = 0;
  final px = frame.pixels;

  if (frame.format == FrameFormat.nv21) {
    final yEnd = w * h;
    for (var y = stepY ~/ 2; y < h; y += stepY) {
      final row = y * w;
      if (row >= yEnd) break;
      for (var x = stepX ~/ 2; x < w; x += stepX) {
        final idx = row + x;
        if (idx >= yEnd || idx >= px.length) break;
        sum += px[idx];
        count++;
      }
    }
  } else {
    for (var y = stepY ~/ 2; y < h; y += stepY) {
      final rowBytes = y * w * 4;
      for (var x = stepX ~/ 2; x < w; x += stepX) {
        final idx = rowBytes + x * 4;
        if (idx + 2 >= px.length) break;
        final r = px[idx];
        final g = px[idx + 1];
        final b = px[idx + 2];
        // Rec.601 luma integer approximation
        sum += (77 * r + 150 * g + 29 * b) >> 8;
        count++;
      }
    }
  }

  return count == 0 ? 128.0 : sum / count;
}

/// Bộ điều khiển chống nhấp nháy đèn Flash ban đêm (Hysteresis + Debounce).
///
/// Khi flash bật lên làm ánh sáng phản xạ tăng lại vào camera, bộ đếm
/// `minOnMs` + ngưỡng tách biệt giữa bật (`darkLumaThreshold = 48`) và tắt
/// (`brightLumaThreshold = 155` hoặc cảm biến ánh sáng `brightLuxThreshold = 45`)
/// ngăn hiện tượng bật/tắt liên tục.
class AutoTorchController {
  AutoTorchController({
    this.darkLumaThreshold = 48.0,
    this.brightLumaThreshold = 155.0,
    this.darkLuxThreshold = 10.0,
    this.brightLuxThreshold = 45.0,
    this.darkHoldMs = 1500,
    this.brightHoldMs = 5000,
    this.minOnMs = 8000,
  });

  final double darkLumaThreshold;
  final double brightLumaThreshold;
  final double darkLuxThreshold;
  final double brightLuxThreshold;
  final int darkHoldMs;
  final int brightHoldMs;
  final int minOnMs;

  bool _torchOn = false;
  int? _darkSinceMs;
  int? _brightSinceMs;
  int _lastToggleMs = -100000;
  double lastLuma = 128.0;
  double? lastLux;

  bool get isTorchOn => _torchOn;

  /// Cập nhật trạng thái từ [luma] (0..255) và cảm biến [ambientLux] (nếu có).
  /// Trả về `true`/`false` nếu cần đổi trạng thái đèn Flash, hoặc `null` nếu giữ nguyên.
  bool? update({
    required double luma,
    double? ambientLux,
    required int tMs,
    required TorchMode mode,
  }) {
    lastLuma = luma;
    if (ambientLux != null) lastLux = ambientLux;

    switch (mode) {
      case TorchMode.on:
        _darkSinceMs = null;
        _brightSinceMs = null;
        if (!_torchOn) {
          _torchOn = true;
          _lastToggleMs = tMs;
          return true;
        }
        return null;
      case TorchMode.off:
        _darkSinceMs = null;
        _brightSinceMs = null;
        if (_torchOn) {
          _torchOn = false;
          _lastToggleMs = tMs;
          return false;
        }
        return null;
      case TorchMode.auto:
        if (!_torchOn) {
          _brightSinceMs = null;
          final isDark =
              (ambientLux != null && ambientLux <= darkLuxThreshold) ||
              luma <= darkLumaThreshold;
          if (!isDark) {
            _darkSinceMs = null;
            return null;
          }
          _darkSinceMs ??= tMs;
          if (tMs - _darkSinceMs! >= darkHoldMs) {
            _torchOn = true;
            _darkSinceMs = null;
            _brightSinceMs = null;
            _lastToggleMs = tMs;
            return true;
          }
          return null;
        }

        // Đèn đang bật: giữ tối thiểu minOnMs để tránh nhấp nháy do phản xạ ánh sáng.
        if (tMs - _lastToggleMs < minOnMs) {
          _brightSinceMs = null;
          return null;
        }
        final isBright = ambientLux != null
            ? (ambientLux >= brightLuxThreshold && luma >= 95.0)
            : (luma >= brightLumaThreshold);
        if (!isBright) {
          _brightSinceMs = null;
          return null;
        }
        _brightSinceMs ??= tMs;
        if (tMs - _brightSinceMs! >= brightHoldMs) {
          _torchOn = false;
          _darkSinceMs = null;
          _brightSinceMs = null;
          _lastToggleMs = tMs;
          return false;
        }
        return null;
    }
  }

  /// Đồng bộ lại trạng thái sau khi bật/tắt thủ công.
  void syncManualState(bool on, int tMs) {
    _torchOn = on;
    _darkSinceMs = null;
    _brightSinceMs = null;
    _lastToggleMs = tMs;
  }

  void reset() {
    _torchOn = false;
    _darkSinceMs = null;
    _brightSinceMs = null;
    _lastToggleMs = -100000;
    lastLuma = 128.0;
    lastLux = null;
  }
}
