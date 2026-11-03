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
import 'dart:math' as math;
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

/// Câu bị hủy vì chen ngang hoặc vì người dùng tắt tiếng - KHÔNG phải lỗi.
///
/// Trước đây hàng đợi phân biệt "bị hủy" bằng `'$e'.contains('hủy')`, tức nối
/// cứng hành vi điều khiển với một chuỗi tiếng Việt có dấu trong message. Đổi
/// câu chữ đó (sửa chính tả, Việt hóa lại, dịch ngôn ngữ khác) là mỗi lần cancel
/// bắt đầu bị đếm như hỏng loa -> đủ 3 câu -> app tự báo "mất giọng" giữa ca trực.
class UtteranceCancelled implements Exception {
  const UtteranceCancelled();

  @override
  String toString() => 'UtteranceCancelled: câu đọc đã bị hủy';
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

  /// `false` ngay khi bộ tổng hợp không còn khả năng trả lời (isolate chết, đã
  /// dispose). Caller phải dùng để chuyển thẳng sang "mất giọng" thay vì kiên
  /// nhẫn chờ hết trần thời gian của từng câu.
  bool get healthy;

  Future<SynthesizedAudio> synthesize(String text, {double speed = 1.0});

  /// Hủy mọi câu đang chờ (CRITICAL chen ngang, người dùng tắt tiếng).
  void cancelPending();

  Future<void> dispose();
}

/// Ô chứa cờ "isolate đã chết".
///
/// Tách ra một object riêng vì cái chết có thể đến TRƯỚC khi `SpeechWorker` kịp
/// tồn tại: `start()` còn đang await handshake thì `onExit` đã gõ cửa. Một field
/// của instance thì lúc đó chưa có instance để mà set; tham số constructor thì
/// không sửa được cái đã truyền vào. Truyền một cái ô mutable giải quyết cả hai,
/// và (khác với biến tĩnh toàn cục) mỗi worker có ô của riêng nó.
///
/// Public chỉ vì nó xuất hiện trong field của `SpeechWorker` (khai báo private sẽ
/// phạm lint "private type trong public API"); không phải thứ gọi tên từ ngoài.
class SynthHealth {
  bool dead = false;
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

  /// Set khi isolate tự kết thúc (`onExit`) hoặc báo lỗi chết người.
  ///
  /// Đây là mắt xích mà bản trước thiếu: `failAllPending` làm xong việc của nó rồi
  /// quên mất rằng *cái máy đã chết*. `synthesize` vẫn nhận câu mới, `jobPort.send`
  /// vào cổng của isolate không còn ai nghe bị bỏ đi im lặng, completer không bao
  /// giờ complete -> mỗi câu đốt trọn `synthTimeout` 8 giây, và phải 3 câu (~24 s)
  /// mới đủ đếm tới `broken`. Trong 24 giây đó người đi đường đứng im nghe app
  /// "nói" trong khi app không phát ra tiếng nào.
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
    late final void Function() markDead;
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
        markDead();
        return;
      }
      if (message is RemoteError) {
        // onError gửi một `RemoteError` (không phải List): giữ lại nguyên văn lỗi
        // sherpa báo để người lập trình còn biết chỗ nào sập, thay vì rơi xuống
        // nhánh "dữ liệu không hiểu được".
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
      // lỗi trong isolate phải nổi lên handshake, không được âm thầm
      onError: receivePort.sendPort,
      // và cả cái chết không lời: isolate terminate -> nhận `null` ở cổng này
      onExit: receivePort.sendPort,
      errorsAreFatal: true,
    );

    // `onError` và `onExit` dùng CHUNG một SendPort, nên hai tín hiệu đi xen kẽ
    // nhau trên cùng dòng message; không có cách nào đánh dấu từng nguồn. Bù lại,
    // cả hai đều có nghĩa "cái máy này không trả lời được nữa" -> đánh dấu chết
    // cho cả hai, và chỉ khi nhận `null` (exit) mới chắc chắn 100%.
    markDead = () => health.dead = true;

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

/// Quy đổi tốc độ người dùng chọn (0.5x..1.4x, mặc định ~0.85x) sang tham số
/// `speed` thực tế của VITS (`vi_VN-vais1000-medium`).
///
/// Vì sao không truyền thẳng `userSpeed` vào `tts.generate(speed: userSpeed)`:
///  1. Giọng VAIS-1000 gốc ở `speed = 1.0` (`length_scale = 1.0`) đọc rất gấp
///     (~6 âm tiết/giây: câu 9 chữ chỉ mất 1,66 s).
///  2. Bộ dự đoán thời lượng của VITS làm tròn số khung mỗi âm vị bằng `ceil()`,
///     nên kéo thanh trượt từ 1.0 xuống 0.8 (`length_scale = 1.25`) chỉ làm câu
///     dài thêm ~8% (1,66 s -> 1,83 s) — tai người nghe gần như không thấy đổi.
/// Hàm này chuẩn hóa lại mốc 1.0x về nhịp đọc điềm tĩnh (`vitsSpeed = 0.74`,
/// tức `length_scale ≈ 1.35`) và mở rộng độ dốc khi người dùng giảm tốc độ
/// (`pow(s, 1.65)`), giúp mức 0.6x-0.8x chậm lại rõ rệt, tròn vành rõ chữ.
double effectiveVitsSpeed(double userSpeed) {
  final clamped = userSpeed.clamp(0.45, 1.5);
  const baseAtOne = 0.74;
  if (clamped <= 1.0) {
    return (baseAtOne * math.pow(clamped, 1.65)).clamp(0.22, 1.2);
  }
  return (baseAtOne * math.pow(clamped, 1.25)).clamp(0.22, 1.35);
}

/// Quy đổi tốc độ người dùng sang khoảng nghỉ giữa các mệnh đề (`silenceScale`).
///
/// Mặc định của `sherpa_onnx` là `silenceScale = 0.2` (cắt mất 80% khoảng nghỉ
/// sau dấu chấm/phẩy), khiến hai vế "Dừng lại. Xe máy phía trước..." dính liền
/// vào nhau. Khi đọc chậm thì khoảng nghỉ giữa hai vế cũng phải giãn ra tương ứng.
double effectiveSilenceScale(double userSpeed) {
  final clamped = userSpeed.clamp(0.45, 1.5);
  return (1.15 / clamped).clamp(0.75, 2.4);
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
        silenceScale: 1.0,
        model: sherpa.OfflineTtsModelConfig(
          vits: sherpa.OfflineTtsVitsModelConfig(
            model: boot.paths.model,
            tokens: boot.paths.tokens,
            dataDir: boot.paths.dataDir,
            lengthScale: 1.35,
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
