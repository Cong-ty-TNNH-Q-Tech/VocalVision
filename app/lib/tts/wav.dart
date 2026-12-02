/// Đóng gói PCM float 32-bit thành WAV 16-bit (mono & stereo 3D) trong bộ nhớ +
/// bộ kéo giãn thời lượng giữ nguyên cao độ (WSOLA), giải mã G.711 u-law và
/// tổng hợp âm thanh không gian 3D (Binaural Radar Sonar).
///
/// sherpa-onnx và bộ ghép VieNeu trả về `Float32List` (dải -1..1) còn các bộ
/// phát sóng của Flutter (audioplayers) ăn file WAV/PCM. Làm trong bộ nhớ để
/// khỏi ghi đĩa cho mỗi câu cảnh báo - CRITICAL cần lên tiếng càng sớm càng tốt.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import '../engine/geometry.dart';
import '../engine/risk.dart';
import 'compute_runner.dart';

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
    d.setInt16(at, _toPcm16(s), Endian.little);
    at += 2;
  }
  return out;
}

/// WAV 16-bit Stereo (2 kênh Trái/Phải đan xen), dùng cho âm thanh không gian 3D.
Uint8List encodeWav16Stereo(Float32List left, Float32List right, int sampleRate) {
  final frames = math.min(left.length, right.length);
  final byteRate = sampleRate * 4; // 2 kênh * 2 byte
  final dataSize = frames * 4;
  final out = Uint8List(_headerBytes + dataSize);
  final d = ByteData.view(out.buffer);

  void fourcc(int at, String s) {
    for (var i = 0; i < 4; i++) {
      out[at + i] = s.codeUnitAt(i);
    }
  }

  fourcc(0, 'RIFF');
  _putLE32(d, 4, 36 + dataSize);
  fourcc(8, 'WAVE');
  fourcc(12, 'fmt ');
  _putLE32(d, 16, 16);
  _putLE16(d, 20, 1); // PCM
  _putLE16(d, 22, 2); // 2 kênh (Stereo)
  _putLE32(d, 24, sampleRate);
  _putLE32(d, 28, byteRate);
  _putLE16(d, 32, 4); // block align = 2 kênh * 2 byte
  _putLE16(d, 34, 16); // 16 bits/sample
  fourcc(36, 'data');
  _putLE32(d, 40, dataSize);

  var at = _headerBytes;
  for (var i = 0; i < frames; i++) {
    d.setInt16(at, _toPcm16(left[i]), Endian.little);
    d.setInt16(at + 2, _toPcm16(right[i]), Endian.little);
    at += 4;
  }
  return out;
}

/// Giải mã WAV (duyệt chunk RIFF fmt/data linh hoạt, hỗ trợ header có chunk phụ
/// và các định dạng 16-bit, 8-bit hoặc 32-bit float) về mono `Float32List` và `sampleRate`.
({Float32List samples, int sampleRate}) decodeWav16Mono(Uint8List wav) {
  if (wav.length < 12) {
    return (samples: Float32List(0), sampleRate: 16000);
  }
  final d = ByteData.sublistView(wav);
  // Kiểm tra FourCC 'RIFF' và 'WAVE'
  final isRiff = d.getUint32(0, Endian.big) == 0x52494646 &&
      d.getUint32(8, Endian.big) == 0x57415645;

  int channels = 1;
  int sampleRate = 16000;
  int bitsPerSample = 16;
  int audioFormat = 1; // 1 = PCM, 3 = IEEE float
  int? dataOffset;
  int dataLength = 0;

  if (isRiff) {
    int offset = 12;
    while (offset + 8 <= wav.length) {
      final chunkId = d.getUint32(offset, Endian.big);
      final chunkSize = d.getUint32(offset + 4, Endian.little);
      final chunkDataOffset = offset + 8;

      if (chunkId == 0x666D7420) {
        // Chunk 'fmt '
        if (chunkDataOffset + 16 <= wav.length) {
          audioFormat = d.getUint16(chunkDataOffset, Endian.little);
          channels = d.getUint16(chunkDataOffset + 2, Endian.little).clamp(1, 8);
          sampleRate = d.getUint32(chunkDataOffset + 4, Endian.little).clamp(8000, 96000);
          bitsPerSample = d.getUint16(chunkDataOffset + 14, Endian.little);
        }
      } else if (chunkId == 0x64617461) {
        // Chunk 'data'
        dataOffset = chunkDataOffset;
        dataLength = math.min(chunkSize, wav.length - dataOffset);
        break;
      }
      // Bước nhảy sang chunk kế tiếp (căn biên 2 byte chẵn theo chuẩn RIFF)
      offset += 8 + chunkSize + (chunkSize % 2);
    }
  }

  // Fallback nếu không tìm thấy chunk 'data' hợp lệ
  if (dataOffset == null) {
    if (wav.length >= _headerBytes) {
      channels = d.getUint16(22, Endian.little).clamp(1, 2);
      sampleRate = d.getUint32(24, Endian.little).clamp(8000, 96000);
      dataOffset = _headerBytes;
      dataLength = wav.length - _headerBytes;
    } else {
      return (samples: Float32List(0), sampleRate: sampleRate);
    }
  }

  final bytesPerSample = (bitsPerSample ~/ 8).clamp(1, 4);
  final frameBytes = bytesPerSample * channels;
  if (frameBytes == 0) return (samples: Float32List(0), sampleRate: sampleRate);

  final frames = dataLength ~/ frameBytes;
  final out = Float32List(frames);

  var at = dataOffset;
  if (bitsPerSample == 16 && (audioFormat == 1 || audioFormat == 0xFFFE)) {
    for (var i = 0; i < frames; i++) {
      if (channels == 1) {
        out[i] = d.getInt16(at, Endian.little) / 32768.0;
      } else {
        final l = d.getInt16(at, Endian.little) / 32768.0;
        final r = d.getInt16(at + 2, Endian.little) / 32768.0;
        out[i] = 0.5 * (l + r);
      }
      at += frameBytes;
    }
  } else if (bitsPerSample == 32 && audioFormat == 3) {
    for (var i = 0; i < frames; i++) {
      if (channels == 1) {
        out[i] = d.getFloat32(at, Endian.little);
      } else {
        final l = d.getFloat32(at, Endian.little);
        final r = d.getFloat32(at + 4, Endian.little);
        out[i] = 0.5 * (l + r);
      }
      at += frameBytes;
    }
  } else if (bitsPerSample == 8) {
    for (var i = 0; i < frames; i++) {
      if (channels == 1) {
        out[i] = (d.getUint8(at) - 128) / 128.0;
      } else {
        final l = (d.getUint8(at) - 128) / 128.0;
        final r = (d.getUint8(at + 1) - 128) / 128.0;
        out[i] = 0.5 * (l + r);
      }
      at += frameBytes;
    }
  } else {
    // Mặc định đọc 16-bit PCM
    for (var i = 0; i < frames; i++) {
      if (channels == 1) {
        out[i] = d.getInt16(at, Endian.little) / 32768.0;
      } else {
        final l = d.getInt16(at, Endian.little) / 32768.0;
        final r = d.getInt16(at + 2, Endian.little) / 32768.0;
        out[i] = 0.5 * (l + r);
      }
      at += frameBytes;
    }
  }
  return (samples: out, sampleRate: sampleRate);
}

/// Tạo một xung âm báo Sonar mượt (có cạnh lên cosine và tắt dần tự nhiên + họa
/// âm bậc hai để tai người định vị hướng trái/phải dễ hơn sóng sin thuần).
void _writeSonarTone(
  Float32List buf,
  int startSample,
  int lengthSamples,
  int sampleRate, {
  required double freqHz,
  required double gain,
}) {
  final end = math.min(buf.length, startSample + lengthSamples);
  final n = end - startSample;
  if (n <= 0) return;
  final attackSamples = math.max(1, (sampleRate * 0.006).round());
  final releaseSamples = math.max(1, (sampleRate * 0.005).round());
  for (var i = 0; i < n; i++) {
    final t = i / sampleRate;
    final progress = i / n;
    final attack = i < attackSamples
        ? 0.5 * (1.0 - math.cos(math.pi * i / attackSamples))
        : 1.0;
    // Release fade-out ở đuôi xung để dốc về chính xác 0.0, triệt tiêu tiếng lẹt xẹt
    final release = (n - 1 - i) < releaseSamples
        ? 0.5 * (1.0 - math.cos(math.pi * (n - 1 - i) / releaseSamples))
        : 1.0;
    final decay = math.exp(-3.2 * progress) * (1.0 - 0.85 * progress * progress);
    final env = attack * decay * release * gain;
    // Sóng cơ bản thuần khiết (88%) + họa âm bậc 2 êm dịu (12%), loại bỏ họa âm bậc 3
    // chói gắt tránh gây rung rè màng loa ngoài của điện thoại
    final wave = 0.88 * math.sin(2.0 * math.pi * freqHz * t) +
        0.12 * math.sin(2.0 * math.pi * (freqHz * 2.0) * t);
    buf[startSample + i] = (wave * env).clamp(-1.0, 1.0);
  }
}

/// Tổng hợp tín hiệu Radar Sonar trước lời nói dựa theo mức nguy hiểm `tier` và
/// khoảng cách `meters` (vật càng gần âm sonar càng rõ và khẩn trương).
Float32List synthesizeSonarPing(
  int sampleRate, {
  required Tier tier,
  double meters = 2.0,
}) {
  final distGain = (1.10 - (meters.clamp(0.5, 4.5) - 0.5) * 0.12).clamp(0.40, 0.85);
  switch (tier) {
    case Tier.critical:
      // 2 nhịp sonar gấp rút gọn gàng (A5 880 Hz -> C6 1046.5 Hz), không làm trễ lời nói
      final p1 = (sampleRate * 0.040).round();
      final gap1 = (sampleRate * 0.016).round();
      final p2 = (sampleRate * 0.046).round();
      final tailGap = (sampleRate * 0.016).round();
      final out = Float32List(p1 + gap1 + p2 + tailGap);
      _writeSonarTone(out, 0, p1, sampleRate, freqHz: 880.0, gain: 0.55 * distGain);
      _writeSonarTone(out, p1 + gap1, p2, sampleRate, freqHz: 1046.50, gain: 0.62 * distGain);
      return out;
    case Tier.warning:
      // 1 nhịp sonar ấm rõ (E5 659.25 Hz)
      final p1 = (sampleRate * 0.050).round();
      final tailGap = (sampleRate * 0.016).round();
      final out = Float32List(p1 + tailGap);
      _writeSonarTone(out, 0, p1, sampleRate, freqHz: 659.25, gain: 0.48 * distGain);
      return out;
    case Tier.info:
    case Tier.none:
      // 1 nhịp tick nhẹ (C5 523.25 Hz)
      final p1 = (sampleRate * 0.032).round();
      final tailGap = (sampleRate * 0.012).round();
      final out = Float32List(p1 + tailGap);
      _writeSonarTone(out, 0, p1, sampleRate, freqHz: 523.25, gain: 0.32 * distGain);
      return out;
  }
}

/// Ghép tín hiệu Radar Sonar 3D + định vị âm thanh vòm Binaural (kết hợp chênh
/// lệch biên độ ILD và độ trễ pha Haas ITD ~0.48 ms giữa hai tai) vào WAV.
({Uint8List wav, double seconds}) applySpatialRadarCue(
  Uint8List monoWav, {
  required Zone zone,
  required Tier tier,
  double meters = 2.0,
}) {
  final decoded = decodeWav16Mono(monoWav);
  final voice = decoded.samples;
  final sr = decoded.sampleRate;
  if (voice.isEmpty) {
    return (wav: monoWav, seconds: 0.0);
  }

  // Micro-fade cực nhẹ ở đầu giọng nói (1.5ms) để chống click DC mà không làm cụt phụ âm đầu
  final voiceFadeInSamples = math.max(8, (sr * 0.0015).round());
  final voiceCopy = Float32List.fromList(voice);
  final fIn = math.min(voiceFadeInSamples, voiceCopy.length ~/ 2);
  for (var i = 0; i < fIn; i++) {
    voiceCopy[i] *= 0.5 * (1.0 - math.cos(math.pi * i / fIn));
  }

  final ping = synthesizeSonarPing(sr, tier: tier, meters: meters);
  final int itdSamples = (sr * 0.00048).round().clamp(1, 64).toInt();

  final (double pingL, double pingR, double voiceL, double voiceR, int delayL, int delayR) =
      switch (zone) {
        Zone.left => (0.85, 0.14, 0.88, 0.45, 0, itdSamples),
        Zone.right => (0.14, 0.85, 0.45, 0.88, itdSamples, 0),
        Zone.center => (0.72, 0.72, 0.86, 0.86, 0, 0),
      };

  // Khoảng đệm mượt mà (transition buffer 8ms) giữa Sonar ping và giọng đọc
  final transitionSamples = (sr * 0.008).round();
  final voiceOffset = ping.length + transitionSamples;
  final int totalFrames = voiceOffset + voiceCopy.length + math.max<int>(delayL, delayR);
  final left = Float32List(totalFrames);
  final right = Float32List(totalFrames);

  for (var i = 0; i < ping.length; i++) {
    final s = ping[i];
    left[i + delayL] = s * pingL;
    right[i + delayR] = s * pingR;
  }

  for (var i = 0; i < voiceCopy.length; i++) {
    final s = voiceCopy[i];
    left[voiceOffset + i + delayL] = s * voiceL;
    right[voiceOffset + i + delayR] = s * voiceR;
  }

  // Chuẩn hóa âm lượng stereo chống clipping (< 0.85) bảo đảm không làm vỡ tiếng loa
  var peak = 0.0;
  for (var i = 0; i < totalFrames; i++) {
    final l = left[i].abs();
    if (l > peak) peak = l;
    final r = right[i].abs();
    if (r > peak) peak = r;
  }
  if (peak > 0.85) {
    final scale = 0.85 / peak;
    for (var i = 0; i < totalFrames; i++) {
      left[i] *= scale;
      right[i] *= scale;
    }
  }

  final stereoWav = encodeWav16Stereo(left, right, sr);
  return (wav: stereoWav, seconds: totalFrames / sr);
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

/// Giải mã đoạn PCM 16-bit Signed Little-Endian (`pcm16le`) từ `blob` sang
/// mảng mẫu `Float32List` trong trẻo chuẩn phòng thu (0% nhiễu lượng tử u-law).
Float32List decodePcm16Le(Uint8List blob, int offset, int length) {
  final end = (offset + length).clamp(0, blob.length);
  final start = offset.clamp(0, end);
  final nSamples = (end - start) ~/ 2;
  if (nSamples <= 0) return Float32List(0);
  final bd = ByteData.sublistView(blob, start, start + nSamples * 2);
  final out = Float32List(nSamples);
  for (var i = 0; i < nSamples; i++) {
    out[i] = bd.getInt16(i * 2, Endian.little) / 32768.0;
  }
  return out;
}

/// Thay đổi tốc độ đọc (`speed`: `0.5x..1.5x`) bằng thuật toán **WSOLA**
/// (Waveform Similarity Overlap-Add - Verhelst & Roelands) chuẩn hóa hệ số
/// tương quan chéo (Normalized Cross-Correlation - NCC) đối chiếu trực tiếp với
/// phần tiếp diễn tự nhiên của khung trước (`prevBestIn + hopOut`), giữ nguyên
/// cao độ giọng nói và triệt tiêu hoàn toàn hiện tượng lệch pha gây rè ("rè rè").
Float32List stretchAudio(Float32List input, int sampleRate, double speed) {
  final rate = speed.clamp(0.45, 1.60);
  // Nếu tốc độ gần 1.0 (sai số < 0.05), trả về nguyên bản 100% để giữ chất lượng thu âm phòng thu 24 kHz
  if ((rate - 1.0).abs() < 0.05 || input.length < 512) {
    return input;
  }

  // Cửa sổ 30 ms (~720 mẫu ở 24 kHz) đủ bao phủ trên 3 chu kỳ dây thanh quản
  final winLen = ((sampleRate * 0.030).round() & ~1).clamp(128, 2048);
  final hopOut = winLen ~/ 2;
  final hopIn = math.max(1, (hopOut * rate).round());
  final searchRadius = (sampleRate * 0.011).round().clamp(16, hopOut);

  final outLen = math.max(winLen, (input.length / rate).round());
  final out = Float32List(outLen);
  final norm = Float32List(outLen);

  // Cửa sổ Hann giúp tổng chồng lấp (overlap-add 50%) có biên độ bằng 1.0
  final window = Float32List(winLen);
  for (var i = 0; i < winLen; i++) {
    window[i] = 0.5 * (1.0 - math.cos((2.0 * math.pi * i) / winLen));
  }

  var inPos = 0;
  var outPos = 0;
  var prevBestIn = -1;

  while (outPos + winLen <= outLen && inPos + winLen <= input.length) {
    var bestIn = inPos;
    // Đối chiếu với phần tiếp nối tự nhiên của khung trước trong tín hiệu gốc
    final naturalNext = prevBestIn + hopOut;
    if (prevBestIn >= 0 && naturalNext + hopOut <= input.length) {
      final minCand = math.max(0, inPos - searchRadius);
      final maxCand = math.min(input.length - winLen, inPos + searchRadius);
      final overlapCheck = hopOut;
      var refEnergy = 0.0;
      for (var k = 0; k < overlapCheck; k++) {
        final r = input[naturalNext + k];
        refEnergy += r * r;
      }
      if (refEnergy > 1e-7) {
        var bestNcc = -2.0;
        var coarseBest = minCand;
        // Quét bước 2 trước để tìm vùng tương quan cực đại
        for (var cand = minCand; cand <= maxCand; cand += 2) {
          var dot = 0.0;
          var candEnergy = 0.0;
          for (var k = 0; k < overlapCheck; k++) {
            final r = input[naturalNext + k];
            final c = input[cand + k];
            dot += r * c;
            candEnergy += c * c;
          }
          final denom = math.sqrt(refEnergy * candEnergy) + 1e-9;
          final ncc = dot / denom;
          if (ncc > bestNcc) {
            bestNcc = ncc;
            bestIn = cand;
            coarseBest = cand;
          }
        }
        // Tinh chỉnh bước 1 xung quanh đỉnh tương quan tốt nhất
        for (final cand in [coarseBest - 1, coarseBest + 1]) {
          if (cand >= minCand && cand <= maxCand) {
            var dot = 0.0;
            var candEnergy = 0.0;
            for (var k = 0; k < overlapCheck; k++) {
              final r = input[naturalNext + k];
              final c = input[cand + k];
              dot += r * c;
              candEnergy += c * c;
            }
            final denom = math.sqrt(refEnergy * candEnergy) + 1e-9;
            final ncc = dot / denom;
            if (ncc > bestNcc) {
              bestNcc = ncc;
              bestIn = cand;
            }
          }
        }
      }
    }

    for (var i = 0; i < winLen; i++) {
      final w = window[i];
      out[outPos + i] += input[bestIn + i] * w;
      norm[outPos + i] += w;
    }

    prevBestIn = bestIn;
    inPos = bestIn + hopIn;
    outPos += hopOut;
  }

  // Chuẩn hóa chồng lấp Hann OLA mượt mà:
  // Ở thân câu (hopOut <= i < outPos), norm[i] ~ 1.0, chia cho norm[i] để giữ nguyên biên độ phẳng.
  // Ở hai đầu mép (i < hopOut và i >= outPos), norm[i] dốc dần về 0 theo cửa sổ Hann.
  // Dùng max(1.0, norm[i]) ở mép để duy trì đường dốc cosine êm ái về 0, tuyệt đối không
  // chia cho số cực nhỏ gây nổ click/bụp ở mẫu đầu và mẫu cuối.
  for (var i = 0; i < outLen; i++) {
    final w = norm[i];
    final double divisor;
    if (i < hopOut || i >= outPos) {
      divisor = math.max(1.0, w);
    } else {
      divisor = w > 1e-4 ? w : 1.0;
    }
    final v = out[i] / divisor;
    out[i] = v < -1.0 ? -1.0 : (v > 1.0 ? 1.0 : v);
  }
  return out;
}

/// Kéo giãn thời lượng âm thanh bất đồng bộ trên background isolate.
/// Nếu tốc độ gần 1.0 (|rate - 1.0| < 0.05) hoặc âm thanh ngắn, trả về ngay.
Future<Float32List> stretchAudioAsync(Float32List input, int sampleRate, double speed) async {
  final rate = speed.clamp(0.45, 1.60);
  if ((rate - 1.0).abs() < 0.05 || input.length < 512) {
    return input;
  }
  return runInBackground(() => stretchAudio(input, sampleRate, speed));
}
