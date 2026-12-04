/// Test tầng đặt lịch lời nói và kênh rung - phần mà mắt không kiểm được.
///
/// Toàn bộ chạy không FFI và không plugin audio: `SpeechSynthesizer` (sherpa) và
/// `AudioOut` (audioplayers) là interface nên thay được bằng bản giả. Nhờ vậy mọi
/// máy đều chạy được file này, kể cả máy chưa cài Android SDK.
///
/// Những bất biến được chốt ở đây đều là lỗi từng bị phát hiện trong code review
/// và đều kết luận theo hướng an toàn cho người khiếm thị:
///  * Im lặng không được tắt luôn rung - rung là kênh độc lập cuối cùng.
///  * Lời hướng dẫn dài (consent 6 câu) không được mất câu nào.
///  * Im lặng giữa lúc đang đọc không được làm kẹt hàng đợi (RangeError).
///  * Isolate treo thì phải timeout, báo mất giọng, và hàng đợi còn sống.
///  * CRITICAL chen ngang phải đến loa trước, câu cũ bị vứt không phát lại.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vocal_vision/app/guard_controller.dart';
import 'package:vocal_vision/app/settings_store.dart';
import 'package:vocal_vision/app/voice_command.dart';
import 'package:vocal_vision/engine/alert_engine.dart';
import 'package:vocal_vision/engine/class_spec.dart';
import 'package:vocal_vision/engine/detection.dart';
import 'package:vocal_vision/engine/geometry.dart';
import 'package:vocal_vision/engine/settings.dart';
import 'package:vocal_vision/engine/phrasing.dart';
import 'package:vocal_vision/engine/risk.dart';
import 'package:vocal_vision/tts/hybrid_synthesizer.dart';
import 'package:vocal_vision/tts/speech_service.dart';
import 'package:vocal_vision/tts/speech_worker.dart';
import 'package:vocal_vision/tts/vieneu_composer.dart';
import 'package:vocal_vision/tts/wav.dart';
import 'package:vocal_vision/ui/copy.dart';

/// Bộ tổng hợp giả. `gate` mô phỏng isolate bận/treo: câu nào cũng chờ tới khi
/// test mở cổng, nên test nắm được đúng lúc nào hàng đợi đang chuyển động.
class FakeSynth implements SpeechSynthesizer {
  final List<String> requests = [];
  int cancels = 0;
  bool disposed = false;

  /// true -> mọi câu ném lỗi ngay (sherpa chết, hết RAM...).
  bool throws = false;

  /// true -> bộ máy đã CHẾT hẳn, như khi isolate nhận `onExit`. Khác `throws`:
  /// chết thì không câu nào còn được nhận, và hàng đợi phải sang `broken` NGAY
  /// thay vì chờ hết trần thời gian của từng câu.
  bool dead = false;

  /// Khi set, `synthesize` trả future của completer này thay vì tiếng giả.
  Completer<SynthesizedAudio>? gate;

  @override
  int get sampleRate => 22050;

  @override
  bool get healthy => !disposed && !dead;

  static SynthesizedAudio audio([double seconds = 0.2]) => SynthesizedAudio(
    wav: Uint8List(8),
    sampleRate: 22050,
    seconds: seconds,
    synthMs: 3,
  );

  @override
  Future<SynthesizedAudio> synthesize(String text, {double speed = 1.0}) async {
    if (!healthy) throw StateError('bộ máy giọng nói đã tắt');
    requests.add(text);
    if (throws) throw StateError('sherpa died');
    final g = gate;
    if (g != null) return g.future;
    return audio();
  }

  @override
  void cancelPending() => cancels++;

  @override
  Future<void> dispose() async => disposed = true;
}

/// Loa giả: mặc định xong ngay; `slow` mô phỏng một câu đang đọc dở để test lệnh
/// cắt (chen ngang / Im lặng) có thứ gì đó thật để cắt.
class FakeOut implements AudioOut {
  final List<double> played = [];
  final List<Uint8List> wavs = [];
  int stops = 0;
  bool disposed = false;
  bool slow = false;

  Completer<void>? _pending;

  @override
  Future<void> play(Uint8List wav, double seconds) async {
    wavs.add(wav);
    played.add(seconds);
    if (!slow) return;
    final c = Completer<void>();
    _pending = c;
    await c.future;
  }

  @override
  Future<void> stop() async {
    stops++;
    final p = _pending;
    _pending = null;
    if (p != null && !p.isCompleted) p.complete();
  }

  @override
  Future<void> dispose() async => disposed = true;
}

Alert alert(String text, {Tier tier = Tier.critical, bool preempt = false}) => Alert(
  key: text,
  kind: 'alert',
  text: text,
  tier: tier,
  zone: Zone.center,
  band: Band.near,
  meters: 1.0,
  risk: 0.9,
  preempt: preempt,
  tMs: 0,
);

Future<void> waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 2),
  String why = 'điều kiện không thành',
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  if (!condition()) throw StateError('hết ${timeout.inMilliseconds} ms: $why');
}

/// Lỗi không bắt được trong future `unawaited` (đường đi của `_pump`) sẽ làm test
/// fail, nên chỉ cần đảm bảo khung binding là đủ.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> haptics;

  setUp(() {
    haptics = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'HapticFeedback.vibrate') {
            haptics.add('${call.arguments}');
          }
          return null;
        });
  });

  SpeechService readyService({
    FakeSynth? synth,
    FakeOut? out,
    Duration synthTimeout = const Duration(seconds: 8),
  }) {
    final service = SpeechService(out: out ?? FakeOut(), synthTimeout: synthTimeout);
    service.attachSynthesizer(synth ?? FakeSynth());
    return service;
  }

  Future<SettingsStore> openStore() async {
    SharedPreferences.setMockInitialValues({});
    return SettingsStore.open();
  }

  group('hàng đợi lời nói', () {
    test('consent 6 câu: backlog giữ đủ, không backlog thì mất 2 câu cuối', () async {
      // Cùng một lúc nạp 6 câu: đây chính xác là những gì ConsentScreen làm.
      final gate = Completer<SynthesizedAudio>();
      final synth = FakeSynth()..gate = gate;
      final kept = readyService(synth: synth);
      final lost = readyService(synth: FakeSynth()..gate = gate);

      const lines = ['a', 'b', 'c', 'd', 'e', 'f'];
      final acceptedNormal = <String>[];
      for (final line in lines) {
        expect(
          kept.enqueue(Utterance(line, tag: 'consent'), backlog: true),
          isTrue,
          reason: 'backlog phải nhận cả 6 câu',
        );
        if (lost.enqueue(Utterance(line, tag: 'consent'))) acceptedNormal.add(line);
      }

      expect(kept.backlog, lines.length);
      expect(lost.backlog, SpeechService.maxQueue);
      expect(acceptedNormal, ['a', 'b', 'c', 'd']);
      // Bug cũ: 2 câu bị bỏ KHÔNG AI BÁO. droppedCount là bằng chứng duy nhất.
      expect(lost.droppedCount, lines.length - SpeechService.maxQueue);

      gate.complete(FakeSynth.audio());
      await waitUntil(() => kept.spokenCount == lines.length, why: '6 câu phải đọc hết');
      await waitUntil(() => lost.spokenCount == SpeechService.maxQueue);
      await kept.dispose();
      await lost.dispose();
    });

    test('CRITICAL chen ngang: câu thường đang chờ bị xóa, khẩn tới loa trước', () async {
      final gate = Completer<SynthesizedAudio>();
      final synth = FakeSynth()..gate = gate;
      // `slow = true`: loa thật sự còn đang đọc dở khi câu khẩn tới. Để mặc định
      // (play xong ngay) thì `Future.any` luôn thắng bằng nhánh 'done' và test
      // này xanh dù lệnh cắt lời chưa từng chạy.
      final out = FakeOut()..slow = true;
      final service = readyService(synth: synth, out: out);

      expect(service.enqueue(Utterance('đang đọc dở', tag: 'summary')), isTrue);
      expect(service.enqueue(Utterance('chờ 1', tag: 'info')), isTrue);
      expect(service.enqueue(Utterance('chờ 2', tag: 'info')), isTrue);
      await waitUntil(() => synth.requests.length == 1);

      expect(service.enqueue(Utterance('NGUY HIỂM', preempt: true, tag: 'alert')), isTrue);
      expect(service.backlog, 1, reason: 'chen ngang phải dọn lời thường đang xếp hàng');
      expect(synth.cancels, 1, reason: 'phải hủy phần đang tổng hợp dở, không để câu '
          'khẩn chờ trọn lượt của câu đã bị vô hiệu');

      gate.complete(FakeSynth.audio());
      await waitUntil(() => out.played.length == 1);
      // Câu cũ (đã bị generation vô hiệu) không được phát, và hai câu thường
      // trong hàng không bao giờ được tổng hợp -> không tốn công vô ích.
      expect(synth.requests, ['đang đọc dở', 'NGUY HIỂM']);
      expect(service.spokenCount, 1);

      // CRITICAL thứ hai đến lúc câu thứ nhất ĐANG PHÁT: phải cắt thật.
      expect(service.enqueue(Utterance('TRÁNH RA', preempt: true, tag: 'alert')), isTrue);
      await waitUntil(() => out.stops >= 1, why: 'chen ngang phải cắt lời đang phát');
      await waitUntil(() => out.played.length == 2);
      expect(synth.requests, ['đang đọc dở', 'NGUY HIỂM', 'TRÁNH RA']);
      expect(service.spokenCount, 2);
      await service.dispose();
    });

    test('Im lặng giữa lúc đang đọc: không RangeError, hàng trống, đọc tiếp được', () async {
      final gate = Completer<SynthesizedAudio>();
      final synth = FakeSynth()..gate = gate;
      final out = FakeOut();
      final service = readyService(synth: synth, out: out);

      expect(service.enqueue(Utterance('câu một')), isTrue);
      await waitUntil(() => synth.requests.length == 1);
      expect(service.enqueue(Utterance('câu hai')), isTrue);
      expect(service.enqueue(Utterance('câu ba')), isTrue);

      service.setMuted(true);
      expect(service.backlog, 0);
      expect(synth.cancels, 1, reason: 'phải hủy lời đang tổng hợp dở trong isolate');

      // Đây là chỗ code cũ nổ RangeError: hàng đợi đã rỗng mà `removeAt(0)`.
      gate.complete(FakeSynth.audio());
      await waitUntil(() => !service.speaking, why: '_pump phải về chứ không kẹt');
      expect(service.spokenCount, 0, reason: 'đã Im lặng thì câu dở dang bị vứt');
      expect(out.played, isEmpty);

      // Bằng chứng hàng đợi còn sống: bỏ Im lặng rồi nói được tiếp.
      service.setMuted(false);
      expect(service.enqueue(Utterance('câu sau khi bật lại tiếng')), isTrue);
      await waitUntil(() => service.spokenCount == 1);
      await service.dispose();
    });

    test('isolate treo: timeout 3 câu thì báo mất giọng bằng rung, hàng không kẹt', () async {
      final synth = FakeSynth()..gate = Completer<SynthesizedAudio>();
      final service = readyService(synth: synth, synthTimeout: const Duration(milliseconds: 60));

      for (final line in const ['a', 'b', 'c']) {
        expect(service.enqueue(Utterance(line)), isTrue);
      }
      await waitUntil(() => service.phase == SpeechPhase.broken, timeout: const Duration(seconds: 4));
      expect(service.error, contains('TimeoutException'));
      // Mất giọng thì không còn cách nào *nói* ra, nên phải rung.
      expect(haptics, contains('HapticFeedbackType.heavyImpact'));
      expect(service.enqueue(Utterance('d')), isFalse);
      expect(service.speaking, isFalse, reason: '_pump phải nhả ra, không kẹt vĩnh viễn');

      // Nạp bộ tổng hợp lành thì hàng đợi chạy lại - chứng minh không chết hẳn.
      service.attachSynthesizer(FakeSynth());
      expect(service.enqueue(Utterance('e')), isTrue);
      await waitUntil(() => service.spokenCount == 1);
      await service.dispose();
    });

    test('isolate CHẾT (onExit): broken ngay, không đốt 8 giây cho từng câu', () async {
      // Đây là cái bẫy mà bản trước vướng: onExit chỉ fail các câu đang chờ chứ
      // không đánh dấu bộ máy đã chết, nên mỗi câu sau đó chờ trọn synthTimeout
      // và phải ~24 s (3 câu x 8 s) app mới nhận ra mình câm.
      final synth = FakeSynth();
      final service = readyService(
        synth: synth,
        synthTimeout: const Duration(seconds: 8),
      );
      expect(service.enqueue(Utterance('câu một')), isTrue);
      await waitUntil(() => synth.requests.length == 1);

      synth.dead = true;
      expect(service.enqueue(Utterance('câu hai')), isTrue);

      await waitUntil(
        () => service.phase == SpeechPhase.broken,
        timeout: const Duration(seconds: 2),
        why: 'phải chuyển sang broken ngay, không chờ hết synthTimeout',
      );
      expect(service.error, contains('đã tắt'));
      expect(haptics, contains('HapticFeedbackType.heavyImpact'));
      expect(synth.requests, ['câu một'], reason: 'sau khi chết không được nạp thêm câu');
      expect(service.enqueue(Utterance('câu ba')), isFalse);
      await service.dispose();
    });

    test('synthesize bắn lỗi: câu bị bỏ, đếm đủ 3 là broken + rung', () async {
      final bad = FakeSynth();
      bad.throws = true;
      final service = readyService(synth: bad);
      for (final line in const ['a', 'b', 'c']) {
        service.enqueue(Utterance(line));
      }
      await waitUntil(() => service.phase == SpeechPhase.broken, timeout: const Duration(seconds: 4));
      expect(service.error, contains('sherpa died'));
      expect(service.speaking, isFalse);
      expect(haptics, contains('HapticFeedbackType.heavyImpact'));
      await service.dispose();
    });

    test('SpeechService: gán đè synthesizer sẽ tự động dispose worker cũ chống rò rỉ isolate', () async {
      final synth1 = FakeSynth();
      final synth2 = FakeSynth();
      final service = readyService(synth: synth1);

      service.attachSynthesizer(synth2);
      expect(synth1.disposed, isTrue);
      expect(synth2.disposed, isFalse);

      await service.dispose();
      expect(synth2.disposed, isTrue);
      expect(service.isDisposed, isTrue);
    });

    test('Im lặng: announce/enqueue trả false để caller còn rung thay lời', () async {
      final service = readyService();
      service.setMuted(true);
      expect(service.announce('thử'), isFalse);
      expect(service.enqueue(Utterance('thử')), isFalse);
      // muted thì KHÔNG tính là rơi cảnh báo: người dùng đã chủ động tắt tiếng.
      expect(service.droppedCount, 0);
      expect(service.backlog, 0);
      await service.dispose();
    });

    test('dispose đóng cả loa lẫn bộ tổng hợp - không để isolate sống sót', () async {
      final synth = FakeSynth();
      final out = FakeOut();
      final service = readyService(synth: synth, out: out);
      await service.dispose();
      expect(synth.disposed, isTrue);
      expect(out.disposed, isTrue);
      expect(service.phase, SpeechPhase.off);
    });
  });

  group('rung và tiếng là hai kênh độc lập', () {
    test('Im lặng vẫn rung theo đúng tier', () async {
      final store = await openStore();
      final speech = readyService();
      speech.setMuted(true);
      final controller = GuardController(speech: speech, store: store);

      controller.emitAlerts([
        alert('nguy hiểm', tier: Tier.critical),
        alert('cảnh báo', tier: Tier.warning),
        alert('info', tier: Tier.info),
      ]);

      expect(haptics, [
        'HapticFeedbackType.heavyImpact',
        'HapticFeedbackType.mediumImpact',
        'HapticFeedbackType.selectionClick',
      ], reason: 'tắt tiếng không được tắt luôn kênh rung');
      expect(controller.alertsSpoken, 0);
      expect(controller.alertsDropped, 3, reason: 'phải đếm được cảnh báo không nói ra');
      expect(controller.log, isEmpty);
      await speech.dispose();
    });

    test('bật tiếng: vừa rung vừa vào log, đếm alertsSpoken', () async {
      final store = await openStore();
      final speech = readyService();
      final controller = GuardController(speech: speech, store: store);

      controller.emitAlerts([alert('bên phải có xe', tier: Tier.critical)]);
      await waitUntil(() => speech.spokenCount == 1);

      expect(haptics, ['HapticFeedbackType.heavyImpact']);
      expect(controller.alertsSpoken, 1);
      expect(controller.alertsDropped, 0);
      expect(controller.log.single.text, 'bên phải có xe');
      await speech.dispose();
    });

    test('tốc độ đọc: chuẩn hóa VITS chậm lại rõ rệt và không tự cắt câu CRITICAL trùng', () async {
      // Mức 0.70x phải cho vitsSpeed nhỏ hơn hẳn mức 1.0x và silenceScale > 1.0
      expect(effectiveVitsSpeed(0.70), lessThan(0.50));
      expect(effectiveVitsSpeed(0.55), lessThan(effectiveVitsSpeed(0.70)));
      expect(effectiveSilenceScale(0.70), greaterThan(1.4));

      final out = FakeOut()..slow = true;
      final synth = FakeSynth();
      final service = readyService(synth: synth, out: out);

      expect(
        service.enqueue(Utterance('Dừng lại. Xe máy phía trước.', preempt: true, tag: 'alert')),
        isTrue,
      );
      await waitUntil(() => out.played.length == 1);
      final stopsBefore = out.stops;

      // Câu CRITICAL y hệt đến tiếp khi câu đầu đang phát -> không được cắt ngang
      expect(
        service.enqueue(Utterance('Dừng lại. Xe máy phía trước.', preempt: true, tag: 'alert')),
        isFalse,
      );
      expect(out.stops, stopsBefore, reason: 'cùng một câu CRITICAL đang phát thì phải để đọc trọn câu');
      await service.dispose();
    });
  });

  group('VieNeu Neural & HybridSpeechSynthesizer (FE)', () {
    late VieNeuComposer composer;

    setUpAll(() {
      final jsonFile = File('assets/tts/vieneu_voicepack.json');
      final binFile = File('assets/tts/vieneu_voicepack.bin');
      expect(jsonFile.existsSync(), isTrue, reason: 'phải có vieneu_voicepack.json trong assets/tts');
      expect(binFile.existsSync(), isTrue, reason: 'phải có vieneu_voicepack.bin trong assets/tts');
      composer = VieNeuComposer.fromJsonAndBlob(
        jsonFile.readAsStringSync(),
        binFile.readAsBytesSync(),
      );
    });

    test('ghép được 100% câu cảnh báo của mọi lớp bật mặc định + câu hướng dẫn', () {
      for (final line in consentSpoken) {
        final audio = composer.trySynthesize(line, speed: 0.85);
        expect(audio, isNotNull, reason: 'thiếu câu consent: $line');
        expect(audio!.wav.length, greaterThan(1000));
      }
      for (final sec in helpSections) {
        for (final line in sec.spoken) {
          final audio = composer.trySynthesize(line, speed: 0.85);
          expect(audio, isNotNull, reason: 'thiếu câu trợ giúp: $line');
        }
      }

      var count = 0;
      for (final spec in enabledSpecs()) {
        for (final zone in Zone.values) {
          for (final band in const [Band.near, Band.mid, Band.far]) {
            for (final tier in const [Tier.critical, Tier.warning, Tier.info]) {
              for (final closing in const [false, true]) {
                final subj = Subject.fromSpec(
                  spec,
                  zone,
                  band,
                  tier,
                  1.5,
                  closing: closing,
                  overhead: spec.overhead,
                );
                final text = alertText(subj, 'vi');
                final audio = composer.trySynthesize(text, speed: 0.85);
                expect(audio, isNotNull, reason: 'VieNeu không ghép được câu: "$text"');
                expect(audio!.seconds, greaterThan(0.25));
                count++;
              }
            }
          }
        }
      }
      expect(count, greaterThan(500));

      // Kiểm tra câu summarize
      final sumText = summarize([
        Subject.fromSpec(getSpec(0), Zone.center, Band.mid, Tier.warning, 2.2),
        Subject.fromSpec(getSpec(3), Zone.left, Band.near, Tier.critical, 1.1),
      ], 'vi');
      final sumAudio = composer.trySynthesize(sumText, speed: 0.85);
      expect(sumAudio, isNotNull, reason: 'VieNeu phải ghép được câu tóm tắt: "$sumText"');
    });

    test('WSOLA kéo giãn thời lượng theo đúng tốc độ mà không hỏng WAV', () {
      const sentence = 'Dừng lại. Xe máy phía trước, đang tới rất nhanh.';
      final slow = composer.trySynthesize(sentence, speed: 0.55)!;
      final normal = composer.trySynthesize(sentence, speed: 0.85)!;
      final fast = composer.trySynthesize(sentence, speed: 1.15)!;

      expect(composer.sampleRate, 24000, reason: 'VieNeu v3 Turbo chuẩn phòng thu 24 kHz');
      expect(composer.encoding, 'pcm16le', reason: 'PCM 16-bit không nhiễu lượng tử u-law');
      expect(slow.seconds, greaterThan(normal.seconds * 1.35));
      expect(normal.seconds, greaterThan(fast.seconds * 1.15));
    });

    test('HybridSpeechSynthesizer ưu tiên VieNeu và chuẩn hóa câu động cho VITS', () async {
      final fallback = FakeSynth();
      final hybrid = HybridSpeechSynthesizer(
        fallback: fallback,
        vieneu: composer,
        mode: TtsEngineMode.auto,
        language: 'vi',
      );

      final alertAudio = await hybrid.synthesize(
        'Cẩn thận. Người phía trước, cách hai bước.',
        speed: 0.85,
      );
      expect(hybrid.lastBackendUsed, 'vieneu');
      expect(alertAudio.wav.length, greaterThan(1000));
      expect(fallback.requests, isEmpty, reason: 'câu đã có trong VieNeu thì không gọi VITS');

      // Câu động có số FPS/ms -> lùi về VITS với chuỗi đã chuẩn hóa tiếng Việt
      await hybrid.synthesize('Đang quét 12.5 fps, 45 ms mỗi khung', speed: 0.85);
      expect(hybrid.lastBackendUsed, 'piper-vits');
      expect(
        fallback.requests.single,
        'Đang quét 12 phẩy 5 khung hình mỗi giây, 45 mi li giây mỗi khung',
      );
    });

    test('HybridSpeechSynthesizer: fallback VITS chết nhưng VieNeu còn sống thì healthy vẫn true và tiếp tục đọc cảnh báo', () async {
      final fallback = FakeSynth();
      final hybrid = HybridSpeechSynthesizer(
        fallback: fallback,
        vieneu: composer,
        mode: TtsEngineMode.auto,
        language: 'vi',
      );

      expect(hybrid.healthy, isTrue);

      // Cho tầng VITS chết hẳn
      fallback.dead = true;
      expect(fallback.healthy, isFalse);

      // Hybrid vẫn healthy vì còn tầng VieNeu
      expect(hybrid.healthy, isTrue);

      // Câu cảnh báo đường phố vẫn được VieNeu phát bình thường
      final alertAudio = await hybrid.synthesize(
        'Cẩn thận. Người phía trước, cách hai bước.',
        speed: 0.85,
      );
      expect(hybrid.lastBackendUsed, 'vieneu');
      expect(alertAudio.wav.length, greaterThan(1000));
      expect(fallback.requests, isEmpty);

      // Nếu cả VieNeu cũng null thì hybrid mới unhealthy
      final noVieneuHybrid = HybridSpeechSynthesizer(
        fallback: fallback,
        vieneu: null,
      );
      expect(noVieneuHybrid.healthy, isFalse);
    });

    test('Âm thanh không gian 3D (Binaural Radar Sonar) tạo WAV Stereo 2 kênh chuẩn hướng Trái/Giữa/Phải', () {
      final mono = composer.trySynthesize('Cẩn thận. Người bên trái, cách hai bước.', speed: 0.85)!;
      final leftSpatial = applySpatialRadarCue(
        mono.wav,
        zone: Zone.left,
        tier: Tier.warning,
        meters: 1.5,
      );
      final rightSpatial = applySpatialRadarCue(
        mono.wav,
        zone: Zone.right,
        tier: Tier.critical,
        meters: 1.0,
      );

      final bdLeft = ByteData.sublistView(leftSpatial.wav);
      expect(bdLeft.getUint16(22, Endian.little), 2, reason: 'WAV 3D phải có 2 kênh Stereo');
      expect(leftSpatial.seconds, greaterThan(mono.seconds), reason: 'phải cộng thêm thời lượng xung Sonar');

      // Tính tổng năng lượng kênh Trái vs kênh Phải
      (double, double) channelEnergy(Uint8List stereoWav) {
        final d = ByteData.sublistView(stereoWav);
        final frames = (stereoWav.length - 44) ~/ 4;
        var eL = 0.0;
        var eR = 0.0;
        var at = 44;
        for (var i = 0; i < frames; i++) {
          final l = d.getInt16(at, Endian.little) / 32768.0;
          final r = d.getInt16(at + 2, Endian.little) / 32768.0;
          eL += l * l;
          eR += r * r;
          at += 4;
        }
        return (eL, eR);
      }

      final (lEnergyL, lEnergyR) = channelEnergy(leftSpatial.wav);
      final (rEnergyL, rEnergyR) = channelEnergy(rightSpatial.wav);
      expect(lEnergyL, greaterThan(lEnergyR * 2.5), reason: 'Zone.left phải dồn năng lượng sang tai trái');
      expect(rEnergyR, greaterThan(rEnergyL * 2.5), reason: 'Zone.right phải dồn năng lượng sang tai phải');
    });

    test('VoiceCommandMatcher nhận diện chính xác câu lệnh tiếng Việt có dấu và không dấu', () {
      expect(VoiceCommandMatcher.match('Bắt đầu canh đường'), VoiceIntent.startGuard);
      expect(VoiceCommandMatcher.match('mo camera'), VoiceIntent.startGuard);
      expect(VoiceCommandMatcher.match('Dừng lại ngay'), VoiceIntent.stopGuard);
      expect(VoiceCommandMatcher.match('tat camera'), VoiceIntent.stopGuard);
      expect(VoiceCommandMatcher.match('Trước mặt có gì thế'), VoiceIntent.describe);
      expect(VoiceCommandMatcher.match('mo ta xung quanh'), VoiceIntent.describe);
      expect(VoiceCommandMatcher.match('Đọc chậm lại một chút'), VoiceIntent.slower);
      expect(VoiceCommandMatcher.match('Đọc nhanh lên'), VoiceIntent.faster);
      expect(VoiceCommandMatcher.match('Im lặng'), VoiceIntent.mute);
      expect(VoiceCommandMatcher.match('Bật tiếng lên'), VoiceIntent.unmute);
      expect(VoiceCommandMatcher.match('Bật âm thanh vòm 3D'), VoiceIntent.spatialOn);
      expect(VoiceCommandMatcher.match('Kiểm tra trạng thái'), VoiceIntent.status);
      expect(VoiceCommandMatcher.match('Giả lập tình huống'), VoiceIntent.simulate);
      expect(VoiceCommandMatcher.match('Đổi camera trước sau'), VoiceIntent.switchCamera);
      expect(VoiceCommandMatcher.match('xoay cam'), VoiceIntent.switchCamera);
    });

    test('triggerEmulatorSimulation phát tuần tự 10 kịch bản đường phố VN + Depth kèm hộp HUD và 3D Sonar', () async {
      final store = await openStore();
      final out = FakeOut();
      final speech = readyService(out: out);
      final controller = GuardController(speech: speech, store: store);

      // 1/10: Người bên trái + Chó nhỏ bên phải
      controller.triggerEmulatorSimulation();
      expect(controller.isSimulating, isTrue);
      expect(controller.simStep, 1);
      expect(controller.lastObjects, hasLength(2));
      expect(controller.lastObjects.first.zone, Zone.left);

      // 2/10: Xe máy lao tới chính diện + Người bên phải
      controller.triggerEmulatorSimulation();
      expect(controller.lastObjects.first.tier, Tier.critical);
      expect(controller.lastObjects.first.zone, Zone.center);

      // 3/10: Ô tô áp sát phải + Xe buýt trái
      controller.triggerEmulatorSimulation();
      expect(controller.lastObjects.first.zone, Zone.right);

      // 4/10: Đa vật cản (Người + Xe đạp)
      controller.triggerEmulatorSimulation();
      expect(controller.lastObjects.length, 2);

      // 5/10: Đường phố VN — Ổ gà sâu + Cọc tiêu
      controller.triggerEmulatorSimulation();
      expect(controller.lastObjects.first.specKey, 'pothole');
      expect(controller.lastObjects[1].specKey, 'traffic_cone');

      // 6/10: Đường phố VN — Cầu thang + Cột điện
      controller.triggerEmulatorSimulation();
      expect(controller.lastObjects.first.specKey, 'stairs');
      expect(controller.lastObjects[1].specKey, 'utility_pole');

      // 7/10: Đường phố VN — Rào chắn + Cọc tiêu + Xe máy
      controller.triggerEmulatorSimulation();
      expect(controller.lastObjects, hasLength(3));
      expect(controller.lastObjects.first.specKey, 'barrier');

      // 8/10: Đường phố VN — Cửa kính trong suốt
      controller.triggerEmulatorSimulation();
      expect(controller.lastObjects.first.specKey, 'glass_door');
      expect(controller.lastObjects.first.overhead, isTrue);

      // 9/10: Depth Anything V2 — Bậc tụt xuống + Vật cản lạ
      controller.triggerEmulatorSimulation();
      expect(controller.lastObjects, isEmpty);
      expect(controller.lastDepthAnalysis?.hazards, hasLength(2));

      // 10/10: Đường thoáng
      controller.triggerEmulatorSimulation();
      expect(controller.isSimulating, isFalse);
      expect(controller.lastObjects, isEmpty);
      expect(controller.lastDepthAnalysis, isNull);

      await waitUntil(() => speech.spokenCount >= 1);
      await speech.dispose();
    });

    test('PureVieNeuFallback ném lỗi khi câu ngoài từ điển thay vì đọc sai câu mặc định', () {
      final fallback = PureVieNeuFallback(composer);
      expect(
        () => fallback.synthesize('Câu này hoàn toàn không có trong từ điển 98765'),
        throwsA(isA<StateError>()),
      );
    });

    test('AlertEngine: khi enqueue từ chối câu nói, onAlertRejected hoàn tác mốc thời gian không bị dính cooldown', () {
      final eng = AlertEngine(GuardSettings(announceDisclaimer: false), clock: () => 0);
      final det = RawDetection(
        trackId: 1,
        cocoId: 0,
        conf: 0.9,
        box: const Box(200, 200, 400, 450),
      );

      // Khung 1: phát sinh cảnh báo
      final res1 = eng.process([det], 640, 480, tMs: 100);
      expect(res1.alerts, isNotEmpty);
      final alert = res1.alerts.first;

      // Giả lập hàng đợi từ chối câu nói (muted hoặc queue đầy)
      eng.onAlertRejected(alert, wasAnySpoken: false);

      // Khung 2: chỉ 50ms sau (chưa tới cooldown 5000ms)
      final res2 = eng.process([det], 640, 480, tMs: 150);
      // Vì đã hoàn tác lastSpokenMs, cảnh báo được tạo lại ngay lập tức
      expect(res2.alerts, isNotEmpty);
      expect(res2.alerts.first.key, equals(alert.key));
    });

    test('GuardController xử lý vòng đời ứng dụng: inactive không tắt camera, paused mới tạm dừng', () async {
      SharedPreferences.setMockInitialValues({});
      final pref = await SharedPreferences.getInstance();
      final store = SettingsStore(pref);
      final speech = readyService();
      final controller = GuardController(speech: speech, store: store);

      controller.phase = GuardPhase.running;
      // Khi hiện hộp thoại xin quyền Camera/Micro hoặc kéo thanh thông báo, Android phát inactive
      controller.didChangeAppLifecycleState(AppLifecycleState.inactive);
      expect(controller.phase, GuardPhase.running);

      // Khi thực sự chuyển ứng dụng sang nền, Android phát paused
      controller.didChangeAppLifecycleState(AppLifecycleState.paused);

      expect(controller.phase, isNot(GuardPhase.running));
      expect(controller.statusMessage, contains('Tạm dừng'));

      await Future<void>.delayed(const Duration(milliseconds: 50));
      await speech.dispose();
      controller.dispose();
    });

    test('phản hồi đổi tốc độ không dùng preempt cắt cảnh báo CRITICAL đang đọc', () async {
      final out = FakeOut()..slow = true;
      final speech = readyService(out: out);
      speech.enqueue(const Utterance('Dừng lại. Xe máy phía trước.', tier: Tier.critical, preempt: true));
      await waitUntil(() => speech.speaking);

      // Đổi tốc độ phát câu info (không preempt)
      speech.enqueue(const Utterance('Tốc độ đọc: 1.00 lần.', tag: 'speed', tier: Tier.info));

      // Thông báo announce không được cắt ngang cảnh báo CRITICAL đang phát
      speech.announce('Đã nhận diện lệnh.');

      expect(out.stops, 1, reason: 'CRITICAL đang đọc không bị cắt ngang bởi thông báo điều khiển');
      out.slow = false;
      await out.stop();
      await speech.dispose();
    });

    test('emitLiveAlerts: đang đọc vật cản thì critical mới KHÔNG cắt ngang mà xếp kế tiếp', () async {
      final out = FakeOut()..slow = true;
      final synth = FakeSynth();
      final speech = readyService(synth: synth, out: out);
      final store = await openStore();
      final controller = GuardController(speech: speech, store: store);

      controller.emitLiveAlerts([alert('Dừng lại. Người phía trước.', tier: Tier.critical, preempt: true)]);
      await waitUntil(() => out.played.length == 1);
      final stopsBefore = out.stops;
      haptics.clear();

      controller.emitLiveAlerts([
        const Alert(
          key: 'moto_1',
          kind: kindAlert,
          text: 'Dừng lại. Xe máy phía trước.',
          tier: Tier.critical,
          zone: Zone.center,
          band: Band.near,
          meters: 1.0,
          risk: 0.95,
          preempt: true,
          tMs: 100,
        ),
      ]);

      expect(out.stops, stopsBefore, reason: 'không được cắt câu vật cản đang đọc');
      expect(haptics, contains('HapticFeedbackType.heavyImpact'), reason: 'phải rung khẩn ngay');
      expect(speech.backlog, 1);

      out.slow = false;
      await out.stop();
      await waitUntil(() => speech.spokenCount == 2);
      expect(synth.requests, [
        'Dừng lại. Người phía trước.',
        'Dừng lại. Xe máy phía trước.',
      ]);
      await speech.dispose();
      controller.dispose();
    });

    test('emitLiveAlerts: critical thứ 3 thay thế critical thứ 2 đang chờ trong hàng đợi', () async {
      final out = FakeOut()..slow = true;
      final synth = FakeSynth();
      final speech = readyService(synth: synth, out: out);
      final store = await openStore();
      final controller = GuardController(speech: speech, store: store);

      controller.emitLiveAlerts([alert('Dừng lại. Câu một.', tier: Tier.critical, preempt: true)]);
      await waitUntil(() => out.played.length == 1);

      controller.emitLiveAlerts([
        const Alert(
          key: 'c2',
          kind: kindAlert,
          text: 'Dừng lại. Câu hai.',
          tier: Tier.critical,
          zone: Zone.left,
          band: Band.near,
          meters: 1.4,
          risk: 0.9,
          preempt: true,
          tMs: 100,
        ),
      ]);
      controller.emitLiveAlerts([
        const Alert(
          key: 'c3',
          kind: kindAlert,
          text: 'Dừng lại. Câu ba mới nhất.',
          tier: Tier.critical,
          zone: Zone.center,
          band: Band.near,
          meters: 0.9,
          risk: 0.98,
          preempt: true,
          tMs: 200,
        ),
      ]);

      expect(speech.backlog, 1, reason: 'chỉ giữ 1 cảnh báo khẩn mới nhất trong hàng chờ');

      out.slow = false;
      await out.stop();
      await waitUntil(() => speech.spokenCount == 2);
      expect(synth.requests, [
        'Dừng lại. Câu một.',
        'Dừng lại. Câu ba mới nhất.',
      ]);
      await speech.dispose();
      controller.dispose();
    });

    test('emitLiveAlerts: warning mới khi đang đọc vật cản bị hoãn và hoàn tác cooldown', () async {
      final out = FakeOut()..slow = true;
      final synth = FakeSynth();
      final speech = readyService(synth: synth, out: out);
      final store = await openStore();
      final controller = GuardController(speech: speech, store: store);
      final eng = AlertEngine(GuardSettings(announceDisclaimer: false), clock: () => 0);
      controller.engine = eng;

      controller.emitLiveAlerts([alert('Cẩn thận. Xe đạp bên trái.', tier: Tier.warning)]);
      await waitUntil(() => out.played.length == 1);
      final stopsBefore = out.stops;

      final det = RawDetection(
        trackId: 10,
        cocoId: 0,
        conf: 0.9,
        box: const Box(200, 200, 400, 450),
      );
      final res1 = eng.process([det], 640, 480, tMs: 100);
      expect(res1.alerts, isNotEmpty);

      controller.emitLiveAlerts(res1.alerts);
      expect(out.stops, stopsBefore);
      expect(speech.backlog, 0, reason: 'warning mới không dồn hàng chờ khi loa đang bận');

      final res2 = eng.process([det], 640, 480, tMs: 200);
      expect(res2.alerts, isNotEmpty, reason: 'phải hoàn tác cooldown để khung sau đọc lại ngay');

      out.slow = false;
      await out.stop();
      await speech.dispose();
      controller.dispose();
    });

    test('emitLiveAlerts: đang đọc summary/disclaimer dài thì critical vẫn chen ngang ngay', () async {
      final out = FakeOut()..slow = true;
      final synth = FakeSynth();
      final speech = readyService(synth: synth, out: out);
      final store = await openStore();
      final controller = GuardController(speech: speech, store: store);

      controller.emitLiveAlerts([
        const Alert(
          key: 'summary',
          kind: kindSummary,
          text: 'Phía trước có một người và một ghế băng ở xa.',
          tier: Tier.info,
          zone: Zone.center,
          band: Band.far,
          meters: 4.0,
          risk: 0.2,
          preempt: true,
          tMs: 0,
        ),
      ]);
      await waitUntil(() => out.played.length == 1);
      final stopsBefore = out.stops;

      controller.emitLiveAlerts([alert('Dừng lại. Ô tô phía trước.', tier: Tier.critical, preempt: true)]);
      await waitUntil(() => out.stops > stopsBefore, why: 'critical phải cắt câu tóm tắt dài');
      out.slow = false;
      await out.stop();
      await waitUntil(() => synth.requests.last == 'Dừng lại. Ô tô phía trước.');
      await speech.dispose();
      controller.dispose();
    });

    test('emitLiveAlerts: cùng một khung có nhiều loại cảnh báo chỉ chọn cảnh báo ưu tiên cao nhất', () async {
      final out = FakeOut();
      final synth = FakeSynth();
      final speech = readyService(synth: synth, out: out);
      final store = await openStore();
      final controller = GuardController(speech: speech, store: store);
      final eng = AlertEngine(GuardSettings(announceDisclaimer: false), clock: () => 0);
      controller.engine = eng;

      final det = RawDetection(
        trackId: 2,
        cocoId: 0,
        conf: 0.9,
        box: const Box(220, 220, 380, 440),
      );
      final res = eng.process([det], 640, 480, tMs: 100);
      final yoloWarn = res.alerts.first;
      const depthCrit = Alert(
        key: 'depth_dropoff',
        kind: kindDepth,
        text: 'Dừng lại. Có bậc xuống sâu phía trước.',
        tier: Tier.critical,
        zone: Zone.center,
        band: Band.near,
        meters: 1.0,
        risk: 0.96,
        preempt: true,
        tMs: 100,
      );
      const streetWarn = Alert(
        key: 'street_light',
        kind: kindStreet,
        text: 'Đèn đỏ phía trước. Hãy chờ.',
        tier: Tier.warning,
        zone: Zone.center,
        band: Band.ignore,
        meters: 3.0,
        risk: 0.0,
        preempt: false,
        tMs: 100,
      );

      controller.emitLiveAlerts([yoloWarn, depthCrit, streetWarn]);
      await waitUntil(() => speech.spokenCount == 1);
      expect(synth.requests, ['Dừng lại. Có bậc xuống sâu phía trước.']);
      expect(controller.alertsSpoken, 1);

      // YOLO warning bị nhường chỗ phải được hoàn tác cooldown riêng (sau minIntervalMs 1500ms,
      // trước cooldown 5000ms của warning) để không mất lượt nói.
      final resNext = eng.process([det], 640, 480, tMs: 1700);
      expect(resNext.alerts, isNotEmpty);

      await speech.dispose();
      controller.dispose();
    });
  });
}
