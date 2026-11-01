/// Isolate tổng hợp tiếng nói - sherpa-onnx chạy ngoài luồng giao diện.
///
/// Vì sao phải tách isolate: `tts.generate()` là lời gọi FFI chặn khoảng
/// 70-300 ms cho một câu cảnh báo. Đặt nó trên luồng UI sẽ làm giật hình và tụt
/// khung camera, mà camera là nguồn an toàn của người dùng. Luồng này cũng là
/// nơi duy nhất giữ một `OfflineTts` (nạp model 63 MB, ~2 s lúc khởi động).
///
/// Protocol qua SendPort: `hello` (cổng việc) -> `ready` (tần số lấy mẫu) hoặc
/// `failed` (mô tả lỗi). Mỗi câu là `speak`/`audio`/`fail` khớp nhau bằng `id`.
library;

import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'tts_assets.dart';
import 'wav.dart';

/// Kết quả một lần tổng hợp: WAV 16-bit mono sẵn cho audioplayers.
class SynthesizedAudio {
  const SynthesizedAudio({
    required this.wav,
    required this.sampleRate,
    required this.seconds,
    required this.synthMs,
  });

  final Uint8List wav;
  final int sampleRate;

  /// Độ dài phát thật - dùng để ước lượng ngân sách lời nói tiếp theo.
  final double seconds;
  final int synthMs;
}

/// Hợp đồng của một bộ tổng hợp giọng nói.
///
/// Tách thành interface vì `SpeechService` là nơi chứa toàn bộ logic an toàn
/// (chen ngang, Im lặng, hàng đợi đầy, timeout): những thứ đó phải test được mà
/// không cần nạp sherpa 63 MB hay mở isolate thật - máy chạy test (flutter_tester)
/// thậm chí không có plugin.
abstract interface class SpeechSynthesizer {
  /// Tần số lấy mẫu của giọng, để tính ngân sách thời lượng câu tiếp theo.
  int get sampleRate;

  Future<SynthesizedAudio> synthesize(String text, {double speed = 1.0});

  /// Hủy mọi câu đang chờ (CRITICAL chen ngang, người dùng tắt tiếng).
  void cancelPending();

  Future<void> dispose();
}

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
    required Map<int, Completer<SynthesizedAudio>> pending,
  }) : _pending = pending;

  final Isolate isolate;
  final SendPort jobPort;
  final ReceivePort receivePort;
  final StreamSubscription<dynamic> subscription;

  /// Tần số lấy mẫu của giọng (Piper medium: 22050 Hz).
  @override
  final int sampleRate;

  final Map<int, Completer<SynthesizedAudio>> _pending;
  int _nextId = 0;
  bool _closed = false;

  /// Nạp model trong isolate mới. Future bắn `StateError` nếu sherpa không khởi
  /// tạo được (thiếu asset, sai ABI, hết RAM...).
  static Future<SpeechWorker> start(TtsPaths paths, {int threads = 2}) async {
    final receivePort = ReceivePort();
    final pending = <int, Completer<SynthesizedAudio>>{};
    SendPort? jobPort;
    final handshake = Completer<int>();

    late final StreamSubscription<dynamic> sub;
    // Mọi câu đang chờ phải được bắn lỗi khi isolate không còn trả lời nữa: nếu
    // chỉ báo lỗi handshake thì `_pump` await mãi một completer mồ côi, hàng đợi
    // lời đóng băng vĩnh viễn mà app vẫn im lặng - người dùng không biết gì.
    void failAllPending(Object e) {
      if (pending.isEmpty) return;
      for (final completer in pending.values) {
        if (!completer.isCompleted) completer.completeError(e);
      }
      pending.clear();
    }

    sub = receivePort.listen((message) {
      if (message == null) {
        // `Isolate.spawn(onExit: ...)` gửi đúng `null` khi isolate kết thúc.
        // Với errorsAreFatal: true, sherpa làm sập isolate là cái chết IM LẶNG -
        // không có message 'fail' nào cả. Phải coi như mất giọng ngay tại đây.
        final err = StateError('isolate giọng nói đã tắt');
        if (!handshake.isCompleted) {
          handshake.completeError(err);
        }
        failAllPending(err);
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
          // 'RemoteError' từ Isolate.onError rơi vào đây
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
      // lỗi trong isolate phải nổi lên handshake, không được âm thầm
      onError: receivePort.sendPort,
      // và cả cái chết không lời: isolate terminate -> nhận `null` ở cổng này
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
    if (_closed) return Future.error(StateError('bộ máy giọng nói đã đóng'));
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
      if (!completer.isCompleted) completer.completeError(StateError('hủy'));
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
    sherpa.initBindings();
    final tts = sherpa.OfflineTts(
      sherpa.OfflineTtsConfig(
        model: sherpa.OfflineTtsModelConfig(
          vits: sherpa.OfflineTtsVitsModelConfig(
            model: boot.paths.model,
            tokens: boot.paths.tokens,
            dataDir: boot.paths.dataDir,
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
      final sw = Stopwatch()..start();
      try {
        final audio = tts.generate(text: text, sid: 0, speed: speed);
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
