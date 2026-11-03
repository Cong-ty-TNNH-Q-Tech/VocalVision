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
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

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

  Float32List _decodeSpan(_Span span) => encoding == 'pcm16le'
      ? decodePcm16Le(_blob, span.offset, span.length)
      : decodeUlawSignMag(_blob, span.offset, span.length);

  /// Chuẩn hóa chuỗi tra cứu giống hệt `norm_key` lúc đóng gói.
  static String normalizeKey(String text) {
    final lower = text.trim().toLowerCase();
    final noPunct = lower.replaceAll(RegExp(r'''[.!?,;:"'()]'''), ' ');
    return noPunct.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Thử tổng hợp câu `text` ở tốc độ `speed` (`0.50..1.40`).
  /// Trả về `null` nếu câu có từ nằm ngoài kho giọng VieNeu đóng gói sẵn.
  SynthesizedAudio? trySynthesize(String text, {double speed = 0.85}) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    final sw = Stopwatch()..start();

    // 1. Khớp nguyên câu thu âm liền mạch
    final fullKey = normalizeKey(trimmed);
    final exact = _sentences[fullKey] ?? _clauses[fullKey];
    if (exact != null) {
      final rawSamples = _decodeSpan(exact);
      final stretched = _applySpeed(rawSamples, speed);
      final normalized = normalize(stretched, target: 0.82);
      final wav = encodeWav16(normalized, sampleRate);
      sw.stop();
      return SynthesizedAudio(
        wav: wav,
        sampleRate: sampleRate,
        seconds: normalized.length / sampleRate,
        synthMs: sw.elapsedMilliseconds,
      );
    }

    // 2. Tách câu theo dấu ngắt nhịp (.,;:) và ghép từ kho mệnh đề
    final pieces = _parsePieces(trimmed);
    if (pieces == null || pieces.isEmpty) return null;

    final chunks = <Float32List>[];
    var totalSamples = 0;
    final clampedSpeed = speed.clamp(0.45, 1.50);
    // Khi đọc chậm thì khoảng nghỉ giữa các mệnh đề cũng giãn ra tự nhiên
    final pauseScale = (0.85 / clampedSpeed).clamp(0.65, 1.85);
    final intraGapSamples = ((0.022 * sampleRate) * pauseScale).round();

    for (var pIdx = 0; pIdx < pieces.length; pIdx++) {
      final piece = pieces[pIdx];
      for (var sIdx = 0; sIdx < piece.spans.length; sIdx++) {
        final span = piece.spans[sIdx];
        final decoded = _decodeSpan(span);
        final stretched = _applySpeed(decoded, clampedSpeed);
        chunks.add(stretched);
        totalSamples += stretched.length;

        if (sIdx + 1 < piece.spans.length && intraGapSamples > 0) {
          final gap = Float32List(intraGapSamples);
          chunks.add(gap);
          totalSamples += gap.length;
        }
      }

      if (pIdx + 1 < pieces.length && piece.pauseAfterMs > 0) {
        final pauseSamples = ((piece.pauseAfterMs / 1000.0) * sampleRate * pauseScale).round();
        if (pauseSamples > 0) {
          final silence = Float32List(pauseSamples);
          chunks.add(silence);
          totalSamples += silence.length;
        }
      }
    }

    if (totalSamples == 0) return null;
    final merged = Float32List(totalSamples);
    var offset = 0;
    for (final c in chunks) {
      merged.setRange(offset, offset + c.length, c);
      offset += c.length;
    }

    final finalSamples = normalize(merged, target: 0.82);
    final wav = encodeWav16(finalSamples, sampleRate);
    sw.stop();
    return SynthesizedAudio(
      wav: wav,
      sampleRate: sampleRate,
      seconds: finalSamples.length / sampleRate,
      synthMs: sw.elapsedMilliseconds,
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
      var pauseMs = 95;
      if (i + 1 < matches.length) {
        final nextPart = matches[i + 1].group(0)!;
        if (RegExp(r'^[.!?;:,]+$').hasMatch(nextPart)) {
          if (nextPart.contains('.') || nextPart.contains('!') || nextPart.contains('?')) {
            pauseMs = 190;
          } else if (nextPart.contains(';') || nextPart.contains(':')) {
            pauseMs = 155;
          } else {
            pauseMs = 90;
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
