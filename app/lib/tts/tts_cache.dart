/// Bộ nhớ đệm âm thanh tức thì (Zero-Latency In-Memory LRU Audio Cache) cho 365 lớp đối tượng.
///
/// Thiết kế cho các câu cảnh báo vật dụng đời thường (Objects365):
///  * Lưu trữ audio PCM/WAV đã tổng hợp trong RAM (tối đa 256 câu, chiếm ~6-8 MB).
///  * Truy xuất O(1) với độ trễ 0ms (zero latency) cho mọi lần xuất hiện tiếp theo.
///  * Cơ chế LRU (Least Recently Used) tự động đào thải các câu ít dùng nhất.
///  * Phân biệt chuẩn xác theo tốc độ đọc (`speed`) và ngôn ngữ (`lang`).
library;

import 'speech_worker.dart';

class CachedAudioEntry {
  const CachedAudioEntry({
    required this.audio,
    required this.originBackend,
    required this.createdAtMs,
  });

  final SynthesizedAudio audio;
  final String originBackend;
  final int createdAtMs;
}

class TtsAudioCache {
  TtsAudioCache({this.maxEntries = 256});

  final int maxEntries;
  final Map<String, CachedAudioEntry> _entries = {};
  int _hits = 0;
  int _misses = 0;

  int get hits => _hits;
  int get misses => _misses;
  int get length => _entries.length;

  double get hitRatio =>
      (_hits + _misses) > 0 ? _hits / (_hits + _misses) : 0.0;

  static String computeKey(String text, double speed, String lang) {
    final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();
    final spd = speed.toStringAsFixed(2);
    final l = lang.trim().toLowerCase();
    return '$clean|$spd|$l';
  }

  CachedAudioEntry? get(String text, double speed, String lang) {
    final key = computeKey(text, speed, lang);
    final entry = _entries.remove(key);
    if (entry != null) {
      _entries[key] = entry; // Đưa lên đầu danh sách LRU
      _hits++;
      return entry;
    }
    _misses++;
    return null;
  }

  void put(
    String text,
    double speed,
    String lang,
    SynthesizedAudio audio,
    String originBackend,
  ) {
    final key = computeKey(text, speed, lang);
    if (_entries.length >= maxEntries) {
      _entries.remove(_entries.keys.first); // Loại bỏ phần tử cũ nhất
    }
    _entries[key] = CachedAudioEntry(
      audio: audio,
      originBackend: originBackend,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
    );
  }

  bool contains(String text, double speed, String lang) =>
      _entries.containsKey(computeKey(text, speed, lang));

  void clear() {
    _entries.clear();
    _hits = 0;
    _misses = 0;
  }
}
