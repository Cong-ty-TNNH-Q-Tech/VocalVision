/// Hàng đợi lên tiếng: nhận câu cảnh báo, chen ngang khi khẩn cấp, phát tuần tự.
///
/// Ba nguyên tắc an toàn:
///  * CRITICAL được quyền cắt lời đang đọc - chậm một nhịp là va chạm thật.
///  * Lời nói không chồng lên nhau: một câu xong mới tới câu sau, để người dùng
///    nghe trọn vẹn thay vì phải đoán.
///  * Hỏng hóc phải được *nói ra* (mất giọng, thiếu asset) chứ không im lặng -
///    với người khiếm thị, im lặng bị hiểu là "không có gì", tức là sai.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';

import 'speech_worker.dart';
import 'tts_assets.dart';

/// Một câu cần đọc.
class Utterance {
  const Utterance(this.text, {this.preempt = false, this.tag = ''});

  final String text;

  /// true -> dừng lời đang đọc và đặt câu này lên đầu hàng.
  final bool preempt;

  /// Nhãn debug: alert / clear / summary / disclaimer / test.
  final String tag;

  @override
  String toString() => '${preempt ? "!" : ""}[$tag] $text';
}

/// Trạng thái bộ máy giọng nói, để UI báo đúng mức.
enum SpeechPhase { off, staging, loading, ready, broken }

class SpeechService {
  SpeechService({this.speed = 1.0, this.threads = 2});

  /// Tốc độ đọc của Piper (1.0 = chậm rãi rõ ràng, 1.2 = nhanh cho người quen).
  double speed;
  final int threads;

  /// Số câu tối đa chờ trong hàng. Engine đã giới hạn ngân sách lời nói, nên
  /// hàng dài nghĩa là bất thường -> bỏ bớt để lời không dồn thành cục.
  static const int maxQueue = 4;

  final AudioPlayer _player = AudioPlayer();
  final List<Utterance> _queue = [];

  SpeechWorker? _worker;
  SpeechPhase _phase = SpeechPhase.off;
  String? _error;
  bool _pumping = false;
  bool _muted = false;

  /// Tăng mỗi lần chen ngang/dừng để các lần tổng hợp dở dang bị vô hiệu.
  int _generation = 0;

  /// Được complete khi lời đang đọc bị cắt, để `_play` về ngay thay vì chờ hết
  /// thời lượng (hoặc chờ bảo hiểm quá giờ 3 s).
  Completer<void>? _interrupt;

  SpeechPhase get phase => _phase;
  String? get error => _error;
  bool get speaking => _pumping;
  int get backlog => _queue.length;

  /// Đo hiệu năng thật, hiển thị ở màn hình kiểm tra.
  int lastSynthMs = 0;
  double lastSeconds = 0;
  int spokenCount = 0;

  bool get muted => _muted;

  /// Tắt tiếng ngay: dừng loa và bỏ hết hàng đợi.
  void setMuted(bool value) {
    _muted = value;
    if (value) {
      _queue.clear();
      unawaited(_interruptPlayback());
    }
  }

  /// Copy asset + nạp model. Chậm (63 MB lần đầu, ~2 s khởi tạo sherpa) nên chỉ
  /// chạy lúc mở app, tuyệt đối không chạy trong khung cảnh báo.
  Future<void> boot({void Function(int done, int total)? onStageProgress}) async {
    if (_phase == SpeechPhase.ready ||
        _phase == SpeechPhase.staging ||
        _phase == SpeechPhase.loading) {
      return;
    }
    _phase = SpeechPhase.staging;
    _error = null;
    try {
      final paths = await stageTtsAssets(onProgress: onStageProgress);
      _phase = SpeechPhase.loading;
      _worker = await SpeechWorker.start(paths, threads: threads);
      await _player.setReleaseMode(ReleaseMode.stop);
      _phase = SpeechPhase.ready;
    } catch (e) {
      _phase = SpeechPhase.broken;
      _error = '$e';
      rethrow;
    }
  }

  /// Nạp sẵn worker (chỉ cho test và cho kịch bản chạy không có FFI).
  void attachWorker(SpeechWorker worker) {
    _worker = worker;
    _phase = SpeechPhase.ready;
  }

  /// Đưa một câu vào hàng. Trả về `false` nếu câu bị bỏ (tắt tiếng, hàng đầy,
  /// chưa có giọng) - caller dùng để đếm số cảnh báo bị rơi.
  bool enqueue(Utterance u) {
    if (_muted || u.text.trim().isEmpty) return false;
    if (_phase != SpeechPhase.ready) return false;
    if (u.preempt) {
      _generation++;
      _queue.removeWhere((x) => !x.preempt);
      _queue.insert(0, u);
      unawaited(_interruptPlayback());
    } else if (_queue.length >= maxQueue) {
      return false;
    } else {
      _queue.add(u);
    }
    unawaited(_pump());
    return true;
  }

  /// Dừng ngay và xóa hàng - nút "im lặng", lúc dừng ca trực, lúc thoát app.
  Future<void> silence() async {
    _generation++;
    _queue.clear();
    await _interruptPlayback();
  }

  /// Nói ngay một câu thăm dò (màn hình kiểm tra, hướng dẫn bằng lời).
  void announce(String text) => enqueue(Utterance(text, preempt: true, tag: 'test'));

  Future<void> _pump() async {
    if (_pumping) return;
    _pumping = true;
    try {
      while (_queue.isNotEmpty) {
        final generation = _generation;
        final u = _queue.first;
        final worker = _worker;
        if (worker == null) break;
        SynthesizedAudio audio;
        try {
          audio = await worker.synthesize(u.text, speed: speed);
        } catch (e) {
          // câu bị hủy do chen ngang: bỏ qua im lặng, chưa phải lỗi hệ thống
          if ('$e'.contains('hủy')) {
            if (_queue.isNotEmpty && _queue.first == u) _queue.removeAt(0);
            continue;
          }
          _error = '$e';
          if (_queue.isNotEmpty && _queue.first == u) _queue.removeAt(0);
          continue;
        }
        if (generation != _generation) {
          // có CRITICAL chen ngang lúc đang tổng hợp: câu này hết chỗ trong hàng
          if (_queue.contains(u)) _queue.remove(u);
          continue;
        }
        _queue.removeAt(0);
        lastSynthMs = audio.synthMs;
        lastSeconds = audio.seconds;
        spokenCount++;
        await _play(audio.wav, audio.seconds);
      }
    } finally {
      _pumping = false;
    }
  }

  Future<void> _interruptPlayback() async {
    final pending = _interrupt;
    _interrupt = null;
    if (pending != null && !pending.isCompleted) pending.complete();
    try {
      await _player.stop();
    } catch (_) {
      // máy không có loa / driver chết: không được làm sập app
    }
  }

  /// Phát trọn câu. Có bảo hiểm quá giờ vì sự kiện onComplete thỉnh thoảng thất
  /// lạc trên một số driver, nếu không hàng đợi kẹt vĩnh viễn.
  Future<void> _play(Uint8List bytes, double seconds) async {
    final done = Completer<void>();
    _interrupt = Completer<void>();
    final interrupt = _interrupt!;
    StreamSubscription? sub;
    sub = _player.onPlayerComplete.listen((_) {
      if (!done.isCompleted) done.complete();
    });
    try {
      await _player.play(BytesSource(bytes));
      await Future.any<void>([
        done.future,
        interrupt.future,
        Future<void>.delayed(Duration(milliseconds: (seconds * 1000).round() + 3000)),
      ]);
    } catch (e) {
      _error = 'không phát được: $e';
    } finally {
      await sub.cancel();
      if (identical(_interrupt, interrupt)) _interrupt = null;
    }
  }

  Future<void> dispose() async {
    _queue.clear();
    await _interruptPlayback();
    await _player.dispose();
    await _worker?.dispose();
    _worker = null;
    _phase = SpeechPhase.off;
  }
}
