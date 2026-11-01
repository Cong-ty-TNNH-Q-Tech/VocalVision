/// Đóng gói PCM float 32-bit thành WAV 16-bit mono trong bộ nhớ.
///
/// sherpa-onnx trả về `Float32List` (dải -1..1) còn các phát sóng của Flutter
/// (audioplayers) ăn file WAV/PCM. Làm trong bộ nhớ để khỏi ghi đĩa cho mỗi câu
/// cảnh báo - CRITICAL cần lên tiếng càng sớm càng tốt.
library;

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
