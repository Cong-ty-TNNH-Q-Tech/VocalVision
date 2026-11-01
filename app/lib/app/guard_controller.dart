/// Điều phối ca trực: khung hình -> YOLO -> AlertEngine -> hàng đợi lời nói.
///
/// Đây là lớp duy nhất chạm vào cả bốn thành phần, nên cũng là chỗ duy nhất phải
/// đúng về thứ tự và áp lực ngược (back-pressure):
///  * Một khung đang xử lý thì khung mới bị bỏ - không xếp hàng vô hạn, vì lời
///    cảnh báo sẽ dồn dập và trễ.
///  * Thời gian đưa vào engine là đồng hồ đơn điệu của ca trực, không phải đồng
///    hồ tường thuật - debounce/cooldown chỉ có nghĩa khi mốc đó tăng đều.
///  * Mọi lỗi (camera, model, giọng nói) đều được *nói ra*, vì người dùng không
///    nhìn thấy màn hình để biết app còn sống hay đã chết.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../engine/alert_engine.dart';
import '../engine/risk.dart';
import '../engine/settings.dart';
import '../tts/speech_service.dart';
import '../vision/detector.dart';
import '../vision/frame_source.dart';
import '../vision/preprocess.dart';
import 'settings_store.dart';

enum GuardPhase { idle, booting, starting, running, stopped, failed }

/// Một dòng nhật ký để người nhìn được còn thấy app đang nói gì.
class AlertLine {
  const AlertLine({
    required this.text,
    required this.tier,
    required this.kind,
    required this.at,
  });

  final String text;
  final Tier tier;
  final String kind;
  final DateTime at;
}

class GuardController extends ChangeNotifier {
  GuardController({required this.speech, required this.store});

  final SpeechService speech;
  final SettingsStore store;

  GuardPhase phase = GuardPhase.idle;
  String? statusMessage;
  GuardSettings settings = GuardSettings();

  YoloDetector? detector;
  AlertEngine? engine;
  FrameSource? source;

  /// Số liệu sống, hiển thị ở cuối màn hình và đọc khi người dùng hỏi.
  int framesProcessed = 0;
  int framesSkipped = 0;
  int lastFrameMs = 0;
  int lastInferenceMs = 0;
  int alertsSpoken = 0;
  int alertsDropped = 0;
  double fps = 0;

  List<TrackedObject> lastObjects = const [];
  final List<AlertLine> log = [];

  /// Tỉ lệ ngang/dọc của khung hình gần nhất - overlay vẽ hộp phải dùng đúng tỉ lệ
  /// này thì hộp mới nằm trúng chỗ người dùng cảm nhận được.
  double lastAspect = 4 / 3;

  bool _busy = false;
  bool _describePending = false;

  /// true khi người dùng bấm Dừng trong lúc camera đang mở: `startGuard` phải
  /// tự đóng nguồn sau khi mở xong, nếu không luồng camera chạy ngầm mãi (tốn
  /// pin, nóng máy) và `stopGuard` thì đã abort sớm vì phase chưa phải running.
  bool _stopRequested = false;
  final Stopwatch _clock = Stopwatch();
  final Stopwatch _fpsWindow = Stopwatch();
  int _framesInWindow = 0;
  Timer? _describeTimer;
  DateTime? _since;

  bool get isRunning => phase == GuardPhase.running;

  /// Nạp model YOLO + giọng nói + cài đặt. Chậm, chỉ chạy một lần khi mở app.
  Future<void> boot() async {
    if (phase != GuardPhase.idle && phase != GuardPhase.failed) return;
    phase = GuardPhase.booting;
    statusMessage = 'Đang chuẩn bị...';
    notifyListeners();
    try {
      settings = store.loadGuardSettings();
      speech.speed = store.speechSpeed;
      speech.setMuted(store.muted);

      detector ??= await YoloDetector.load();
      // TTS cất tiếng được thì mới nói lời từ chối - nên nạp giọng trước khi mở ca trực
      await speech.boot();
      statusMessage = 'Sẵn sàng';
      phase = GuardPhase.stopped;
    } catch (e) {
      phase = GuardPhase.failed;
      statusMessage = 'Không chuẩn bị được: $e';
      debugPrint('boot failed: $e');
    }
    notifyListeners();
  }

  /// Chọn nguồn khung: camera nếu được ép/chọn và khả dụng, ngược lại phát lại.
  Future<void> startGuard() async {
    if (phase == GuardPhase.running ||
        phase == GuardPhase.booting ||
        phase == GuardPhase.starting) {
      return;
    }
    if (detector == null) await boot();
    if (phase == GuardPhase.failed || detector == null) {
      await _failAndSay(statusMessage ?? 'không nạp được model');
      return;
    }
    _stopRequested = false;
    phase = GuardPhase.starting;
    statusMessage = 'Đang mở camera...';
    notifyListeners();

    engine = AlertEngine(settings);
    lastObjects = const [];
    log.clear();
    framesProcessed = 0;
    framesSkipped = 0;
    alertsSpoken = 0;
    alertsDropped = 0;

    source = await _pickSource();
    try {
      await source!.start(_onFrame);
    } on Exception catch (e) {
      // camera hỏng mà còn chế độ phát lại thì đừng bỏ người dùng giữa đường
      if (source is! ReplayFrameSource) {
        statusMessage = 'Camera lỗi ($e), chuyển sang ảnh mẫu.';
        speech.announce(statusMessage!);
        source = _replaySource();
        await source!.start(_onFrame);
      } else {
        phase = GuardPhase.failed;
        notifyListeners();
        rethrow;
      }
    }

    if (_stopRequested) {
      // màn hình đã bị đóng trong lúc mở nguồn: dọn sạch rồi mới về stopped
      await source?.stop();
      await source?.dispose();
      source = null;
      engine?.reset();
      phase = GuardPhase.stopped;
      statusMessage = 'Đã dừng.';
      notifyListeners();
      return;
    }

    _clock
      ..reset()
      ..start();
    _fpsWindow
      ..reset()
      ..start();
    _since = DateTime.now();
    phase = GuardPhase.running;
    await WakelockPlus.enable();
    _startDescribeTimer();
    statusMessage = 'Đang quét: ${source!.label}';
    notifyListeners();
  }

  Future<void> stopGuard() async {
    _stopRequested = true;
    if (phase != GuardPhase.running) return;
    _describeTimer?.cancel();
    _describeTimer = null;
    await source?.stop();
    await source?.dispose();
    source = null;
    engine?.reset();
    _clock.stop();
    phase = GuardPhase.stopped;
    await WakelockPlus.disable();
    await speech.silence();
    statusMessage = 'Đã dừng.';
    speech.announce('Đã dừng canh đường.');
    notifyListeners();
  }

  /// Người dùng bấm "nói cho tôi biết trước mặt có gì".
  void requestDescribe() {
    if (phase != GuardPhase.running) {
      if (phase != GuardPhase.starting) speech.announce('Ứng dụng đang không quét.');
      return;
    }
    _describePending = true;
  }

  Future<void> applySettings(GuardSettings next) async {
    settings = next;
    await store.saveGuardSettings(next);
    engine?.s = next;
    notifyListeners();
  }

  Future<void> toggleMute() async {
    final to = !speech.muted;
    speech.setMuted(to);
    await store.setMuted(to);
    if (!to) speech.announce('Đã bật tiếng.');
    notifyListeners();
  }

  Future<void> setSpeechSpeed(double v) async {
    speech.speed = v;
    await store.setSpeechSpeed(v);
    notifyListeners();
  }

  /// Đổi nhịp tự mô tả. Sửa tại chỗ timer đang chạy để người dùng không phải
  /// dừng rồi mở lại ca trực mới thấy tác dụng.
  Future<void> setDescribeEverySec(int sec) async {
    await store.setDescribeEverySec(sec);
    if (isRunning) _startDescribeTimer();
    notifyListeners();
  }

  /// Chọn nguồn khung hình. Chỉ có hiệu lực từ ca sau (đang đi mà đổi nguồn giữa
  /// chừng thì người dùng không giải thích nổi vì sao khung hình đổi), nên UI phải
  /// nói rõ điều đó.
  Future<void> setSourceMode(SourceMode mode) async {
    await store.setSourceMode(mode);
    notifyListeners();
  }

  Future<FrameSource> _pickSource() async {
    final mode = store.sourceMode;
    if (mode == SourceMode.replay) return _replaySource();
    if (mode == SourceMode.camera) return CameraFrameSource();
    // auto: desktop không có plugin camera nên dùng ảnh mẫu
    return defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS
        ? CameraFrameSource()
        : _replaySource();
  }

  FrameSource _replaySource() => ReplayFrameSource(const [
    'assets/samples/bus.jpg',
    'assets/samples/zidane.jpg',
  ]);

  void _startDescribeTimer() {
    _describeTimer?.cancel();
    final sec = store.describeEverySec;
    if (sec <= 0) return;
    _describeTimer = Timer.periodic(Duration(seconds: sec), (_) => requestDescribe());
  }

  void _onFrame(RawFrame frame) {
    if (phase != GuardPhase.running || _busy) {
      framesSkipped++;
      return;
    }
    _busy = true;
    unawaited(_process(frame));
  }

  Future<void> _process(RawFrame frame) async {
    final det = detector;
    final eng = engine;
    if (det == null || eng == null) {
      _busy = false;
      return;
    }
    try {
      final result = await det.detect(frame);
      // engine dùng mốc của ca trực: đồng hồ tường thuật có thể nhảy khi
      // người ta đổi giờ/ngắt mạng, làm lệch mọi ngưỡng cooldown
      final tMs = _clock.elapsedMilliseconds;
      final describe = _describePending;
      _describePending = false;
      final frameResult = eng.process(
        result.detections,
        result.frameWidth,
        result.frameHeight,
        tMs: tMs,
        describe: describe,
      );

      lastObjects = frameResult.objects;
      lastAspect = result.frameWidth > 0 && result.frameHeight > 0
          ? result.frameWidth / result.frameHeight
          : 4 / 3;
      lastFrameMs = result.totalMs;
      lastInferenceMs = result.inferenceMs;
      framesProcessed++;
      alertsDropped += frameResult.dropped;
      _countFps();

      _emit(frameResult.alerts);
      if (frameResult.heartbeat) {
        // nhịp "vẫn đang quét": chạm nhẹ, không tốn ngân sách lời nói
        HapticFeedback.lightImpact();
      }
      _maybeNotify();
    } catch (e) {
      await _failAndSay('Lỗi xử lý khung hình: $e');
    } finally {
      _busy = false;
    }
  }

  void _emit(List<Alert> alerts) {
    for (final a in alerts) {
      final accepted = speech.enqueue(Utterance(a.text, preempt: a.preempt, tag: a.kind));
      if (accepted) {
        alertsSpoken++;
        log.insert(0, AlertLine(text: a.text, tier: a.tier, kind: a.kind, at: DateTime.now()));
        if (log.length > 8) log.removeLast();
        _hapticFor(a.tier);
      }
    }
  }

  void _hapticFor(Tier tier) {
    switch (tier) {
      case Tier.critical:
        HapticFeedback.heavyImpact();
      case Tier.warning:
        HapticFeedback.mediumImpact();
      case Tier.info:
        HapticFeedback.selectionClick();
      case Tier.none:
        break;
    }
  }

  void _countFps() {
    _framesInWindow++;
    if (_fpsWindow.elapsedMilliseconds >= 1000) {
      fps = _framesInWindow * 1000 / _fpsWindow.elapsedMilliseconds;
      _framesInWindow = 0;
      _fpsWindow
        ..reset()
        ..start();
    }
  }

  DateTime _lastNotify = DateTime.fromMillisecondsSinceEpoch(0);
  bool _lastHadObjects = false;
  int _lastAlertCount = 0;

  /// Báo UI khi có cảnh báo mới / vật mới xuất hiện, hoặc mỗi 500 ms để cập nhật
  /// số liệu - không rebuild 15 lần mỗi giây làm nóng máy và rác trình đọc màn
  /// hình.
  void _maybeNotify() {
    final now = DateTime.now();
    final notable = alertsSpoken != _lastAlertCount ||
        (lastObjects.isNotEmpty) != _lastHadObjects ||
        now.difference(_lastNotify).inMilliseconds >= 500;
    _lastHadObjects = lastObjects.isNotEmpty;
    _lastAlertCount = alertsSpoken;
    if (notable) {
      _lastNotify = now;
      notifyListeners();
    }
  }

  Future<void> _failAndSay(String why) async {
    phase = GuardPhase.failed;
    statusMessage = why;
    debugPrint('guard failed: $why');
    speech.announce('Ứng dụng gặp sự cố. $why');
    notifyListeners();
  }

  /// Tóm tắt trạng thái bằng lời cho người dùng hỏi hoặc cho màn hình kiểm tra.
  String healthLine() =>
      '${fps.toStringAsFixed(1)} khung/giây, $lastFrameMs ms mỗi khung, '
      '$framesSkipped khung bị bỏ, $alertsSpoken cảnh báo đã nói';

  Duration get elapsed => _since == null ? Duration.zero : DateTime.now().difference(_since!);

  @override
  void dispose() {
    _describeTimer?.cancel();
    unawaited(source?.dispose());
    unawaited(detector?.dispose());
    super.dispose();
  }
}
