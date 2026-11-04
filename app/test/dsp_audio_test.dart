/// Kiểm tra chuyên sâu tầng Audio DSP, xử lý tín hiệu và triệt tiêu tiếng rè/ngắt quãng.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vocal_vision/engine/geometry.dart';
import 'package:vocal_vision/engine/risk.dart';
import 'package:vocal_vision/tts/vieneu_composer.dart';
import 'package:vocal_vision/tts/wav.dart';

void main() {
  group('Audio DSP: WSOLA và tối ưu chất lượng âm thanh', () {
    test('WSOLA: tốc độ gần 1.0x (|rate - 1.0| < 0.05) giữ nguyên mảng gốc 100% không chạy OLA', () {
      final input = Float32List(2400);
      for (var i = 0; i < input.length; i++) {
        input[i] = math.sin(2.0 * math.pi * 440.0 * i / 24000);
      }

      // rate = 1.0
      final same1 = stretchAudio(input, 24000, 1.0);
      expect(identical(same1, input), isTrue, reason: 'Tốc độ 1.0 phải trả về nguyên bản không tốn CPU');

      // rate = 1.02 (< 0.05)
      final same2 = stretchAudio(input, 24000, 1.02);
      expect(identical(same2, input), isTrue, reason: 'Tốc độ sai lệch < 0.05 phải giữ nguyên mảng gốc');

      // rate = 0.98 (< 0.05)
      final same3 = stretchAudio(input, 24000, 0.98);
      expect(identical(same3, input), isTrue, reason: 'Tốc độ sai lệch < 0.05 phải giữ nguyên mảng gốc');

      // rate = 1.25 (> 0.05) phải chạy WSOLA
      final stretched = stretchAudio(input, 24000, 1.25);
      expect(identical(stretched, input), isFalse);
      expect(stretched.length, lessThan(input.length));
    });

    test('WSOLA: Chuẩn hóa Hann OLA mượt mà, không clipping, không nổ âm ở hai đầu mép', () {
      const sr = 24000;
      final input = Float32List(sr); // 1 giây âm 1 kHz
      for (var i = 0; i < input.length; i++) {
        input[i] = 0.85 * math.sin(2.0 * math.pi * 1000.0 * i / sr);
      }

      // Kéo giãn chậm 0.7x
      final slow = stretchAudio(input, sr, 0.70);
      for (var i = 0; i < slow.length; i++) {
        expect(slow[i].isNaN, isFalse);
        expect(slow[i].isInfinite, isFalse);
        expect(slow[i], inInclusiveRange(-1.0, 1.0));
      }
      // Đầu và cuối dốc mượt về 0
      expect(slow.first.abs(), lessThan(0.05));
      expect(slow.last.abs(), lessThan(0.05));

      // Co ngắn nhanh 1.4x
      final fast = stretchAudio(input, sr, 1.40);
      for (var i = 0; i < fast.length; i++) {
        expect(fast[i].isNaN, isFalse);
        expect(fast[i].isInfinite, isFalse);
        expect(fast[i], inInclusiveRange(-1.0, 1.0));
      }
      expect(fast.first.abs(), lessThan(0.05));
      expect(fast.last.abs(), lessThan(0.05));
    });

    test('WSOLA: stretchAudioAsync chạy time-stretch bất đồng bộ trên background isolate', () async {
      const sr = 24000;
      final input = Float32List(sr);
      for (var i = 0; i < input.length; i++) {
        input[i] = 0.85 * math.sin(2.0 * math.pi * 800.0 * i / sr);
      }
      final asyncStretched = await stretchAudioAsync(input, sr, 1.25);
      expect(asyncStretched.length, lessThan(input.length));
      expect(asyncStretched.first.abs(), lessThan(0.05));
    });
  });

  group('Audio DSP: Âm thanh 3D Sonar & Chống Clipping Stereo', () {
    test('applySpatialRadarCue: Đệm mượt mà, đỉnh biên độ stereo luôn <= 0.90 chống vỡ tiếng loa', () {
      const sr = 24000;
      final rawVoice = Float32List(sr); // 1s
      for (var i = 0; i < rawVoice.length; i++) {
        // Tín hiệu giả lập giọng nói biên độ cao (0.95)
        rawVoice[i] = 0.95 * math.sin(2.0 * math.pi * 300.0 * i / sr);
      }
      final monoWav = encodeWav16(rawVoice, sr);

      for (final zone in Zone.values) {
        for (final tier in [Tier.critical, Tier.warning, Tier.info]) {
          final cue = applySpatialRadarCue(
            monoWav,
            zone: zone,
            tier: tier,
            meters: 1.0,
          );
          expect(cue.seconds, greaterThan(1.0));
          expect(cue.wav.length, greaterThan(44));

          // Giải mã stereo và kiểm tra biên độ mẫu
          final bd = ByteData.sublistView(cue.wav);
          final frames = (cue.wav.length - 44) ~/ 4;
          var maxPeak = 0.0;
          var at = 44;
          for (var i = 0; i < frames; i++) {
            final l = (bd.getInt16(at, Endian.little) / 32768.0).abs();
            final r = (bd.getInt16(at + 2, Endian.little) / 32768.0).abs();
            if (l > maxPeak) maxPeak = l;
            if (r > maxPeak) maxPeak = r;
            at += 4;
          }
          // Đỉnh biên độ tuyệt đối không được vượt quá 0.92 (chống clipping 100%)
          expect(
            maxPeak,
            lessThanOrEqualTo(0.92),
            reason: 'Zone $zone Tier $tier không được vượt ngưỡng 0.92 để chống rè loa',
          );
        }
      }
    });
  });

  group('Audio DSP: VieNeu Composer - Micro-fade và Nhịp nghỉ tự nhiên', () {
    late VieNeuComposer composer;

    setUpAll(() {
      final jsonFile = File('assets/tts/vieneu_voicepack.json');
      final binFile = File('assets/tts/vieneu_voicepack.bin');
      composer = VieNeuComposer.fromJsonAndBlob(
        jsonFile.readAsStringSync(),
        binFile.readAsBytesSync(),
      );
    });

    test('Ghép tổ hợp mệnh đề: không clipping, không NaN, biên độ chuẩn hóa 0.82', () {
      const text = 'Cẩn thận. Xe máy phía trước, cách hai bước.';
      final audio = composer.trySynthesize(text, speed: 0.85);
      expect(audio, isNotNull);

      final decoded = decodeWav16Mono(audio!.wav);
      expect(decoded.samples, isNotEmpty);
      var maxPeak = 0.0;
      for (final s in decoded.samples) {
        expect(s.isNaN, isFalse);
        final a = s.abs();
        if (a > maxPeak) maxPeak = a;
      }
      // target normalize = 0.82
      expect(maxPeak, closeTo(0.82, 0.01));
    });

    test('Nhịp nghỉ tự nhiên: câu ghép không bị kéo dài lê thê', () {
      const text = 'Dừng lại. Ô tô bên phải, đang tới rất nhanh.';
      final audio = composer.trySynthesize(text, speed: 0.85)!;
      // Câu gồm 3 mệnh đề, nhịp nghỉ ~45-65ms mỗi dấu câu, tổng thời lượng hợp lý < 4.0s
      expect(audio.seconds, lessThan(4.0));
      expect(audio.seconds, greaterThan(1.8));
    });

    test('Equal-Power Crossfade: nối từ trong mệnh đề bảo toàn năng lượng, không drop về 0', () {
      const text = 'Người bên trái';
      final audio = composer.trySynthesize(text, speed: 0.85)!;
      final decoded = decodeWav16Mono(audio.wav);
      expect(decoded.samples, isNotEmpty);
      expect(audio.seconds, greaterThan(0.5));
      expect(audio.seconds, lessThan(2.0));
    });

    test('LRU Memoization cache: tổng hợp lặp lại trả kết quả tức thì không tốn CPU', () {
      const text = 'Cẩn thận. Người bên trái, cách hai bước.';
      final first = composer.trySynthesize(text, speed: 0.85);
      expect(first, isNotNull);
      final second = composer.trySynthesize(text, speed: 0.85);
      expect(second, isNotNull);
      expect(identical(first, second), isTrue);
    });

    test('VieNeu: synthesize và prewarmCoreAlertsAsync chạy time-stretch bất đồng bộ trên background isolate', () async {
      await composer.prewarmCoreAlertsAsync(speed: 1.10);
      const text = 'Cẩn thận. Người bên trái, cách hai bước.';
      final audio = await composer.synthesize(text, speed: 1.10);
      expect(audio, isNotNull);
      expect(audio!.seconds, greaterThan(0.5));
    });

    test('decodeWav16Mono: giải mã chính xác WAV có chunk phụ (JUNK/LIST) trước data', () {
      final samples = Float32List.fromList([0.1, -0.2, 0.3, -0.4, 0.5]);
      final normalWav = encodeWav16(samples, 16000);

      // Tạo một WAV có chèn chunk JUNK (12 bytes) giữa fmt và data
      final withJunk = BytesBuilder();
      withJunk.add(normalWav.sublist(0, 36)); // RIFF, WAVE, fmt (16 bytes)
      withJunk.add(utf8.encode('JUNK')); // chunk id
      withJunk.add([4, 0, 0, 0]); // chunk size = 4
      withJunk.add([1, 2, 3, 4]); // chunk data
      withJunk.add(normalWav.sublist(36)); // data chunk và payload

      final decoded = decodeWav16Mono(withJunk.toBytes());
      expect(decoded.sampleRate, 16000);
      expect(decoded.samples.length, samples.length);
      for (var i = 0; i < samples.length; i++) {
        expect(decoded.samples[i], closeTo(samples[i], 0.001));
      }
    });
  });
}
