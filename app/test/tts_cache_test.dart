import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vocal_vision/tts/hybrid_synthesizer.dart';
import 'package:vocal_vision/tts/speech_worker.dart';
import 'package:vocal_vision/tts/tts_cache.dart';

class _FakeSynth implements SpeechSynthesizer {
  int synthesizeCalls = 0;
  final List<String> requests = [];

  @override
  int get sampleRate => 16000;

  @override
  bool get healthy => true;

  @override
  Future<SynthesizedAudio> synthesize(String text, {double speed = 1.0}) async {
    synthesizeCalls++;
    requests.add(text);
    return SynthesizedAudio(wav: Uint8List(3200), seconds: 0.1, sampleRate: 16000, synthMs: 10);
  }

  @override
  void cancelPending() {}

  @override
  Future<void> dispose() async {}
}

void main() {
  group('TtsAudioCache Unit Tests', () {
    test('Lưu trữ và truy xuất tức thì từ RAM Cache với đầy đủ thông số', () {
      final cache = TtsAudioCache(maxEntries: 4);
      final dummyAudio = SynthesizedAudio(wav: Uint8List(100), seconds: 0.5, sampleRate: 16000, synthMs: 15);

      expect(cache.contains('Điện thoại', 0.85, 'vi'), isFalse);
      cache.put('Điện thoại', 0.85, 'vi', dummyAudio, 'piper-vits');

      expect(cache.contains('Điện thoại', 0.85, 'vi'), isTrue);
      expect(cache.length, 1);

      final entry = cache.get('Điện thoại', 0.85, 'vi');
      expect(entry, isNotNull);
      expect(entry!.audio, same(dummyAudio));
      expect(entry.originBackend, 'piper-vits');
      expect(cache.hits, 1);
      expect(cache.misses, 0);
      expect(cache.hitRatio, 1.0);
    });

    test('Phân biệt rõ ràng theo tốc độ đọc và ngôn ngữ', () {
      final cache = TtsAudioCache();
      final audio1 = SynthesizedAudio(wav: Uint8List(100), seconds: 0.5, sampleRate: 16000, synthMs: 12);
      final audio2 = SynthesizedAudio(wav: Uint8List(120), seconds: 0.6, sampleRate: 16000, synthMs: 14);

      cache.put('con chuột', 0.85, 'vi', audio1, 'piper-vits');
      cache.put('con chuột', 1.0, 'vi', audio2, 'piper-vits');

      expect(cache.get('con chuột', 0.85, 'vi')?.audio, same(audio1));
      expect(cache.get('con chuột', 1.0, 'vi')?.audio, same(audio2));
      expect(cache.get('con chuột', 1.2, 'vi'), isNull);
      expect(cache.get('con chuột', 0.85, 'en'), isNull);
    });

    test('Đào thải LRU chuẩn xác khi vượt quá maxEntries', () {
      final cache = TtsAudioCache(maxEntries: 2);
      final a = SynthesizedAudio(wav: Uint8List(10), seconds: 0.1, sampleRate: 16000, synthMs: 5);

      cache.put('câu 1', 1.0, 'vi', a, 'test');
      cache.put('câu 2', 1.0, 'vi', a, 'test');
      expect(cache.length, 2);

      // Truy cập câu 1 để câu 1 thành MRU, câu 2 thành LRU
      cache.get('câu 1', 1.0, 'vi');

      // Thêm câu 3 -> câu 2 phải bị loại
      cache.put('câu 3', 1.0, 'vi', a, 'test');
      expect(cache.contains('câu 2', 1.0, 'vi'), isFalse);
      expect(cache.contains('câu 1', 1.0, 'vi'), isTrue);
      expect(cache.contains('câu 3', 1.0, 'vi'), isTrue);
    });
  });

  group('Objects365 Vietnamese Phonetic Normalization Tests', () {
    test('Chuẩn hóa chuẩn xác các từ mượn tiếng nước ngoài trong Objects365', () {
      expect(normalizeViTextForTts('Có laptop phía trước'), contains('láp tóp'));
      expect(normalizeViTextForTts('Xe SUV đang tới'), contains('ét u vê'));
      expect(normalizeViTextForTts('Cục router wifi'), contains('ru tơ'));
      expect(normalizeViTextForTts('Modem mạng'), contains('mô đem'));
      expect(normalizeViTextForTts('Đĩa CD nhạc'), contains('đĩa xê đê'));
      expect(normalizeViTextForTts('Xe F1 đang chạy'), contains('ép một'));
      expect(normalizeViTextForTts('Khoảng cách 30 cm'), contains('30 xăng ti mét'));
      expect(normalizeViTextForTts('Khoảng cách 5 mm'), contains('5 mi li mét'));
    });
  });

  group('HybridSpeechSynthesizer Zero-Latency Cache Integration', () {
    test('Lần 1 tổng hợp bình thường, Lần 2 lấy tức thì từ Cache 0ms không gọi lại backend', () async {
      final fake = _FakeSynth();
      final hybrid = HybridSpeechSynthesizer(
        fallback: fake,
        vieneu: null, // Không có VieNeu để ép qua fallback
        mode: TtsEngineMode.auto,
        language: 'vi',
      );

      // Lần 1: Chưa có trong cache -> gọi fake backend
      final audio1 = await hybrid.synthesize('Cẩn thận. Điện thoại phía trước, rất gần.', speed: 0.85);
      expect(audio1, isNotNull);
      expect(fake.synthesizeCalls, 1);
      expect(hybrid.lastFromCache, isFalse);
      expect(hybrid.lastBackendUsed, 'piper-vits');

      // Lần 2: Đã có trong cache -> trả ngay 0ms, fake backend KHÔNG bị gọi thêm
      final audio2 = await hybrid.synthesize('Cẩn thận. Điện thoại phía trước, rất gần.', speed: 0.85);
      expect(audio2, isNotNull);
      expect(audio2, same(audio1));
      expect(fake.synthesizeCalls, 1, reason: 'Cache trúng phải không gọi lại backend');
      expect(hybrid.lastFromCache, isTrue);
      expect(hybrid.lastBackendUsed, 'cache-piper-vits');
      expect(hybrid.cacheHits, 1);
    });

    test('prewarmObjects365Async nạp trước các câu vật dụng thông dụng vào RAM Cache', () async {
      final fake = _FakeSynth();
      final hybrid = HybridSpeechSynthesizer(
        fallback: fake,
        vieneu: null,
        mode: TtsEngineMode.auto,
        language: 'vi',
      );

      expect(hybrid.cache.length, 0);

      // Chạy pre-warm
      await hybrid.prewarmObjects365Async(speed: 0.85);

      expect(hybrid.cache.length, greaterThan(5));
      expect(hybrid.cache.contains('Cẩn thận. Điện thoại phía trước, rất gần.', 0.85, 'vi'), isTrue);
      expect(hybrid.cache.contains('Cẩn thận. Con chuột phía trước, rất gần.', 0.85, 'vi'), isTrue);
      expect(hybrid.cache.contains('Cẩn thận. Chìa khoá phía trước, rất gần.', 0.85, 'vi'), isTrue);
      expect(hybrid.cache.contains('Cẩn thận. Laptop phía trước, rất gần.', 0.85, 'vi'), isTrue);

      final callsBefore = fake.synthesizeCalls;

      // Khi người dùng quét tới điện thoại -> trả về tức thì từ cache
      final phoneAudio = await hybrid.synthesize('Cẩn thận. Điện thoại phía trước, rất gần.', speed: 0.85);
      expect(phoneAudio, isNotNull);
      expect(fake.synthesizeCalls, callsBefore, reason: 'Không tốn thêm cuộc gọi nào tới backend');
      expect(hybrid.lastFromCache, isTrue);
    });
  });
}
