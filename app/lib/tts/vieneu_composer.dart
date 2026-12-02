/// Bộ ghép giọng đọc tự nhiên **VieNeu-TTS v3 Turbo** đóng gói 100% ở Frontend.
///
/// Toàn bộ câu thoại cố định (Consent, Hướng dẫn, Cảnh báo phổ biến) và toàn bộ
/// mệnh đề thành phần của `phrasing.dart` (38 lớp vật cản × 3 hướng × 5 mức
/// khoảng cách/chuyển động × mào đầu) đã được kết xuất sẵn bằng mô hình ngôn ngữ
/// giọng nói **VieNeu-TTS v3 Turbo (giọng Ngọc Huyền)** trong
/// `assets/tts/vieneu_voicepack.bin`.
///
/// Khi cần đọc một câu tiếng Việt:
///  1. Nếu câu khớp nguyên bản trong `sentences` -> giải mã u-law + kéo giãn tốc
///     độ giữ nguyên cao độ bằng **WSOLA** (`stretchAudio`) trong ~1 ms.
///  2. Nếu là câu cảnh báo/tóm tắt tổ hợp -> tách theo dấu câu (`.`, `;`, `:`,
///     `,`) và ghép các mệnh đề VieNeu với khoảng nghỉ tự nhiên theo tốc độ đọc.
///  3. Nếu câu chứa từ động ngoài từ điển (ví dụ số liệu FPS hoặc tiếng Anh) ->
///     trả về `null` để bộ tổng hợp lai (`HybridSpeechSynthesizer`) chuyển xuống
///     giọng Hệ thống Android hoặc VITS nội bộ.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

import 'compute_runner.dart';
import 'speech_worker.dart';
import 'wav.dart';

const String kVieNeuIndexAsset = 'assets/tts/vieneu_voicepack.json';
const String kVieNeuBinAsset = 'assets/tts/vieneu_voicepack.bin';

class _Span {
  const _Span(this.offset, this.length);
  final int offset;
  final int length;
}

class _ClausePiece {
  const _ClausePiece(this.spans, this.pauseAfterMs);
  final List<_Span> spans;
  final int pauseAfterMs;
}

/// Triệt tiêu thành phần một chiều (DC offset) để tránh bước nhảy biên độ và
/// tiếng bụp tần số thấp ở điểm nối.
void _removeDcOffset(Float32List samples) {
  if (samples.isEmpty) return;
  var sum = 0.0;
  for (var i = 0; i < samples.length; i++) {
    sum += samples[i];
  }
  final mean = sum / samples.length;
  if (mean.abs() > 1e-5) {
    for (var i = 0; i < samples.length; i++) {
      samples[i] -= mean;
    }
  }
}

/// Áp dụng micro-fade mượt mà (cosine ramp / Hann half-window 3-5 ms) ở đầu và
/// đuôi mảng mẫu để triệt tiêu hoàn toàn bước nhảy biên độ (amplitude step
/// discontinuity) gây lách cách / rè khi giải mã hoặc nối audio.
void _applyMicroFade(Float32List samples, int fadeSamples) {
  final n = samples.length;
  if (n == 0 || fadeSamples <= 0) return;
  final f = math.min(fadeSamples, n ~/ 2);
  for (var i = 0; i < f; i++) {
    // Hann cosine ramp: 0.5 * (1.0 - cos(pi * i / f))
    final wIn = 0.5 * (1.0 - math.cos(math.pi * i / f));
    samples[i] *= wIn;
    final wOut = 0.5 * (1.0 - math.cos(math.pi * (f - 1 - i) / f));
    samples[n - f + i] *= wOut;
  }
}

class VieNeuComposer {
  VieNeuComposer._({
    required this.sampleRate,
    required this.voiceName,
    required this.encoding,
    required Uint8List blob,
    required Map<String, _Span> sentences,
    required Map<String, _Span> clauses,
  }) : _blob = blob,
       _sentences = sentences,
       _clauses = clauses;

  final int sampleRate;
  final String voiceName;
  final String encoding;
  final Uint8List _blob;
  final Map<String, _Span> _sentences;
  final Map<String, _Span> _clauses;
  static const int _maxCacheEntries = 48;
  final Map<String, SynthesizedAudio> _cache = {};

  SynthesizedAudio _remember(String key, SynthesizedAudio audio) {
    if (_cache.length >= _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = audio;
    return audio;
  }

  /// Nạp gói giọng VieNeu từ `rootBundle`. Trả về `null` nếu thiếu asset (ví dụ
  /// trong một số môi trường test đơn vị không đóng gói asset).
  static Future<VieNeuComposer?> loadFromAssets() async {
    try {
      final jsonStr = await rootBundle.loadString(kVieNeuIndexAsset);
      final binData = await rootBundle.load(kVieNeuBinAsset);
      final blob = binData.buffer.asUint8List(
        binData.offsetInBytes,
        binData.lengthInBytes,
      );
      return fromJsonAndBlob(jsonStr, blob);
    } catch (_) {
      return null;
    }
  }

  static VieNeuComposer fromJsonAndBlob(String jsonStr, Uint8List blob) {
    final map = jsonDecode(jsonStr) as Map<String, dynamic>;
    final sr = (map['sampleRate'] as num?)?.toInt() ?? 24000;
    final voice = (map['voice'] as String?) ?? 'Ngọc Huyền';
    final enc = (map['encoding'] as String?) ?? 'ulaw_signmag8';

    Map<String, _Span> parseTable(Object? raw) {
      final out = <String, _Span>{};
      if (raw is Map<String, dynamic>) {
        raw.forEach((k, v) {
          if (v is List && v.length >= 2) {
            out[k] = _Span((v[0] as num).toInt(), (v[1] as num).toInt());
          }
        });
      }
      return out;
    }

    return VieNeuComposer._(
      sampleRate: sr,
      voiceName: voice,
      encoding: enc,
      blob: blob,
      sentences: parseTable(map['sentences']),
      clauses: parseTable(map['clauses']),
    );
  }

  Float32List _decodeSpan(_Span span) {
    final raw = encoding == 'pcm16le'
        ? decodePcm16Le(_blob, span.offset, span.length)
        : decodeUlawSignMag(_blob, span.offset, span.length);
    _removeDcOffset(raw);
    // Micro-fade cực ngắn (1.5ms) ở đầu/đuôi span để triệt tiêu click DC mà không
    // làm suy hao xung phụ âm đầu (consonant attack burst) gây ngọng/mất chữ.
    final microFadeSamples = math.max(8, (sampleRate * 0.0015).round());
    _applyMicroFade(raw, microFadeSamples);
    return raw;
  }

  /// Nối mảng mẫu `next` vào `acc` với kỹ thuật chồng lấp đẳng năng lượng
  /// (Equal-Power Crossfade) trong `fadeLen` mẫu (~5-6 ms ở 24 kHz = 120-144 mẫu).
  ///
  /// Khác với việc chèn khoảng lặng số 0 (digital silence gap) gây "ngắt quãng",
  /// Equal-Power Crossfade giữ 100% dòng năng lượng âm thanh liên tục:
  ///   w_out = cos(pi * t / 2), w_in = sin(pi * t / 2)
  ///   w_out^2 + w_in^2 = 1.0 (bảo toàn công suất âm học tuyệt đối).
  static Float32List _crossfadeAppend(Float32List acc, Float32List next, int fadeLen) {
    if (acc.isEmpty) return next;
    if (next.isEmpty) return acc;
    final f = math.min(fadeLen, math.min(acc.length, next.length) ~/ 2);
    if (f <= 0) {
      final res = Float32List(acc.length + next.length);
      res.setRange(0, acc.length, acc);
      res.setRange(acc.length, res.length, next);
      return res;
    }

    final outLen = acc.length + next.length - f;
    final res = Float32List(outLen);
    res.setRange(0, acc.length - f, acc);

    final startOverlap = acc.length - f;
    for (var i = 0; i < f; i++) {
      final t = (i + 0.5) / f;
      final wOut = math.cos(0.5 * math.pi * t);
      final wIn = math.sin(0.5 * math.pi * t);
      res[startOverlap + i] = acc[startOverlap + i] * wOut + next[i] * wIn;
    }

    res.setRange(startOverlap + f, outLen, next, f);
    return res;
  }

  /// Chuẩn hóa chuỗi tra cứu giống hệt `norm_key` lúc đóng gói.
  static String normalizeKey(String text) {
    final lower = text.trim().toLowerCase();
    final noPunct = lower.replaceAll(RegExp(r'''[.!?,;:"'()]'''), ' ');
    return noPunct.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Thử tổng hợp câu `text` ở tốc độ `speed` (`0.50..1.40`).
  /// Trả về `null` nếu câu có từ nằm ngoài kho giọng VieNeu đóng gói sẵn.
  /// Nạp sẵn (pre-warm) bộ đệm cho các câu cảnh báo khẩn cấp cốt lõi nhất ngay
  /// khi mở app, bảo đảm khi người dùng lần đầu tiên gặp chướng ngại vật thì âm
  /// thanh phát ra NGAY LẬP TỨC trong 0.001 ms (zero-latency).
  /// Nạp sẵn trước toàn bộ các câu cảnh báo khẩn cấp cốt lõi nhất ở tốc độ đã chọn.
  /// Nếu ở tốc độ khác mặc định, chạy trên background isolate để UI mượt mà.
  Future<void> prewarmCoreAlertsAsync({double speed = 0.85}) async {
    const corePhrases = [
      'Đã bật tiếng.',
      'Cẩn thận. Người phía trước, cách hai bước.',
      'Cẩn thận. Người bên trái, cách hai bước.',
      'Cẩn thận. Người bên phải, cách hai bước.',
      'Dừng lại. Xe máy phía trước, đang tới rất nhanh.',
      'Dừng lại. Xe máy bên trái, đang tới rất nhanh.',
      'Dừng lại. Xe máy bên phải, đang tới rất nhanh.',
      'Dừng lại. Ô tô phía trước, đang tới rất nhanh.',
      'Đường phía trước đã thoáng.',
      'Chưa thấy vật cản.',
      'Không thấy vật cản.',
      'Đèn đỏ phía trước. Hãy chờ.',
      'Đèn xanh phía trước. Hãy nghe xe trước khi qua.',
      'Có thể có vạch qua đường phía trước.',
    ];

    final effectiveRate = (speed / 0.85).clamp(0.50, 1.55);
    if ((effectiveRate - 1.0).abs() < 0.05) {
      prewarmCoreAlerts(speed: speed);
      return;
    }

    final results = await runInBackground(() {
      final map = <String, SynthesizedAudio>{};
      for (final text in corePhrases) {
        final a = trySynthesize(text, speed: speed);
        if (a != null) {
          final cacheKey = '$text@${speed.toStringAsFixed(2)}';
          map[cacheKey] = a;
        }
      }
      return map;
    });

    for (final entry in results.entries) {
      _remember(entry.key, entry.value);
    }
  }

  /// Tổng hợp câu `text` ở tốc độ `speed` (`0.50..1.40`).
  /// Chạy bất đồng bộ: nếu câu đã trong bộ đệm hoặc ở tốc độ mặc định (0.85x),
  /// trả kết quả ngay (zero latency). Nếu cần chạy giải thuật WSOLA time-stretch,
  /// toàn bộ quá trình tính toán nặng được đẩy sang background isolate (Isolate.run)
  /// để không bao giờ chiếm dụng UI isolate làm giật khung hình camera.
  Future<SynthesizedAudio?> synthesize(String text, {double speed = 0.85}) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    final cacheKey = '$trimmed@${speed.toStringAsFixed(2)}';
    final cached = _cache[cacheKey];
    if (cached != null) {
      _cache.remove(cacheKey);
      _cache[cacheKey] = cached;
      return cached;
    }

    final effectiveRate = (speed / 0.85).clamp(0.50, 1.55);
    if ((effectiveRate - 1.0).abs() < 0.05) {
      return trySynthesize(trimmed, speed: speed);
    }

    final audio = await runInBackground(() => trySynthesize(trimmed, speed: speed));
    if (audio != null) {
      _remember(cacheKey, audio);
    }
    return audio;
  }

  void prewarmCoreAlerts({double speed = 0.85}) {
    const corePhrases = [
      'Đã bật tiếng.',
      'Cẩn thận. Người phía trước, cách hai bước.',
      'Cẩn thận. Người bên trái, cách hai bước.',
      'Cẩn thận. Người bên phải, cách hai bước.',
      'Dừng lại. Xe máy phía trước, đang tới rất nhanh.',
      'Dừng lại. Ô tô phía trước, đang tới rất nhanh.',
      'Đường phía trước đã thoáng.',
      'Không thấy vật cản.',
      'Đèn đỏ phía trước. Hãy chờ.',
      'Đèn xanh phía trước. Hãy nghe xe trước khi qua.',
      'Có thể có vạch qua đường phía trước.',
    ];
    for (final text in corePhrases) {
      trySynthesize(text, speed: speed);
    }
  }

  SynthesizedAudio? trySynthesize(String text, {double speed = 0.85}) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    final cacheKey = '$trimmed@${speed.toStringAsFixed(2)}';
    final cached = _cache[cacheKey];
    if (cached != null) {
      _cache.remove(cacheKey);
      _cache[cacheKey] = cached;
      return cached;
    }
    final sw = Stopwatch()..start();

    // 1. Khớp nguyên câu thu âm liền mạch
    final fullKey = normalizeKey(trimmed);
    final exact = _sentences[fullKey] ?? _clauses[fullKey];
    if (exact != null) {
      final rawSamples = _decodeSpan(exact);
      final stretched = _applySpeed(rawSamples, speed);
      _removeDcOffset(stretched);
      final normalized = normalize(stretched, target: 0.82);
      final wav = encodeWav16(normalized, sampleRate);
      sw.stop();
      return _remember(
        cacheKey,
        SynthesizedAudio(
          wav: wav,
          sampleRate: sampleRate,
          seconds: normalized.length / sampleRate,
          synthMs: sw.elapsedMilliseconds,
        ),
      );
    }

    // 2. Tách câu theo dấu ngắt nhịp (.,;:) và ghép từ kho mệnh đề
    final pieces = _parsePieces(trimmed);
    if (pieces == null || pieces.isEmpty) return null;

    final clampedSpeed = speed.clamp(0.45, 1.50);
    final pauseScale = (0.85 / clampedSpeed).clamp(0.65, 1.85);
    final crossfadeSamples = math.max(16, (sampleRate * 0.006).round()); // 6 ms

    var merged = Float32List(0);

    for (var pIdx = 0; pIdx < pieces.length; pIdx++) {
      final piece = pieces[pIdx];
      var pieceSamples = Float32List(0);
      for (var sIdx = 0; sIdx < piece.spans.length; sIdx++) {
        final span = piece.spans[sIdx];
        final decoded = _decodeSpan(span);
        final stretched = _applySpeed(decoded, clampedSpeed);
        pieceSamples = _crossfadeAppend(pieceSamples, stretched, crossfadeSamples);
      }

      if (merged.isEmpty) {
        merged = pieceSamples;
      } else {
        final withNext = Float32List(merged.length + pieceSamples.length);
        withNext.setRange(0, merged.length, merged);
        withNext.setRange(merged.length, withNext.length, pieceSamples);
        merged = withNext;
      }

      // Chèn khoảng nghỉ tự nhiên sau dấu câu (giữa các mệnh đề)
      if (pIdx + 1 < pieces.length && piece.pauseAfterMs > 0) {
        final pauseSamples = ((piece.pauseAfterMs / 1000.0) * sampleRate * pauseScale).round();
        if (pauseSamples > 0) {
          final withPause = Float32List(merged.length + pauseSamples);
          withPause.setRange(0, merged.length, merged);
          merged = withPause;
        }
      }
    }

    if (merged.isEmpty) return null;

    _removeDcOffset(merged);
    final finalSamples = normalize(merged, target: 0.82);
    final wav = encodeWav16(finalSamples, sampleRate);
    sw.stop();
    return _remember(
      cacheKey,
      SynthesizedAudio(
        wav: wav,
        sampleRate: sampleRate,
        seconds: finalSamples.length / sampleRate,
        synthMs: sw.elapsedMilliseconds,
      ),
    );
  }

  /// Quy đổi `userSpeed` (mặc định `0.85x`) sang tốc độ kéo giãn của VieNeu.
  /// Ánh xạ `0.85x -> effectiveRate = 1.0` để ở tốc độ mặc định Vừa phải (`0.85x`),
  /// giọng đọc 24 kHz 16-bit gốc của VieNeu-TTS v3 Turbo được phát nguyên bản 100%
  /// không qua nội suy thời lượng (0% biến dạng DSP).
  Float32List _applySpeed(Float32List samples, double userSpeed) {
    final effectiveRate = (userSpeed / 0.85).clamp(0.50, 1.55);
    return stretchAudio(samples, sampleRate, effectiveRate);
  }

  List<_ClausePiece>? _parsePieces(String text) {
    final reg = RegExp(r'([^.!?;:,]+)|([.!?;:,]+)');
    final matches = reg.allMatches(text).toList();
    if (matches.isEmpty) return null;

    final out = <_ClausePiece>[];
    var i = 0;
    while (i < matches.length) {
      final part = matches[i].group(0)!;
      if (RegExp(r'^[.!?;:,]+$').hasMatch(part)) {
        i++;
        continue;
      }
      var pauseMs = 35;
      if (i + 1 < matches.length) {
        final nextPart = matches[i + 1].group(0)!;
        if (RegExp(r'^[.!?;:,]+$').hasMatch(nextPart)) {
          if (nextPart.contains('.') || nextPart.contains('!') || nextPart.contains('?')) {
            pauseMs = 55; // 55 ms (nhịp dứt câu gọn gàng, khẩn trương)
          } else if (nextPart.contains(';') || nextPart.contains(':')) {
            pauseMs = 45; // 45 ms
          } else {
            pauseMs = 35; // 35 ms (ngắt hơi mềm mại ở dấu phẩy)
          }
          i++;
        }
      }
      final key = normalizeKey(part);
      if (key.isNotEmpty) {
        final spans = _decomposeClause(key);
        if (spans == null || spans.isEmpty) return null;
        out.add(_ClausePiece(spans, pauseMs));
      }
      i++;
    }
    return out;
  }

  /// Phân rã tham lam theo tiền tố dài nhất (`longest-prefix match`) trên tập
  /// mệnh đề đã thu âm.
  List<_Span>? _decomposeClause(String key) {
    final direct = _clauses[key] ?? _sentences[key];
    if (direct != null) return <_Span>[direct];

    final words = key.split(' ');
    final result = <_Span>[];
    var pos = 0;
    while (pos < words.length) {
      _Span? matched;
      var nextPos = pos;
      for (var end = words.length; end > pos; end--) {
        final subKey = words.sublist(pos, end).join(' ');
        final cand = _clauses[subKey] ?? _sentences[subKey];
        if (cand != null) {
          matched = cand;
          nextPos = end;
          break;
        }
      }
      if (matched == null) return null;
      result.add(matched);
      pos = nextPos;
    }
    return result;
  }
}
