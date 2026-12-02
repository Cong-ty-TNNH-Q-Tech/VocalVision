/// Isolate tổng hợp tiếng nói - sherpa-onnx chạy ngoài luồng giao diện (nền tảng IO).
library;

import 'dart:async';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'speech_worker_types.dart';
import 'tts_assets.dart';
import 'wav.dart';

/// Proxy sang isolate nói. Lỗi FFI được dịch thành `StateError` có mô tả để UI
/// báo cho người dùng thay vì im lặng - với người khiếm thị, "không nghe thấy gì"
/// là hỏng chứ chưa phải an toàn.
class SpeechWorker implements SpeechSynthesizer {
  SpeechWorker._({
    required this.isolate,
    required this.jobPort,
    required this.receivePort,
    required this.subscription,
    required this.sampleRate,
    required this.health,
    required Map<int, Completer<SynthesizedAudio>> pending,
  }) : _pending = pending;

  final Isolate isolate;
  final SendPort jobPort;
  final ReceivePort receivePort;
  final StreamSubscription<dynamic> subscription;

  /// Cờ chết do `start()` chia sẻ với listener của cổng.
  final SynthHealth health;

  /// Tần số lấy mẫu của giọng (Piper medium: 22050 Hz).
  @override
  final int sampleRate;

  final Map<int, Completer<SynthesizedAudio>> _pending;
  int _nextId = 0;
  bool _closed = false;

  @override
  bool get healthy => !_closed && !health.dead;

  /// Nạp model trong isolate mới. Future bắn `StateError` nếu sherpa không khởi
  /// tạo được (thiếu asset, sai ABI, hết RAM...).
  static Future<SpeechWorker> start(TtsPaths paths, {int threads = 2}) async {
    final receivePort = ReceivePort();
    final pending = <int, Completer<SynthesizedAudio>>{};
    SendPort? jobPort;
    final handshake = Completer<int>();
    final health = SynthHealth();

    late final StreamSubscription<dynamic> sub;
    void markDead() => health.dead = true;
    void failAllPending(Object e) {
      if (pending.isEmpty) return;
      for (final completer in pending.values) {
        if (!completer.isCompleted) completer.completeError(e);
      }
      pending.clear();
    }

    sub = receivePort.listen((message) {
      if (message == null) {
        final err = StateError('isolate giọng nói đã tắt');
        if (!handshake.isCompleted) {
          handshake.completeError(err);
        }
        failAllPending(err);
        markDead();
        return;
      }
      if (message is RemoteError) {
        final err = StateError('isolate giọng nói sập: $message');
        if (!handshake.isCompleted) handshake.completeError(err);
        failAllPending(err);
        markDead();
        return;
      }
      if (message is! List || message.isEmpty) {
        failAllPending(StateError('isolate giọng nói gửi dữ liệu không hiểu được'));
        return;
      }
      switch (message.first) {
        case 'hello':
          jobPort = message[1] as SendPort;
        case 'ready':
          if (!handshake.isCompleted) handshake.complete(message[1] as int);
        case 'failed':
          if (!handshake.isCompleted) {
            handshake.completeError(StateError('không nạp được giọng nói: ${message[1]}'));
          }
        case 'audio':
          final job = pending.remove(message[1] as int);
          job?.complete(
            SynthesizedAudio(
              wav: message[2] as Uint8List,
              sampleRate: message[3] as int,
              seconds: message[4] as double,
              synthMs: message[5] as int,
            ),
          );
        case 'fail':
          pending.remove(message[1] as int)?.completeError(
            StateError('tổng hợp thất bại: ${message[2]}'),
          );
        default:
          failAllPending(StateError('isolate giọng nói báo lỗi: $message'));
      }
    }, onError: (Object e) {
      if (!handshake.isCompleted) {
        handshake.completeError(e);
      } else {
        failAllPending(e);
      }
    });

    final isolate = await Isolate.spawn(
      _entry,
      _Boot(paths: paths, threads: threads, reply: receivePort.sendPort),
      debugName: 'vocal-vision-tts',
      onError: receivePort.sendPort,
      onExit: receivePort.sendPort,
      errorsAreFatal: true,
    );

    try {
      final sampleRate = await handshake.future;
      if (jobPort == null) {
        throw StateError('isolate nói không gửi cổng làm việc');
      }
      return SpeechWorker._(
        isolate: isolate,
        jobPort: jobPort!,
        receivePort: receivePort,
        subscription: sub,
        sampleRate: sampleRate,
        health: health,
        pending: pending,
      );
    } catch (_) {
      await sub.cancel();
      receivePort.close();
      isolate.kill(priority: Isolate.immediate);
      rethrow;
    }
  }

  /// Sinh tiếng nói cho [text]. `speed` 1.0 = bình thường, 1.25 = nói nhanh hơn.
  @override
  Future<SynthesizedAudio> synthesize(String text, {double speed = 1.0}) {
    if (!healthy) {
      return Future.error(StateError('bộ máy giọng nói đã tắt'));
    }
    final id = _nextId++;
    final completer = Completer<SynthesizedAudio>();
    _pending[id] = completer;
    jobPort.send(['speak', id, text, speed]);
    return completer.future;
  }

  /// Hủy mọi câu đang chờ - dùng khi CRITICAL chen ngang hoặc người dùng tắt tiếng.
  @override
  void cancelPending() {
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(const UtteranceCancelled());
    }
    _pending.clear();
  }

  @override
  Future<void> dispose() async {
    if (_closed) return;
    _closed = true;
    cancelPending();
    await subscription.cancel();
    receivePort.close();
    isolate.kill(priority: Isolate.beforeNextEvent);
  }
}

class _Boot {
  const _Boot({required this.paths, required this.threads, required this.reply});
  final TtsPaths paths;
  final int threads;
  final SendPort reply;
}

/// Thân isolate: một `OfflineTts` duy nhất, nhận việc tuần tự.
void _entry(_Boot boot) {
  final receive = ReceivePort();
  boot.reply.send(['hello', receive.sendPort]);
  try {
    if (Platform.isAndroid) {
      try {
        // Nạp trước `libonnxruntime.so` vào namespace của isolate để `libsherpa-onnx-c-api.so`
        // luôn thấy ký hiệu `OrtGetApiBase` ngay lập tức.
        DynamicLibrary.open('libonnxruntime.so');
      } catch (_) {}
    }
    sherpa.initBindings();
    final tts = sherpa.OfflineTts(
      sherpa.OfflineTtsConfig(
        silenceScale: 1.0,
        model: sherpa.OfflineTtsModelConfig(
          vits: sherpa.OfflineTtsVitsModelConfig(
            model: boot.paths.model,
            tokens: boot.paths.tokens,
            dataDir: boot.paths.dataDir,
            noiseScale: 0.52,
            noiseScaleW: 0.60,
            lengthScale: 1.0,
          ),
          numThreads: boot.threads,
          debug: false,
          provider: 'cpu',
        ),
      ),
    );
    final sr = tts.sampleRate;
    boot.reply.send(['ready', sr]);

    receive.listen((message) {
      if (message is! List || message.isEmpty || message.first != 'speak') return;
      final id = message[1] as int;
      final text = message[2] as String;
      final speed = (message[3] as num).toDouble();
      final vitsSpeed = effectiveVitsSpeed(speed);
      final silenceScale = effectiveSilenceScale(speed);
      final sw = Stopwatch()..start();
      try {
        final audio = tts.generateWithConfig(
          text: text,
          config: sherpa.OfflineTtsGenerationConfig(
            sid: 0,
            speed: vitsSpeed,
            silenceScale: silenceScale,
          ),
        );
        sw.stop();
        if (audio.samples.isEmpty) {
          boot.reply.send(['fail', id, 'model trả về rỗng cho "$text"']);
          return;
        }
        boot.reply.send([
          'audio',
          id,
          encodeWav16(normalize(audio.samples), sr),
          sr,
          audio.samples.length / sr,
          sw.elapsedMilliseconds,
        ]);
      } catch (e) {
        boot.reply.send(['fail', id, '$e']);
      }
    });
  } catch (e) {
    boot.reply.send(['failed', '$e']);
  }
}
