/// Đóng gói PCM float 32-bit thành WAV 16-bit mono trong bộ nhớ + bộ kéo giãn
/// thời lượng giữ nguyên cao độ (WSOLA) và giải mã G.711 u-law.
///
/// sherpa-onnx và bộ ghép VieNeu trả về `Float32List` (dải -1..1) còn các bộ
/// phát sóng của Flutter (audioplayers) ăn file WAV/PCM. Làm trong bộ nhớ để
/// khỏi ghi đĩa cho mỗi câu cảnh báo - CRITICAL cần lên tiếng càng sớm càng tốt.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// Dung lượng header WAV theo chuẩn RIFF PCM.
const int _headerBytes = 44;

/// Số mẫu tối đa một câu chứa được (12 âm tiết * ~0.25 s * 22050 Hz ~ 66k).
/// Dùng để ước lượng trước bộ nhớ, không phải giới hạn cứng.
const int kMaxSamplesPerUtterance = 200000;

/// Ghi little-endian thủ công, ByteData mặc định là big-endian.
void _putLE16(ByteData d, int at, int v) => d.setUint16(at, v, Endian.little);
void _putLE32(ByteData d, int at, int v) => d.setUint32(at, v, Endian.little);

/// Biến đổi mẫu float sang int16 với giới hạn cứng, tránh giá trị NaN lọt vào
/// làm rè cả câu.
int _toPcm16(double v) {
  if (v.isNaN) return 0;
  final s = (v < -1.0 ? -1.0 : (v > 1.0 ? 1.0 : v)) * 32767.0;
  return s.round().clamp(-32768, 32767);
}

/// WAV 16-bit mono, không nén. Trả về `Uint8List` sẵn cho BytesSource.
Uint8List encodeWav16(Float32List samples, int sampleRate) {
  final byteRate = sampleRate * 2; // 1 kênh * 2 byte
  final dataSize = samples.length * 2;
  final out = Uint8List(_headerBytes + dataSize);
  final d = ByteData.view(out.buffer);

  void fourcc(int at, String s) {
    for (var i = 0; i < 4; i++) {
      out[at + i] = s.codeUnitAt(i);
    }
  }

  fourcc(0, 'RIFF');
  _putLE32(d, 4, 36 + dataSize); // kích thước file trừ 8 byte đầu
  fourcc(8, 'WAVE');
  fourcc(12, 'fmt ');
  _putLE32(d, 16, 16); // độ dài fmt chunk
  _putLE16(d, 20, 1); // PCM không nén
  _putLE16(d, 22, 1); // mono
  _putLE32(d, 24, sampleRate);
  _putLE32(d, 28, byteRate);
  _putLE16(d, 32, 2); // block align
  _putLE16(d, 34, 16); // bits per sample
  fourcc(36, 'data');
  _putLE32(d, 40, dataSize);

  var at = _headerBytes;
  for (final s in samples) {
    _putLE16(d, at, _toPcm16(s));
    at += 2;
  }
  return out;
}

/// Đỉnh biên độ tuyệt đối - dùng để chuẩn hoá giọng nói nhỏ/bất thường.
double peakAbs(Float32List samples) {
  var peak = 0.0;
  for (final s in samples) {
    final a = s.abs();
    if (a > peak) peak = a;
  }
  return peak;
}

/// Kéo đỉnh biên độ về `target`; mẫu vẫn được cắt cứng ở ±1 khi ghi int16.
Float32List normalize(Float32List samples, {double target = 0.95}) {
  final peak = peakAbs(samples);
  if (peak <= 1e-6) return samples;
  final gain = target / peak;
  if (gain < 1.0 && gain > 0.999) return samples;
  final out = Float32List(samples.length);
  for (var i = 0; i < samples.length; i++) {
    final v = samples[i] * gain;
    out[i] = v < -1.0 ? -1.0 : (v > 1.0 ? 1.0 : v);
  }
  return out;
}

/// Bảng tra giải mã 8-bit sign-magnitude u-law (`mu = 255.0`) sang float32.
final Float32List _ulawTable = (() {
  const mu = 255.0;
  final log1pMu = math.log(1.0 + mu);
  final table = Float32List(256);
  for (var b = 0; b < 256; b++) {
    final sign = (b & 0x80) != 0 ? -1.0 : 1.0;
    final quant = (b & 0x7F) / 127.0;
    final mag = (math.exp(quant * log1pMu) - 1.0) / mu;
    table[b] = sign * mag;
  }
  return table;
})();

/// Giải mã đoạn u-law 8-bit từ `blob` sang mẫu `Float32List`.
Float32List decodeUlawSignMag(Uint8List blob, int offset, int length) {
  final end = (offset + length).clamp(0, blob.length);
  final start = offset.clamp(0, end);
  final n = end - start;
  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    out[i] = _ulawTable[blob[start + i]];
  }
  return out;
}

/// Thay đổi tốc độ đọc (`speed`: `0.5x..1.5x`) bằng thuật toán **WSOLA**
/// (Waveform Similarity Overlap-Add) giữ nguyên cao độ giọng nói (không bị trầm
/// ồm khi đọc chậm hay méo giọng sóc chuột khi đọc nhanh).
Float32List stretchAudio(Float32List input, int sampleRate, double speed) {
  final rate = speed.clamp(0.45, 1.60);
  if ((rate - 1.0).abs() < 0.03 || input.length < 512) {
    return input;
  }

  final winLen = ((sampleRate * 0.028).round() & ~1).clamp(128, 2048);
  final hopOut = winLen ~/ 2;
  final hopIn = math.max(1, (hopOut * rate).round());
  final searchRadius = (sampleRate * 0.007).round().clamp(16, hopOut ~/ 2);

  final outLen = math.max(winLen, (input.length / rate).round());
  final out = Float32List(outLen);
  final norm = Float32List(outLen);

  // Cửa sổ Hann giúp tổng chồng lấp (overlap-add) có biên độ bằng 1.0
  final window = Float32List(winLen);
  for (var i = 0; i < winLen; i++) {
    window[i] = 0.5 * (1.0 - math.cos((2.0 * math.pi * i) / winLen));
  }

  var inPos = 0;
  var outPos = 0;

  while (outPos + winLen <= outLen && inPos + winLen <= input.length) {
    var bestIn = inPos;
    if (outPos > 0) {
      final minCand = math.max(0, inPos - searchRadius);
      final maxCand = math.min(input.length - winLen, inPos + searchRadius);
      var bestCorr = -1e30;
      // Tìm pha trùng khớp nhất với phần đuôi đã ghi trong `out`
      const step = 2;
      final overlapCheck = math.min(hopOut, 160);
      for (var cand = minCand; cand <= maxCand; cand += step) {
        var corr = 0.0;
        for (var k = 0; k < overlapCheck; k += 2) {
          corr += out[outPos + k] * input[cand + k];
        }
        if (corr > bestCorr) {
          bestCorr = corr;
          bestIn = cand;
        }
      }
    }

    for (var i = 0; i < winLen; i++) {
      final w = window[i];
      out[outPos + i] += input[bestIn + i] * w;
      norm[outPos + i] += w;
    }

    inPos = bestIn + hopIn;
    outPos += hopOut;
  }

  for (var i = 0; i < outLen; i++) {
    final w = norm[i];
    if (w > 1e-4) {
      final v = out[i] / w;
      out[i] = v < -1.0 ? -1.0 : (v > 1.0 ? 1.0 : v);
    }
  }
  return out;
}
