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
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../engine/alert_engine.dart';
import '../engine/class_spec.dart';
import '../engine/detection.dart';
import '../engine/geometry.dart';
import '../engine/risk.dart';
import '../engine/settings.dart';
import '../tts/hybrid_synthesizer.dart';
import '../tts/speech_service.dart';
import '../vision/depth_estimator.dart';
import '../vision/detector.dart';
import '../vision/frame_source.dart';
import '../vision/low_light.dart';
import '../vision/preprocess.dart';
import '../vision/detection_stabilizer.dart';
import '../vision/street_scene.dart';
import 'self_trace.dart';
import 'settings_store.dart';
import 'voice_command.dart';

enum GuardPhase { idle, booting, starting, running, stopped, failed }

/// Câu phải nói ra mỗi lần nguồn khung hình là ảnh diễn, không phải camera thật.
///
/// Lý do tồn tại: khi camera hỏng (bị app khác chiếm, HAL treo, từ chối quyền) app
/// tự chuyển sang hai tấm ảnh mẫu quay vòng. Nếu vẫn đọc "bên phải có người",
/// "dừng lại - xe" rút từ một tấm ảnh xe buýt chụp từ bao giờ, thì app đang báo
/// động tự tin trên dữ liệu bịa. Với người khiếm thị, sai lệch đó đắt hơn nhiều so
/// với "im lặng".
const String kDemoNotice = 'Chế độ kiểm tra: đang dùng ảnh mẫu, không phát hiện vật cản thật.';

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

class GuardController extends ChangeNotifier with WidgetsBindingObserver {
  GuardController({required this.speech, required this.store}) {
    settings = store.loadGuardSettings();
    speech.speed = store.speechSpeed;
    speech.engineMode = store.ttsEngine;
    speech.spatialAudio = store.spatialAudio;
    speech.language = settings.language;
    _control = ControlBridge(
      onHardwareShortcut: _onHardwareShortcut,
      onVoiceResult: _onVoiceResult,
      onVoiceStatus: _onVoiceStatus,
      onAmbientLux: _onAmbientLux,
    );
    try {
      WidgetsBinding.instance.addObserver(this);
    } catch (_) {}
  }

  final SpeechService speech;
  final SettingsStore store;
  late final ControlBridge _control;

  /// Callback tùy chọn để UI điều hướng sang màn hình canh đường khi người dùng
  /// ra lệnh giọng nói "Bắt đầu canh đường" hoặc bấm đúp phím Tăng âm lượng ở
  /// màn hình chính.
  VoidCallback? onNavigateToGuard;

  GuardPhase phase = GuardPhase.idle;
  String? statusMessage;
  GuardSettings settings = GuardSettings();

  /// Trạng thái đang lắng nghe lệnh giọng nói offline.
  bool isListeningVoice = false;
  String? lastVoiceCommand;

  /// Trạng thái đang chạy kịch bản giả lập đường phố tương tác trên máy ảo.
  static const int kSimTotalSteps = 10;
  bool isSimulating = false;
  int _simIndex = 0;

  int get simStep => _simIndex == 0 ? 0 : ((_simIndex - 1) % kSimTotalSteps) + 1;

  /// Chế độ Màn hình Đen Tiết Kiệm Pin ("Black Screen / Pocket Mode"):
  /// phủ màn hình đen OLED + hạ độ sáng tối thiểu nhưng giữ camera/AI chạy liên tục.
  bool isPocketMode = false;
  Timer? _autoPocketTimer;
  static const Duration kAutoPocketDelay = Duration(seconds: 20);

  /// Điều khiển tự động bật đèn Flash trợ sáng ban đêm.
  final AutoTorchController _autoTorch = AutoTorchController();
  bool isTorchOn = false;
  double? lastFrameLuma;
  double? lastAmbientLux;
  bool _torchBusy = false;

  TorchMode get torchMode => store.torchMode;

  ThemeMode get themeMode => store.themeMode;

  YoloDetector? detector;
  DepthEstimator? depthEstimator;
  final DepthScaleCalibrator _depthCal = DepthScaleCalibrator();
  final DepthHazardTracker _depthTracker = DepthHazardTracker();
  DepthMap? _lastDepthMap;
  DepthAnalysis? lastDepthAnalysis;
  int lastDepthMs = 0;
  int _depthFrameSeq = 0;
  bool vnModelAvailable = false;
  bool depthModelAvailable = false;
  AlertEngine? engine;
  final DetectionStabilizer _stabilizer = DetectionStabilizer(
    minConfirmedFrames: 2,
    instantConfidence: 0.62,
    emaAlpha: 0.55,
  );
  StreetSceneTracker? _street;
  FrameSource? source;

  /// Số liệu sống, hiển thị ở cuối màn hình và đọc khi người dùng hỏi.
  int framesProcessed = 0;
  int framesSkipped = 0;
  int lastFrameMs = 0;
  int lastInferenceMs = 0;
  int alertsSpoken = 0;

  /// Cảnh báo ĐÃ SINH RA mà không nói được (tắt tiếng, hàng đầy, giọng chưa nạp,
  /// giọng đã hỏng). Người dùng phải được rung thay lời, nên bộ đếm này là đường
  /// liên lạc cuối cùng, không phải số thống kê.
  int alertsDropped = 0;

  /// Hộp quá nhỏ bị AlertEngine bỏ qua để khỏi lải nhải. `dropped` trong engine là
  /// số LŨY KẾ từ đầu ca (chỉ reset khi `reset()`), nên phải gán chứ không cộng.
  int boxesIgnored = 0;

  /// Cảnh báo bị **giữ lại** vì nguồn khung hình không phải thế giới thật (ảnh
  /// mẫu). Đếm để người lập trình biết engine vẫn chạy, còn người dùng thì không
  /// được nghe lời cảnh báo rút từ một tấm ảnh diễn.
  int alertsSuppressed = 0;

  /// Khung hình bị **từ chối trước khi suy luận** vì đệm ảnh thoái hóa (0x0) hoặc
  /// ngắn hơn khai báo. Khác `framesSkipped` (bỏ vì đang bận): đây là khung hỏng.
  int framesRejected = 0;
  int _consecutiveRejects = 0;
  bool _rejectReported = false;

  /// `true` khi ca trực đang ăn hình từ camera thật.
  ///
  /// Đọc từ field chứ không từ `source` để `_process` (đang await suy luận) không
  /// bị một lần dừng ca trực xen vào đổi mất câu trả lời.
  bool _liveSource = false;
  double fps = 0;

  List<TrackedObject> lastObjects = const [];
  final List<AlertLine> log = [];

  /// Tỉ lệ ngang/dọc của khung hình gần nhất - mặc định 3/4 (dọc) khớp màn hình dọc Android.
  double lastAspect = 3 / 4;

  bool _busy = false;
  bool _describePending = false;

  /// Số hiệu ca trực. Mỗi lần mở hoặc dừng đều tăng số, nên bất kỳ điểm `await`
  /// nào cũng nhận ra "ca mình đang mở đã bị người dùng hủy" và tự dọn.
  ///
  /// Cờ boolean kiểu trước đây (`_stopRequested`) không đủ: `startGuard` từng
  /// `await boot()` (nạp model + giọng 63 MB, vài giây) rồi MỚI xóa cờ, nên bấm
  /// Dừng trong lúc nạp là lệnh dừng bị quên -> camera chạy ngầm trên màn hình
  /// Home, wakelock giữ sáng mãi, tốn pin và nóng máy.
  int _shift = 0;

  bool _disposed = false;
  final Stopwatch _clock = Stopwatch();
  final Stopwatch _fpsWindow = Stopwatch();
  int _framesInWindow = 0;
  Timer? _describeTimer;

  /// Đồng hồ trông camera: AlertEngine chỉ kịp "nhịp vẫn đang quét" khi còn khung
  /// hình gửi về. Camera ngừng trả hình (app khác chiếm, HAL treo, bị nền hóa) thì
  /// app im lặng tuyệt đối, mà người mù hiểu im lặng là "đường thoáng".
  Timer? _watchdog;
  int _watchdogFrames = 0;
  int _watchdogStalls = 0;
  DateTime? _since;

  bool get isRunning => phase == GuardPhase.running;

  /// Nạp model YOLO + giọng nói + cài đặt. Chậm, chỉ chạy một lần khi mở app.
  ///
  /// Lần gọi thứ hai khi lần thứ nhất còn đang chạy phải chờ đúng lần đó. Bản
  /// trước `return` lập tức, nên kịch bản rất thật này hỏng: người dùng sốt ruột
  /// bấm Dừng giữa lúc đang copy 63 MB giọng rồi bấm Bắt đầu lại -> `detector`
  /// vẫn null, `boot()` trả về ngay, và app nói "Ứng dụng gặp sự cố. Đang chuẩn
  /// bị..." - từ chối bảo vệ mà không nêu lý do thật.
  Future<void>? _bootInFlight;

  Future<void> boot() {
    final inflight = _bootInFlight;
    if (inflight != null) return inflight;
    if (phase != GuardPhase.idle && phase != GuardPhase.failed) {
      return Future<void>.value();
    }
    final f = _bootImpl();
    _bootInFlight = f;
    return f.whenComplete(() => _bootInFlight = null);
  }

  Future<void> _bootImpl() async {
    phase = GuardPhase.booting;
    statusMessage = 'Đang chuẩn bị...';
    notifyListeners();
    try {
      vnModelAvailable = !kIsWeb && await YoloDetector.hasAsset(kYoloVnStreetAssetKey);
      var model = store.visionModel;
      if (model == 'vn' && !vnModelAvailable && !kIsWeb) {
        model = 'coco';
      }
      setActiveDataset(switch (model) {
        'o365' => DetectionDataset.objects365,
        'vn' => DetectionDataset.vnStreet,
        _ => DetectionDataset.coco,
      });
      settings = store.loadGuardSettings();
      speech.speed = store.speechSpeed;
      speech.engineMode = store.ttsEngine;
      speech.spatialAudio = store.spatialAudio;
      speech.language = settings.language;
      speech.setMuted(store.muted);
      selfTrace('boot: cai dat xong, muted=${store.muted}');

      if (!kIsWeb && detector == null) {
        // `.timeout()` chỉ hoàn tất cái future derived, còn `YoloDetector.load()`
        // bên dưới vẫn chạy tới cùng và tạo một OrtSession native mà không ai gán
        // vào `detector` -> không ai close(). Bắt lại để đóng cái đến muộn, nếu
        // không mỗi lần bấm thử là thêm một session (model + plugin giải nén
        // asset ra tmp) cho tới khi Android giết app giữa đường.
        final isO365 = model == 'o365';
        final isVn = model == 'vn';
        final assetKey = isO365
            ? kYoloO365AssetKey
            : (isVn ? kYoloVnStreetAssetKey : kYoloCocoAssetKey);
        final loadFuture = YoloDetector.load(
          assetKey: assetKey,
          threads: 4,
          numClasses: isO365 ? 365 : (isVn ? 86 : 80),
        );
        try {
          detector = await loadFuture.timeout(const Duration(seconds: 60));
        } on TimeoutException {
          unawaited(loadFuture.then((d) => d.dispose()).catchError((Object _) {}));
          rethrow;
        }
      }
      if (!kIsWeb && store.depthAssist && depthEstimator == null) {
        depthEstimator = await DepthEstimator.load(threads: 2);
        depthModelAvailable = depthEstimator != null;
      }
      selfTrace('boot: yolo nap xong (depth=${depthModelAvailable ? 'on' : 'off'})');
      // TTS cất tiếng được thì mới nói lời từ chối - nên nạp giọng trước khi mở ca trực
      final bootFuture = speech.boot(
        onStageProgress: (done, total) {
          if (done == total || done % 5 == 0) selfTrace('boot: stage $done/$total');
        },
      );
      try {
        await bootFuture.timeout(const Duration(minutes: 3));
      } on TimeoutException {
        unawaited(bootFuture.catchError((Object _) {}));
        rethrow;
      }
      selfTrace('boot: giong xong, phase=${speech.phase.name}');
      statusMessage = kIsWeb ? 'Sẵn sàng (Xem giao diện Web)' : 'Sẵn sàng';
      phase = GuardPhase.stopped;
    } catch (e) {
      selfTrace('boot THAT BAI: $e');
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
    final shift = ++_shift;
    if (_disposed) return;
    _autoPocketTimer?.cancel();
    _autoPocketTimer = null;
    if (isPocketMode) {
      isPocketMode = false;
      unawaited(_control.setPocketScreen(false));
    }
    _autoTorch.reset();
    isTorchOn = false;
    lastFrameLuma = null;
    if (kIsWeb && detector == null) {
      if (phase == GuardPhase.idle || phase == GuardPhase.failed) await boot();
      if (_shift != shift || _disposed) return;
      if (phase == GuardPhase.failed) {
        await _failAndSay(statusMessage ?? 'không khởi tạo được ứng dụng');
        return;
      }
      engine = AlertEngine(
        _effectiveEngineSettings(),
        cooldown: _effectiveCooldown(),
      );
      _resetVisionTrackers();
      _street = StreetSceneTracker(language: settings.language);
      isSimulating = false;
      _simIndex = 0;
      lastObjects = const [];
      log.clear();
      framesProcessed = 0;
      framesSkipped = 0;
      framesRejected = 0;
      _consecutiveRejects = 0;
      _rejectReported = false;
      alertsSpoken = 0;
      alertsDropped = 0;
      boxesIgnored = 0;
      alertsSuppressed = 0;

      await _closeSource();
      if (_shift != shift || _disposed) return;
      source = WebPreviewFrameSource();
      _liveSource = false;
      _clock
        ..reset()
        ..start();
      _fpsWindow
        ..reset()
        ..start();
      _since = DateTime.now();
      phase = GuardPhase.running;
      statusMessage = 'Chế độ xem giao diện Web — bấm Demo giả lập để xem Radar';
      _scheduleAutoPocket();
      if (store.torchMode == TorchMode.on) {
        unawaited(_applyTorch(true, announce: false));
      }
      notifyListeners();
      return;
    }

    // failed cũng phải cho nạp lại: `boot()` mở đường từ `failed` nên người dùng
    // sửa được lỗi (cấp quyền, bật tiếng) rồi bấm Bắt đầu là đi tiếp, không cần
    // thoát app.
    if (detector == null || phase == GuardPhase.failed) await boot();
    if (_shift != shift || _disposed) return; // người dùng đã thoát màn hình
    if (phase == GuardPhase.failed || detector == null) {
      await _failAndSay(statusMessage ?? 'không nạp được model');
      return;
    }
    phase = GuardPhase.starting;
    statusMessage = 'Đang mở camera...';
    notifyListeners();

    engine = AlertEngine(
      _effectiveEngineSettings(),
      cooldown: _effectiveCooldown(),
    );
    _resetVisionTrackers();
    _street = StreetSceneTracker(language: settings.language);
    isSimulating = false;
    _simIndex = 0;
    lastObjects = const [];
    log.clear();
    framesProcessed = 0;
    framesSkipped = 0;
    framesRejected = 0;
    _consecutiveRejects = 0;
    _rejectReported = false;
    alertsSpoken = 0;
    alertsDropped = 0;
    boxesIgnored = 0;
    // Phải reset cùng lô với hai bộ đếm ở trên: để lại số của ca trước thì
    // `healthLine()` báo "N cảnh báo bị giữ lại" ngay khi vừa bắt đầu, tức app
    // nói dối về ca trực hiện tại bằng dữ liệu của ca đã tắt.
    alertsSuppressed = 0;

    // Nguồn cũ phải đóng TRƯỚC khi gán nguồn mới: CameraController cũ vẫn giữ
    // phiên CameraX, mở lần hai trên nhiều máy trả lỗi vĩnh viễn tới khi khởi
    // động lại app.
    await _closeSource();
    if (_shift != shift || _disposed) return;

    // `activeSource` là nguồn đang mở ở ca trực này để dọn sạch nếu hủy ca
    FrameSource? activeSource;
    try {
      final src = await _pickSource().timeout(const Duration(seconds: 5));
      if (_shift != shift || _disposed) {
        await _shutSource(src);
        return;
      }
      activeSource = src;
      source = src;
      // Gán TRƯỚC khi `start()`: camera đã đẩy khung hình ngay sau khi
      // `startImageStream` thành công, còn `_liveSource` ở dưới thì chỉ gán sau khi
      // `start()` return. Để muộn thì vài khung đầu của CA THẬT bị xử như ảnh diễn
      // - tức vật cản thật bị im lặng. Hướng sai này không được phép tồn tại.
      _liveSource = src.isLive;
      try {
        await src.start(_onFrame, isBusy: () => _busy || phase != GuardPhase.running).timeout(const Duration(seconds: 8));
      } catch (e) {
        debugPrint('startGuard src.start error: $e');
        await _releaseSource(src);
        activeSource = null;
        // Phải kiểm tra ca trực TRƯỚC khi mở thứ gì khác: `start()` ném lỗi "đã hủy"
        // chính vì người dùng vừa bấm Dừng, mà nhánh dự phòng dưới đây thì mở lại
        // một nguồn mới - tức là bật lại đúng cái họ vừa tắt.
        if (_shift != shift || _disposed) return;
        if (src is ReplayFrameSource) {
          await _failAndSay('không mở được nguồn khung hình: $e');
          return;
        }
        // Camera hỏng mà còn chế độ phát lại thì đừng bỏ người dùng giữa đường.
        // Nguồn diễn KHÔNG thay được camera thật về mặt an toàn: nó chỉ để app còn
        // nói được gì đó, và `_process` sẽ chặn mọi cảnh báo vật cản từ nó.
        statusMessage = 'Camera lỗi ($e), chuyển sang ảnh mẫu.';
        final demo = _replaySource();
        activeSource = demo;
        source = demo;
        _liveSource = demo.isLive;
        try {
          await demo.start(_onFrame, isBusy: () => _busy || phase != GuardPhase.running).timeout(const Duration(seconds: 5));
        } catch (e2) {
          debugPrint('startGuard demo.start error: $e2');
          await _releaseSource(demo);
          activeSource = null;
          if (_shift != shift || _disposed) return;
          await _failAndSay('không mở được nguồn khung hình: $e2');
          return;
        }
      }

      if (_shift != shift || _disposed) {
        // màn hình đã bị đóng trong lúc mở nguồn: dọn sạch phần CA NÀY đã mở
        await _releaseSource(activeSource);
        return;
      }
      _liveSource = source?.isLive ?? false;
      if (!_liveSource) {
        // Nói ngay từ đầu: người dùng phải biết thứ app đang "nhìn" là ảnh diễn.
        // Không nói được (muted/mất giọng) thì rung là kênh cuối cùng còn lại.
        if (!speech.announce(kDemoNotice)) {
          try {
            HapticFeedback.heavyImpact();
          } catch (_) {}
        }
      }

      _clock
        ..reset()
        ..start();
      _fpsWindow
        ..reset()
        ..start();
      _since = DateTime.now();
      phase = GuardPhase.running;
      try {
        await WakelockPlus.enable();
      } catch (e) {
        debugPrint('WakelockPlus.enable error: $e');
      }
      _startDescribeTimer();
      _startWatchdog();
      _scheduleAutoPocket();
      unawaited(_control.setLightSensor(true));
      if (store.torchMode == TorchMode.on) {
        unawaited(_applyTorch(true, announce: false));
      }
      statusMessage = _liveSource
          ? 'Đang quét: ${source?.label ?? ''}'
          : 'Chế độ kiểm tra (ảnh mẫu): ${source?.label ?? ''}';
      notifyListeners();
    } catch (e, st) {
      debugPrint('startGuard unhandled error: $e\n$st');
      if (activeSource != null) {
        await _releaseSource(activeSource);
      }
      if (_shift != shift || _disposed) return;
      await _failAndSay('Lỗi mở ca trực: $e');
    }
  }

  /// Đóng và rút hẳn `s` khỏi field, nhưng chỉ khi `source` vẫn chính là `s`.
  Future<void> _releaseSource(FrameSource? s) async {
    if (identical(source, s)) source = null;
    await _shutSource(s);
  }

  Future<void> stopGuard() async {
    if (_disposed) return;
    _resetVisionTrackers();
    _autoPocketTimer?.cancel();
    _autoPocketTimer = null;
    if (isPocketMode) {
      isPocketMode = false;
      unawaited(_control.setPocketScreen(false));
    }
    unawaited(_control.setLightSensor(false));
    _autoTorch.reset();
    if (isTorchOn) {
      isTorchOn = false;
      final s = source;
      if (s != null) unawaited(s.setTorch(false));
    }
    final shift = ++_shift; // hủy mọi `startGuard` đang dở, nó sẽ tự dọn phần nó đã mở
    if (phase == GuardPhase.idle || phase == GuardPhase.stopped) return;
    final wasRunning = phase == GuardPhase.running;
    // `booting`: một `_bootImpl` còn đang chạy nền dưới một future đang chờ. Đặt
    // phase = stopped giữa lúc đó là nói dối - model/giọng chưa xong, và lần Bắt
    // đầu sau sẽ đọc `statusMessage` ('Đang chuẩn bị...') làm nguyên nhân sự cố.
    final booting = phase == GuardPhase.booting;
    // `failed`: lý do hỏng đang nằm trong `statusMessage` và người dùng cần được
    // nghe nó, không phải bị đè bằng 'Đã dừng.'
    final wasFailed = phase == GuardPhase.failed;

    // Ngắt phase ngay để chặn nhận khung mới và ngắt watchdog
    if (!booting && !wasFailed) {
      phase = GuardPhase.stopped;
      statusMessage = 'Đang dừng...';
    }

    _describeTimer?.cancel();
    _describeTimer = null;
    _watchdog?.cancel();
    _watchdog = null;
    await _closeSource();
    if (_shift != shift) return;

    _liveSource = false;
    isSimulating = false;
    _simIndex = 0;
    engine?.reset();
    _clock.stop();
    try {
      await WakelockPlus.disable();
    } catch (_) {}
    try {
      await speech.silence();
    } catch (_) {}
    if (!booting) {
      phase = wasFailed ? GuardPhase.failed : GuardPhase.stopped;
      if (!wasFailed) statusMessage = 'Đã dừng.';
    }
    if (wasRunning) speech.announce('Đã dừng canh đường.');
    if (!_disposed) notifyListeners();
  }

  Future<void> _shutSource(FrameSource? s) async {
    if (s == null) return;
    try {
      await s.stop().timeout(const Duration(seconds: 4));
    } catch (e) {
      debugPrint('source.stop: $e');
    }
    try {
      await s.dispose().timeout(const Duration(seconds: 4));
    } catch (e) {
      debugPrint('source.dispose: $e');
    }
  }

  Future<void>? _closingSourceInFlight;

  Future<void> _closeSource() async {
    while (_closingSourceInFlight != null) {
      try {
        await _closingSourceInFlight!.timeout(const Duration(seconds: 5));
      } catch (_) {
        _closingSourceInFlight = null;
        break;
      }
    }
    final s = source;
    source = null;
    if (s != null) {
      final f = _shutSource(s);
      _closingSourceInFlight = f;
      try {
        await f.timeout(const Duration(seconds: 5));
      } catch (e) {
        debugPrint('closeSource timeout: $e');
      } finally {
        if (identical(_closingSourceInFlight, f)) {
          _closingSourceInFlight = null;
        }
      }
    }
  }

  void _startWatchdog() {
    _watchdog?.cancel();
    _watchdogFrames = framesProcessed;
    _watchdogStalls = 0;
    _watchdog = Timer.periodic(const Duration(seconds: 4), (_) {
      if (_disposed || phase != GuardPhase.running) return;
      if (framesProcessed > _watchdogFrames) {
        _watchdogFrames = framesProcessed;
        _watchdogStalls = 0;
        return;
      }
      _watchdogStalls++;
      // Nhịp 4 s: nới ngưỡng để máy Android tầm trung chạy YOLO26m trên CPU
      // không bị hiểu nhầm là treo camera khi một khung suy luận mất > 2-3 giây.
      if (_watchdogStalls == 4) {
        // 16 s: cảnh báo nhẹ vào hàng đợi thường
        HapticFeedback.mediumImpact();
        statusMessage = 'Chậm: chưa nhận được khung hình mới.';
        speech.enqueue(const Utterance('Chưa nhận được khung hình mới.', tag: 'watchdog'));
        notifyListeners();
      } else if (_watchdogStalls >= 8) {
        // 32 s: camera kẹt thật mới ngắt ca trực
        unawaited(_failAndSay('camera ngừng gửi khung hình'));
      }
    });
  }

  /// Người dùng bấm "nói cho tôi biết trước mặt có gì".
  void requestDescribe() {
    if (phase != GuardPhase.running) {
      if (phase != GuardPhase.starting) speech.announce('Ứng dụng đang không quét.');
      return;
    }
    if (framesProcessed == 0 || _consecutiveRejects > 0) {
      speech.announce('Camera không nhìn rõ. Hãy kiểm tra lại ống kính.');
      return;
    }
    _describePending = true;
  }

  /// Hủy yêu cầu mô tả đang chờ (dùng khi cú chạm thứ hai tạo thành chạm đúp).
  void cancelPendingDescribe() {
    _describePending = false;
  }

  /// Nguồn khung hiện tại có phải là ảnh mẫu phát lại (dùng trên máy ảo / không có camera).
  bool get isReplayMode => !_liveSource;

  /// Kích hoạt kịch bản giả lập vật cản đường phố tương tác cho Máy ảo Android
  /// (không có camera thật). Mỗi lần bấm hoặc gọi sẽ chuyển qua 5 tình huống
  /// thực tế (Trái -> Chính diện nguy cấp -> Phải -> Nhiều vật -> Đường thoáng)
  /// kèm vẽ hộp HUD trực tiếp và phát Âm thanh 3D Binaural Sonar + giọng đọc VieNeu.
  /// Thoát chế độ giả lập và quay về quét camera thực tế.
  void exitSimulation() {
    if (!isSimulating) return;
    isSimulating = false;
    _simIndex = 0;
    lastObjects = const [];
    lastDepthAnalysis = null;
    statusMessage = 'Đã quay lại chế độ Camera thực tế';
    notifyListeners();
  }

  void triggerEmulatorSimulation() {
    HapticFeedback.mediumImpact();
    if (_liveSource) {
      speech.announce('Chế độ giả lập chỉ dùng cho máy ảo.');
      return;
    }
    if (isSimulating && _simIndex >= kSimTotalSteps) {
      exitSimulation();
      return;
    }
    isSimulating = true;
    speech.clearQueue();
    final step = _simIndex % kSimTotalSteps;
    _simIndex++;

    switch (step) {
      case 0:
        statusMessage = 'Giả lập [1/$kSimTotalSteps]: Người bên trái (2.0m) + Chó nhỏ bên phải (2.6m)';
        lastObjects = const [
          TrackedObject(
            key: 'sim_person_left',
            cocoId: 0,
            specKey: 'person',
            nameVi: 'người',
            zone: Zone.left,
            band: Band.mid,
            tier: Tier.warning,
            meters: 2.0,
            risk: 0.62,
            conf: 0.92,
            closingSpeed: 0.1,
            overhead: false,
            boxNorm: [0.06, 0.22, 0.24, 0.56],
            ageS: 1.2,
          ),
          TrackedObject(
            key: 'sim_dog_right',
            cocoId: 16,
            specKey: 'dog',
            nameVi: 'con chó',
            zone: Zone.right,
            band: Band.mid,
            tier: Tier.warning,
            meters: 2.6,
            risk: 0.48,
            conf: 0.87,
            closingSpeed: 0.2,
            overhead: false,
            boxNorm: [0.70, 0.56, 0.22, 0.26],
            ageS: 0.9,
          ),
        ];
        lastDepthAnalysis = const DepthAnalysis(
          corridorMeters: {Zone.left: 2.0, Zone.center: 4.5, Zone.right: 2.6},
          hazards: [],
          dropOffScore: 0.08,
          inferenceMs: 118,
        );
        emitAlerts([
          const Alert(
            key: 'sim_person_left',
            kind: kindAlert,
            text: 'Cẩn thận. Người bên trái, cách hai bước.',
            tier: Tier.warning,
            zone: Zone.left,
            band: Band.mid,
            meters: 2.0,
            risk: 0.62,
            preempt: true,
            tMs: 0,
          ),
        ]);
      case 1:
        statusMessage = 'Giả lập [2/$kSimTotalSteps]: Xe máy lao tới chính diện (1.1m) + Người bên phải (2.8m)';
        lastObjects = const [
          TrackedObject(
            key: 'sim_moto_center',
            cocoId: 3,
            specKey: 'motorcycle',
            nameVi: 'xe máy',
            zone: Zone.center,
            band: Band.near,
            tier: Tier.critical,
            meters: 1.1,
            risk: 0.95,
            conf: 0.96,
            closingSpeed: 1.8,
            overhead: false,
            boxNorm: [0.34, 0.20, 0.32, 0.68],
            ageS: 0.8,
          ),
          TrackedObject(
            key: 'sim_person_right',
            cocoId: 0,
            specKey: 'person',
            nameVi: 'người',
            zone: Zone.right,
            band: Band.mid,
            tier: Tier.warning,
            meters: 2.8,
            risk: 0.52,
            conf: 0.89,
            closingSpeed: 0.0,
            overhead: false,
            boxNorm: [0.72, 0.25, 0.22, 0.50],
            ageS: 1.1,
          ),
        ];
        lastDepthAnalysis = const DepthAnalysis(
          corridorMeters: {Zone.left: 4.2, Zone.center: 1.1, Zone.right: 2.8},
          hazards: [],
          dropOffScore: 0.05,
          inferenceMs: 122,
        );
        emitAlerts([
          const Alert(
            key: 'sim_moto_center',
            kind: kindAlert,
            text: 'Dừng lại. Xe máy phía trước, đang tới rất nhanh.',
            tier: Tier.critical,
            zone: Zone.center,
            band: Band.near,
            meters: 1.1,
            risk: 0.95,
            preempt: true,
            tMs: 0,
          ),
        ]);
      case 2:
        statusMessage = 'Giả lập [3/$kSimTotalSteps]: Ô tô áp sát bên phải (1.3m) + Xe buýt phía xa (3.8m)';
        lastObjects = const [
          TrackedObject(
            key: 'sim_car_right',
            cocoId: 2,
            specKey: 'car',
            nameVi: 'ô tô',
            zone: Zone.right,
            band: Band.near,
            tier: Tier.critical,
            meters: 1.3,
            risk: 0.89,
            conf: 0.94,
            closingSpeed: 0.6,
            overhead: false,
            boxNorm: [0.64, 0.26, 0.32, 0.58],
            ageS: 1.5,
          ),
          TrackedObject(
            key: 'sim_bus_left',
            cocoId: 5,
            specKey: 'bus',
            nameVi: 'xe buýt',
            zone: Zone.left,
            band: Band.far,
            tier: Tier.info,
            meters: 3.8,
            risk: 0.42,
            conf: 0.91,
            closingSpeed: 0.3,
            overhead: false,
            boxNorm: [0.04, 0.18, 0.26, 0.46],
            ageS: 1.8,
          ),
        ];
        lastDepthAnalysis = const DepthAnalysis(
          corridorMeters: {Zone.left: 3.8, Zone.center: 4.6, Zone.right: 1.3},
          hazards: [],
          dropOffScore: 0.06,
          inferenceMs: 120,
        );
        emitAlerts([
          const Alert(
            key: 'sim_car_right',
            kind: kindAlert,
            text: 'Dừng lại. Ô tô bên phải, rất gần.',
            tier: Tier.critical,
            zone: Zone.right,
            band: Band.near,
            meters: 1.3,
            risk: 0.89,
            preempt: true,
            tMs: 0,
          ),
        ]);
      case 3:
        statusMessage = 'Giả lập [4/$kSimTotalSteps]: Đa vật cản (Người chính diện + Xe đạp bên trái)';
        lastObjects = const [
          TrackedObject(
            key: 'sim_person_center',
            cocoId: 0,
            specKey: 'person',
            nameVi: 'người',
            zone: Zone.center,
            band: Band.mid,
            tier: Tier.warning,
            meters: 1.9,
            risk: 0.68,
            conf: 0.91,
            closingSpeed: 0.2,
            overhead: false,
            boxNorm: [0.38, 0.24, 0.24, 0.58],
            ageS: 1.4,
          ),
          TrackedObject(
            key: 'sim_bike_left',
            cocoId: 1,
            specKey: 'bicycle',
            nameVi: 'xe đạp',
            zone: Zone.left,
            band: Band.mid,
            tier: Tier.warning,
            meters: 2.3,
            risk: 0.55,
            conf: 0.88,
            closingSpeed: 0.1,
            overhead: false,
            boxNorm: [0.05, 0.32, 0.25, 0.46],
            ageS: 1.1,
          ),
        ];
        lastDepthAnalysis = const DepthAnalysis(
          corridorMeters: {Zone.left: 2.3, Zone.center: 1.9, Zone.right: 4.4},
          hazards: [],
          dropOffScore: 0.09,
          inferenceMs: 124,
        );
        emitAlerts([
          const Alert(
            key: 'sim_multi',
            kind: kindAlert,
            text: 'Cẩn thận. Người phía trước, cách hai bước.',
            tier: Tier.warning,
            zone: Zone.center,
            band: Band.mid,
            meters: 1.9,
            risk: 0.68,
            preempt: true,
            tMs: 0,
          ),
        ]);
      case 4:
        statusMessage = 'Giả lập [5/$kSimTotalSteps]: Đường phố VN — Ổ gà sâu chính diện (1.4m) + Cọc tiêu (1.9m)';
        lastObjects = const [
          TrackedObject(
            key: 'sim_pothole_center',
            cocoId: 81,
            specKey: 'pothole',
            nameVi: 'ổ gà',
            zone: Zone.center,
            band: Band.near,
            tier: Tier.critical,
            meters: 1.4,
            risk: 0.91,
            conf: 0.90,
            closingSpeed: 0.0,
            overhead: false,
            boxNorm: [0.34, 0.62, 0.32, 0.20],
            ageS: 0.9,
          ),
          TrackedObject(
            key: 'sim_cone_right',
            cocoId: 83,
            specKey: 'traffic_cone',
            nameVi: 'cọc tiêu',
            zone: Zone.right,
            band: Band.mid,
            tier: Tier.warning,
            meters: 1.9,
            risk: 0.61,
            conf: 0.93,
            closingSpeed: 0.0,
            overhead: false,
            boxNorm: [0.71, 0.44, 0.16, 0.34],
            ageS: 1.2,
          ),
        ];
        lastDepthAnalysis = const DepthAnalysis(
          corridorMeters: {Zone.left: 3.9, Zone.center: 1.4, Zone.right: 1.9},
          hazards: [],
          dropOffScore: 0.42,
          inferenceMs: 121,
        );
        emitAlerts([
          const Alert(
            key: 'sim_pothole_center',
            kind: kindAlert,
            text: 'Dừng lại. Ổ gà phía trước, rất gần.',
            tier: Tier.critical,
            zone: Zone.center,
            band: Band.near,
            meters: 1.4,
            risk: 0.91,
            preempt: true,
            tMs: 0,
          ),
        ]);
      case 5:
        statusMessage = 'Giả lập [6/$kSimTotalSteps]: Đường phố VN — Cầu thang chính diện (1.6m) + Cột điện trái (2.1m)';
        lastObjects = const [
          TrackedObject(
            key: 'sim_stairs_center',
            cocoId: 80,
            specKey: 'stairs',
            nameVi: 'cầu thang',
            zone: Zone.center,
            band: Band.mid,
            tier: Tier.warning,
            meters: 1.6,
            risk: 0.78,
            conf: 0.92,
            closingSpeed: 0.0,
            overhead: false,
            boxNorm: [0.32, 0.40, 0.36, 0.42],
            ageS: 1.3,
          ),
          TrackedObject(
            key: 'sim_pole_left',
            cocoId: 82,
            specKey: 'utility_pole',
            nameVi: 'cột điện',
            zone: Zone.left,
            band: Band.mid,
            tier: Tier.warning,
            meters: 2.1,
            risk: 0.64,
            conf: 0.89,
            closingSpeed: 0.0,
            overhead: false,
            boxNorm: [0.10, 0.08, 0.12, 0.78],
            ageS: 1.5,
          ),
        ];
        lastDepthAnalysis = const DepthAnalysis(
          corridorMeters: {Zone.left: 2.1, Zone.center: 1.6, Zone.right: 4.1},
          hazards: [],
          dropOffScore: 0.22,
          inferenceMs: 119,
        );
        emitAlerts([
          const Alert(
            key: 'sim_stairs_center',
            kind: kindAlert,
            text: 'Cẩn thận. Cầu thang phía trước, cách hai bước.',
            tier: Tier.warning,
            zone: Zone.center,
            band: Band.mid,
            meters: 1.6,
            risk: 0.78,
            preempt: true,
            tMs: 0,
          ),
        ]);
      case 6:
        statusMessage = 'Giả lập [7/$kSimTotalSteps]: Đường phố VN — Rào chắn công trình (1.2m) + Cọc tiêu + Xe máy';
        lastObjects = const [
          TrackedObject(
            key: 'sim_barrier_center',
            cocoId: 84,
            specKey: 'barrier',
            nameVi: 'rào chắn',
            zone: Zone.center,
            band: Band.near,
            tier: Tier.critical,
            meters: 1.2,
            risk: 0.90,
            conf: 0.94,
            closingSpeed: 0.0,
            overhead: false,
            boxNorm: [0.30, 0.34, 0.40, 0.46],
            ageS: 1.0,
          ),
          TrackedObject(
            key: 'sim_cone_left',
            cocoId: 83,
            specKey: 'traffic_cone',
            nameVi: 'cọc tiêu',
            zone: Zone.left,
            band: Band.mid,
            tier: Tier.warning,
            meters: 1.8,
            risk: 0.59,
            conf: 0.88,
            closingSpeed: 0.0,
            overhead: false,
            boxNorm: [0.08, 0.46, 0.16, 0.32],
            ageS: 1.1,
          ),
          TrackedObject(
            key: 'sim_moto_right',
            cocoId: 3,
            specKey: 'motorcycle',
            nameVi: 'xe máy',
            zone: Zone.right,
            band: Band.mid,
            tier: Tier.warning,
            meters: 2.4,
            risk: 0.66,
            conf: 0.91,
            closingSpeed: 0.7,
            overhead: false,
            boxNorm: [0.72, 0.30, 0.22, 0.46],
            ageS: 0.8,
          ),
        ];
        lastDepthAnalysis = const DepthAnalysis(
          corridorMeters: {Zone.left: 1.8, Zone.center: 1.2, Zone.right: 2.4},
          hazards: [],
          dropOffScore: 0.10,
          inferenceMs: 125,
        );
        emitAlerts([
          const Alert(
            key: 'sim_barrier_center',
            kind: kindAlert,
            text: 'Dừng lại. Rào chắn phía trước, rất gần.',
            tier: Tier.critical,
            zone: Zone.center,
            band: Band.near,
            meters: 1.2,
            risk: 0.90,
            preempt: true,
            tMs: 0,
          ),
        ]);
      case 7:
        statusMessage = 'Giả lập [8/$kSimTotalSteps]: Đường phố VN — Cửa kính trong suốt phía trước (1.3m)';
        lastObjects = const [
          TrackedObject(
            key: 'sim_glass_center',
            cocoId: 85,
            specKey: 'glass_door',
            nameVi: 'cửa kính',
            zone: Zone.center,
            band: Band.near,
            tier: Tier.critical,
            meters: 1.3,
            risk: 0.92,
            conf: 0.87,
            closingSpeed: 0.0,
            overhead: true,
            boxNorm: [0.28, 0.14, 0.44, 0.72],
            ageS: 1.2,
          ),
        ];
        lastDepthAnalysis = const DepthAnalysis(
          corridorMeters: {Zone.left: 2.9, Zone.center: 1.3, Zone.right: 3.1},
          hazards: [],
          dropOffScore: 0.04,
          inferenceMs: 117,
        );
        emitAlerts([
          const Alert(
            key: 'sim_glass_center',
            kind: kindAlert,
            text: 'Dừng lại. Cửa kính phía trước, rất gần.',
            tier: Tier.critical,
            zone: Zone.center,
            band: Band.near,
            meters: 1.3,
            risk: 0.92,
            preempt: true,
            tMs: 0,
          ),
        ]);
      case 8:
        statusMessage = 'Giả lập [9/$kSimTotalSteps]: Depth V2 — Bậc tụt xuống chính diện + Vật cản lạ bên phải';
        lastObjects = const [];
        lastDepthAnalysis = const DepthAnalysis(
          corridorMeters: {Zone.left: 3.6, Zone.center: 1.2, Zone.right: 1.5},
          hazards: [
            DepthHazard(
              type: DepthHazardType.dropOff,
              zone: Zone.center,
              meters: 1.2,
              tier: Tier.warning,
              closeness: 0.84,
              confidence: 0.88,
              regionNorm: [0.28, 0.66, 0.44, 0.26],
            ),
            DepthHazard(
              type: DepthHazardType.unknownObstacle,
              zone: Zone.right,
              meters: 1.5,
              tier: Tier.warning,
              closeness: 0.82,
              confidence: 0.83,
              regionNorm: [0.68, 0.24, 0.24, 0.46],
            ),
          ],
          dropOffScore: 0.48,
          inferenceMs: 121,
        );
        emitAlerts([
          const Alert(
            key: 'sim_depth_dropoff',
            kind: kindDepth,
            text: 'Cẩn thận. Có bậc xuống hoặc hố sâu phía trước.',
            tier: Tier.warning,
            zone: Zone.center,
            band: Band.near,
            meters: 1.2,
            risk: 0.80,
            preempt: true,
            tMs: 0,
          ),
        ]);
      default:
        statusMessage = 'Giả lập [10/$kSimTotalSteps]: Đường phía trước đã thoáng';
        isSimulating = false;
        _simIndex = 0;
        lastObjects = const [];
        lastDepthAnalysis = null;
        emitAlerts([
          const Alert(
            key: 'sim_clear',
            kind: kindClear,
            text: 'Đã qua.',
            tier: Tier.info,
            zone: Zone.center,
            band: Band.ignore,
            meters: 4.0,
            risk: 0.0,
            preempt: true,
            tMs: 0,
          ),
        ]);
    }
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Điều khiển bằng Giọng nói Offline & Phím cứng Âm lượng
  // ---------------------------------------------------------------------------

  Future<void> toggleVoiceCommand() async {
    if (isListeningVoice) {
      await stopVoiceCommand();
    } else {
      await startVoiceCommand();
    }
  }

  Future<void> startVoiceCommand() async {
    HapticFeedback.mediumImpact();
    await speech.silence();
    isListeningVoice = true;
    statusMessage = 'Đang nghe lệnh giọng nói...';
    notifyListeners();
    speech.announce('Đang lắng nghe.');
    final started = await _control.startListening(lang: settings.language);
    if (!started) {
      isListeningVoice = false;
      statusMessage = 'Thiết bị không hỗ trợ nhận diện giọng nói.';
      speech.announce('Thiết bị không hỗ trợ nhận diện giọng nói.');
      HapticFeedback.heavyImpact();
      notifyListeners();
    }
  }

  Future<void> stopVoiceCommand() async {
    await _control.stopListening();
    if (isListeningVoice) {
      isListeningVoice = false;
      statusMessage = 'Đã dừng nghe lệnh.';
      HapticFeedback.lightImpact();
      speech.announce('Đã dừng nghe lệnh.');
      notifyListeners();
    }
  }

  void _onHardwareShortcut(String shortcut) {
    if (_disposed || !store.volumeShortcuts) return;
    switch (shortcut) {
      case 'volume_up_double':
        HapticFeedback.mediumImpact();
        if (isRunning) {
          requestDescribe();
        } else {
          final nav = onNavigateToGuard;
          if (nav != null) {
            nav();
          } else {
            unawaited(startGuard());
          }
        }
      case 'volume_down_double':
      case 'headset_hook':
        HapticFeedback.mediumImpact();
        unawaited(toggleVoiceCommand());
    }
  }

  void _onVoiceStatus(String status, String? detail) {
    if (_disposed) return;
    if (status == 'listening') {
      isListeningVoice = true;
      HapticFeedback.selectionClick();
      notifyListeners();
    } else if (status == 'stopped') {
      isListeningVoice = false;
      notifyListeners();
    } else if (status == 'error') {
      isListeningVoice = false;
      HapticFeedback.lightImpact();
      statusMessage = detail ?? 'Chưa nghe rõ câu lệnh.';
      speech.enqueue(const Utterance('Chưa nghe rõ câu lệnh.', tag: 'voice_feedback', tier: Tier.info));
      notifyListeners();
    }
  }

  void _onVoiceResult(List<String> candidates) {
    if (_disposed) return;
    isListeningVoice = false;
    final matched = VoiceCommandMatcher.matchCandidates(candidates);
    if (matched == null) {
      final heard = candidates.isNotEmpty ? candidates.first : '';
      statusMessage = heard.isEmpty
          ? 'Chưa nghe rõ câu lệnh.'
          : 'Chưa hiểu lệnh: "$heard"';
      speech.enqueue(const Utterance('Chưa nghe rõ câu lệnh.', tag: 'voice_feedback', tier: Tier.info));
      notifyListeners();
      return;
    }
    final (intent, rawText) = matched;
    lastVoiceCommand = rawText;
    executeVoiceIntent(intent, rawText: rawText);
  }

  /// Thực thi lệnh giọng nói đã nhận diện và phản hồi bằng lời + xúc giác.
  void executeVoiceIntent(VoiceIntent intent, {String? rawText}) {
    HapticFeedback.mediumImpact();
    if (rawText != null && rawText.isNotEmpty) {
      statusMessage = 'Lệnh giọng nói: "$rawText"';
    }
    switch (intent) {
      case VoiceIntent.startGuard:
        if (isRunning) {
          requestDescribe();
        } else {
          final nav = onNavigateToGuard;
          if (nav != null) {
            nav();
          } else {
            unawaited(startGuard());
          }
        }
      case VoiceIntent.stopGuard:
        unawaited(stopGuard());
      case VoiceIntent.describe:
        if (isRunning) {
          requestDescribe();
        } else {
          speech.announce('Ứng dụng đang không quét.');
        }
      case VoiceIntent.slower:
        final next = (speech.speed - 0.15).clamp(0.5, 1.4);
        unawaited(setSpeechSpeed(next));
        speech.enqueue(Utterance('Tốc độ đọc chậm hơn, ${next.toStringAsFixed(2)} lần.', tag: 'speed', tier: Tier.info));
      case VoiceIntent.faster:
        final next = (speech.speed + 0.15).clamp(0.5, 1.4);
        unawaited(setSpeechSpeed(next));
        speech.enqueue(Utterance('Tốc độ đọc nhanh hơn, ${next.toStringAsFixed(2)} lần.', tag: 'speed', tier: Tier.info));
      case VoiceIntent.mute:
        speech.setMuted(true);
        unawaited(store.setMuted(true));
        notifyListeners();
      case VoiceIntent.unmute:
        speech.setMuted(false);
        unawaited(store.setMuted(false));
        speech.announce('Đã bật tiếng.');
        notifyListeners();
      case VoiceIntent.spatialOn:
        unawaited(setSpatialAudio(true));
        speech.announceSpatialPreview();
      case VoiceIntent.spatialOff:
        unawaited(setSpatialAudio(false));
        speech.announce('Đã bật tiếng.');
      case VoiceIntent.status:
        speech.announce('Kiểm tra. Đây là giọng nói của ứng dụng.');
        speech.enqueue(Utterance(healthLine(), tag: 'test'));
      case VoiceIntent.simulate:
        triggerEmulatorSimulation();
      case VoiceIntent.switchCamera:
        unawaited(switchCamera());
      case VoiceIntent.pocketOn:
        unawaited(setPocketMode(true));
      case VoiceIntent.pocketOff:
        unawaited(setPocketMode(false));
      case VoiceIntent.torchOn:
        unawaited(setTorchMode(TorchMode.on));
      case VoiceIntent.torchOff:
        unawaited(setTorchMode(TorchMode.off));
      case VoiceIntent.torchAuto:
        unawaited(setTorchMode(TorchMode.auto));
      case VoiceIntent.themeLight:
        unawaited(setThemeMode(ThemeMode.light));
      case VoiceIntent.themeDark:
        unawaited(setThemeMode(ThemeMode.dark));
      case VoiceIntent.themeSystem:
        unawaited(setThemeMode(ThemeMode.system));
    }
    notifyListeners();
  }

  /// Đổi qua lại giữa Camera sau và Camera trước trong ca trực thời gian thực.
  String get sourceLabel => source?.label ?? '';

  Future<void> switchCamera() async {
    final s = source;
    if (s == null) return;
    if (!s.canSwitchCamera) {
      statusMessage = 'Nguồn hiện tại không hỗ trợ đổi camera';
      speech.announce('Nguồn hiện tại không hỗ trợ đổi camera');
      notifyListeners();
      return;
    }
    HapticFeedback.selectionClick();
    statusMessage = 'Đang chuyển đổi camera...';
    notifyListeners();

    final ok = await s.switchCamera();
    if (ok) {
      HapticFeedback.mediumImpact();
      final isFront = s.label.contains('trước');
      if (isFront) {
        isTorchOn = false;
        _autoTorch.reset();
      } else if (store.torchMode == TorchMode.on && s.supportsTorch) {
        unawaited(_applyTorch(true, announce: false));
      }
      statusMessage = 'Đang quét: ';
      speech.announce(isFront ? 'Đã chuyển sang camera trước' : 'Đã chuyển sang camera sau');
    } else {
      HapticFeedback.heavyImpact();
      statusMessage = 'Thiết bị không có camera khác để chuyển';
      speech.announce('Thiết bị chỉ có một camera');
    }
    notifyListeners();
  }

  /// Giãn khoảng nghỉ tối thiểu giữa hai câu và cooldown theo tốc độ đọc mà
  /// người dùng chọn: khi đọc chậm (0.5x..0.85x), một câu kéo dài 2.5-3.5 s nên
  /// engine phải chờ lâu hơn tương ứng, tránh bắn câu mới khi câu cũ chưa dứt.
  GuardSettings _effectiveEngineSettings() {
    final scale = (1.0 / speech.speed.clamp(0.5, 1.4)).clamp(0.8, 2.2);
    final interval = (2600 * scale).round();
    return settings.copyWith(minIntervalMs: interval, maxAlertsPerFrame: 1);
  }

  Map<Tier, int> _effectiveCooldown() {
    final scale = (1.0 / speech.speed.clamp(0.5, 1.4)).clamp(0.8, 2.2);
    return <Tier, int>{
      Tier.info: (9500 * scale).round(),
      Tier.warning: (6500 * scale).round(),
      Tier.critical: (4000 * scale).round(),
    };
  }

  void _syncEnginePace() {
    final eng = engine;
    if (eng == null) return;
    eng.s = _effectiveEngineSettings();
    eng.cooldown
      ..clear()
      ..addAll(_effectiveCooldown());
  }

  Future<void> applySettings(GuardSettings next) async {
    settings = next;
    speech.language = next.language;
    await store.saveGuardSettings(next);
    _syncEnginePace();
    notifyListeners();
  }

  double get confThreshold => store.confThreshold;

  Future<void> setConfThreshold(double v) async {
    await store.setConfThreshold(v);
    settings = store.loadGuardSettings();
    _syncEnginePace();
    notifyListeners();
  }

  void _resetVisionTrackers() {
    _stabilizer.reset();
    _depthCal.reset();
    _depthTracker.reset();
    _lastDepthMap = null;
    lastDepthAnalysis = null;
    _depthFrameSeq = 0;
  }

  Future<void> setDepthAssist(bool enabled) async {
    await store.setDepthAssist(enabled);
    _depthTracker.reset();
    if (!enabled) {
      _lastDepthMap = null;
      lastDepthAnalysis = null;
      final old = depthEstimator;
      depthEstimator = null;
      depthModelAvailable = false;
      if (old != null) {
        unawaited(old.dispose());
      }
    } else if (!kIsWeb && depthEstimator == null) {
      depthEstimator = await DepthEstimator.load(threads: 2);
      depthModelAvailable = depthEstimator != null;
    }
    notifyListeners();
  }

  Future<void> setVisionModel(String model) async {
    await store.setVisionModel(model);
    if (!kIsWeb && model == 'vn') {
      vnModelAvailable = await YoloDetector.hasAsset(kYoloVnStreetAssetKey);
    }
    final useVn = model == 'vn' && (kIsWeb || vnModelAvailable);
    final isO365 = model == 'o365';
    setActiveDataset(
      isO365
          ? DetectionDataset.objects365
          : (useVn ? DetectionDataset.vnStreet : DetectionDataset.coco),
    );
    settings = store.loadGuardSettings();
    _resetVisionTrackers();
    if (!kIsWeb && detector != null) {
      final old = detector;
      detector = null;
      try {
        await old?.dispose();
      } catch (_) {}
      final assetKey = isO365
          ? kYoloO365AssetKey
          : (useVn ? kYoloVnStreetAssetKey : kYoloCocoAssetKey);
      detector = await YoloDetector.load(
        assetKey: assetKey,
        threads: 4,
        numClasses: isO365 ? 365 : (useVn ? 86 : 80),
      );
      _syncEnginePace();
      if (model == 'vn' && !vnModelAvailable) {
        statusMessage = 'Chưa có file yolo26m_vn.onnx — đang chạy tạm YOLO26m (80 lớp COCO).';
      }
    }
    notifyListeners();
  }

  Future<void> setTtsEngine(TtsEngineMode mode) async {
    speech.engineMode = mode;
    await store.setTtsEngine(mode);
    notifyListeners();
  }

  Future<void> setSpatialAudio(bool enabled) async {
    speech.spatialAudio = enabled;
    await store.setSpatialAudio(enabled);
    notifyListeners();
  }

  Future<void> setVolumeShortcuts(bool enabled) async {
    await store.setVolumeShortcuts(enabled);
    notifyListeners();
  }

  Future<void> setAutoStart(bool enabled) async {
    await store.setAutoStart(enabled);
    notifyListeners();
  }

  /// Đổi chế độ đèn Flash ban đêm (`auto` / `on` / `off`).
  Future<void> setTorchMode(TorchMode mode, {bool announce = true}) async {
    await store.setTorchMode(mode);
    if (isRunning && (source?.supportsTorch ?? false)) {
      switch (mode) {
        case TorchMode.on:
          _autoTorch.syncManualState(true, _clock.elapsedMilliseconds);
          await _applyTorch(true, announce: announce);
        case TorchMode.off:
          _autoTorch.syncManualState(false, _clock.elapsedMilliseconds);
          await _applyTorch(false, announce: announce);
        case TorchMode.auto:
          _autoTorch.reset();
          if (isTorchOn) {
            await _applyTorch(false, announce: false);
          }
          if (announce) {
            speech.announce('Đã chuyển đèn trợ sáng sang tự động ban đêm.');
          }
      }
    } else if (announce) {
      speech.announce(switch (mode) {
        TorchMode.auto => 'Đã đặt đèn trợ sáng tự động ban đêm.',
        TorchMode.on => 'Đã bật luôn mở đèn flash.',
        TorchMode.off => 'Đã tắt đèn flash.',
      });
    }
    notifyListeners();
  }

  Future<void> cycleTorchMode() {
    final next = switch (store.torchMode) {
      TorchMode.auto => TorchMode.on,
      TorchMode.on => TorchMode.off,
      TorchMode.off => TorchMode.auto,
    };
    return setTorchMode(next);
  }

  /// Đổi chế độ giao diện Sáng / Tối / Theo hệ thống và thông báo bằng lời.
  Future<void> setThemeMode(ThemeMode mode, {bool announce = true}) async {
    await store.setThemeMode(mode);
    if (announce) {
      speech.announce(switch (mode) {
        ThemeMode.light => 'Đã chuyển sang giao diện sáng.',
        ThemeMode.dark => 'Đã chuyển sang giao diện tối.',
        ThemeMode.system => 'Đã đặt giao diện theo hệ thống.',
      });
    }
    notifyListeners();
  }

  Future<void> cycleThemeMode({Brightness? currentBrightness}) {
    final next = switch (store.themeMode) {
      ThemeMode.system =>
        currentBrightness == Brightness.dark ? ThemeMode.light : ThemeMode.dark,
      ThemeMode.light => ThemeMode.dark,
      ThemeMode.dark => ThemeMode.system,
    };
    return setThemeMode(next);
  }

  void _onAmbientLux(double lux) {
    if (_disposed) return;
    lastAmbientLux = lux;
    if (isRunning && _liveSource && (source?.supportsTorch ?? false) && store.torchMode == TorchMode.auto) {
      _evaluateAutoTorch(luma: lastFrameLuma ?? 128.0, tMs: _clock.elapsedMilliseconds);
    }
  }

  void _evaluateAutoTorch({required double luma, required int tMs}) {
    final desired = _autoTorch.update(
      luma: luma,
      ambientLux: lastAmbientLux,
      tMs: tMs,
      mode: store.torchMode,
    );
    if (desired != null && desired != isTorchOn) {
      unawaited(_applyTorch(desired, announce: true, automatic: true));
    }
  }

  Future<void> _applyTorch(
    bool enabled, {
    required bool announce,
    bool automatic = false,
  }) async {
    if (_disposed || _torchBusy) return;
    final s = source;
    if (s == null || !s.supportsTorch) return;
    _torchBusy = true;
    try {
      final ok = await s.setTorch(enabled);
      if (_disposed) return;
      if (ok) {
        isTorchOn = enabled;
        _autoTorch.syncManualState(enabled, _clock.elapsedMilliseconds);
        if (announce) {
          if (automatic) {
            speech.announce(enabled ? 'Trời tối, đã bật đèn trợ sáng.' : 'Đủ sáng, đã tắt đèn trợ sáng.');
          } else {
            speech.announce(enabled ? 'Đã bật đèn flash.' : 'Đã tắt đèn flash.');
          }
        }
        notifyListeners();
      }
    } finally {
      _torchBusy = false;
    }
  }

  /// Bật / tắt chế độ Màn hình Đen Tiết Kiệm Pin (Black Screen / Pocket Mode).
  Future<void> setPocketMode(bool enabled, {bool announce = true}) async {
    if (_disposed || isPocketMode == enabled) return;
    isPocketMode = enabled;
    if (enabled) {
      _autoPocketTimer?.cancel();
      _autoPocketTimer = null;
      await _control.setPocketScreen(true);
      try {
        HapticFeedback.mediumImpact();
      } catch (_) {}
      statusMessage = 'Chế độ Màn hình đen tiết kiệm pin (Đang quét)';
      if (announce) {
        speech.announce(
          'Đã bật màn hình đen tiết kiệm pin. Camera vẫn đang quét. Nhấn giữ hoặc chạm ba lần để mở lại màn hình.',
        );
      }
    } else {
      await _control.setPocketScreen(false);
      try {
        HapticFeedback.lightImpact();
      } catch (_) {}
      statusMessage = _liveSource
          ? 'Đang quét: ${source?.label ?? ''}'
          : (kIsWeb ? 'Chế độ xem giao diện Web — bấm Demo giả lập để xem Radar' : 'Đang quét');
      if (isRunning && store.autoPocketMode) {
        _scheduleAutoPocket();
      }
      if (announce) {
        speech.announce('Đã bật lại màn hình.');
      }
    }
    notifyListeners();
  }

  Future<void> togglePocketMode() => setPocketMode(!isPocketMode);

  Future<void> setAutoPocketMode(bool enabled) async {
    await store.setAutoPocketMode(enabled);
    if (enabled && isRunning && !isPocketMode) {
      _scheduleAutoPocket();
    } else if (!enabled) {
      _autoPocketTimer?.cancel();
      _autoPocketTimer = null;
    }
    notifyListeners();
  }

  void bumpPocketActivity() {
    if (isRunning && store.autoPocketMode && !isPocketMode) {
      _scheduleAutoPocket();
    }
  }

  void _scheduleAutoPocket() {
    _autoPocketTimer?.cancel();
    _autoPocketTimer = null;
    if (!store.autoPocketMode || _disposed || !isRunning || isPocketMode) return;
    _autoPocketTimer = Timer(kAutoPocketDelay, () {
      if (!_disposed && isRunning && !isPocketMode) {
        unawaited(setPocketMode(true));
      }
    });
  }

  Future<void> setStreetScene(bool enabled) async {
    await store.setStreetScene(enabled);
    _street?.reset();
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
    final clamped = v.clamp(0.5, 1.4);
    speech.speed = clamped;
    await store.setSpeechSpeed(clamped);
    _syncEnginePace();
    notifyListeners();
  }

  /// Tăng/giảm nhanh tốc độ đọc theo cử chỉ vuốt lên/xuống (Blind Touchpad) và
  /// đọc ngay câu mẫu để người khiếm thị cảm nhận tốc độ mới.
  Future<void> stepSpeechSpeed(double delta, {bool speakSample = true}) async {
    final raw = (speech.speed + delta).clamp(0.5, 1.4);
    final rounded = ((raw * 20).round() / 20.0).clamp(0.5, 1.4);
    HapticFeedback.mediumImpact();
    await setSpeechSpeed(rounded);
    statusMessage = 'Tốc độ đọc: ${rounded.toStringAsFixed(2)}x';
    if (speakSample) {
      speech.enqueue(Utterance('Tốc độ đọc: ${rounded.toStringAsFixed(2)} lần.', tag: 'speed', tier: Tier.info));
    }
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

  int _consecutiveProcessErrors = 0;

  void _onFrame(RawFrame frame) {
    if (phase != GuardPhase.running || _busy || _disposed) {
      framesSkipped++;
      return;
    }
    if (!frame.isUsable) {
      // Đếm ở đây không phải cho có: watchdog chỉ phát hiện camera **ngừng gửi**
      // khung hình. Loại gửi liên tục những khung 0x0 hoặc bị cắt thì watchdog im
      // lặng, `fillTensor` trả tensor màu xám, và người dùng đứng trước xe tải mà
      // vẫn nghe app báo "đang quét". 30 khung liên tiếp ~ 2 giây ở 15 fps: đủ ngắn
      // để khỏi nhiễu vì một trạm lỏng le, đủ dài để kết luận nguồn hỏng thật.
      framesRejected++;
      _consecutiveRejects++;
      if (_consecutiveRejects >= 30 && !_rejectReported) {
        _rejectReported = true;
        unawaited(_failAndSay('khung hình từ ${source?.label ?? 'nguồn khung hình'} không hợp lệ'));
      }
      return;
    }
    _consecutiveRejects = 0;
    _rejectReported = false;
    _busy = true;
    unawaited(_process(frame));
  }

  Future<void> _process(RawFrame frame) async {
    final det = detector;
    final eng = engine;
    if (det == null || eng == null || _disposed || phase != GuardPhase.running) {
      _busy = false;
      return;
    }
    final shift = _shift;
    try {
      final baseConf = store.confThreshold;
      final minDecodeConf = (baseConf - 0.05).clamp(0.20, 0.85);
      final result = await det.detect(
        frame,
        conf: minDecodeConf,
        crossClassIouThr: 0.55,
        canCrossSuppress: (a, b) => shouldSuppressCrossClassPair(a, b, det.numClasses),
      );
      if (result.numClasses == 365 && activeDataset != DetectionDataset.objects365) {
        setActiveDataset(DetectionDataset.objects365);
      } else if (result.numClasses == 86 && activeDataset != DetectionDataset.vnStreet) {
        setActiveDataset(DetectionDataset.vnStreet);
      } else if (result.numClasses == 80 && activeDataset != DetectionDataset.coco) {
        setActiveDataset(DetectionDataset.coco);
      }
      if (_shift != shift || _disposed || phase != GuardPhase.running) {
        return;
      }
      final depthEst = depthEstimator;
      if (store.depthAssist && depthEst != null) {
        if (_depthFrameSeq++ % 3 == 0 || _lastDepthMap == null) {
          final tDepth = Stopwatch()..start();
          try {
            final dMap = await depthEst.estimate(frame);
            tDepth.stop();
            if (_shift != shift || _disposed || phase != GuardPhase.running) {
              return;
            }
            _lastDepthMap = dMap;
            lastDepthMs = tDepth.elapsedMilliseconds;
          } catch (e) {
            tDepth.stop();
            debugPrint('depth estimate failed: $e');
          }
        }
      }
      // engine dùng mốc của ca trực: đồng hồ tường thuật có thể nhảy khi
      // người ta đổi giờ/ngắt mạng, làm lệch mọi ngưỡng cooldown
      final tMs = _clock.elapsedMilliseconds;
      final luma = result.frameLuma;
      lastFrameLuma = luma;
      if (_liveSource && framesProcessed >= 4 && (source?.supportsTorch ?? false)) {
        _evaluateAutoTorch(luma: luma, tMs: tMs);
      }
      if (_liveSource && speech.speaking) {
        // Loa còn đang đọc câu trước: lùi mốc `lastAnySpokenMs` để câu thường
        // phải chờ loa đọc xong + 900 ms nghỉ lấy hơi, tránh dồn hàng đọc liên thanh.
        final holdMs = tMs - eng.s.minIntervalMs + 900;
        if (holdMs > eng.lastAnySpokenMs) eng.lastAnySpokenMs = holdMs;
      }
      final describe = _describePending;
      _describePending = false;
      final cameraHealthy = _consecutiveRejects == 0 && framesProcessed >= 2;
      var stabilizedDets = _stabilizer.filter(
        result.detections,
        result.frameWidth,
        result.frameHeight,
        tMs,
        result.numClasses,
        baseConf: baseConf,
      );
      var depthAlerts = const <Alert>[];
      final activeDepthMap = store.depthAssist ? _lastDepthMap : null;
      if (activeDepthMap != null) {
        stabilizedDets = _depthCal.attachDepthToDetections(
          activeDepthMap,
          stabilizedDets,
          result.frameWidth,
          result.frameHeight,
          eng.s.camera,
        );
        final analysis = analyzeDepthMap(
          activeDepthMap,
          _depthCal,
          stabilizedDets,
          result.frameWidth,
          result.frameHeight,
          inferenceMs: lastDepthMs,
        );
        lastDepthAnalysis = analysis;
        depthAlerts = _depthTracker.update(
          analysis,
          tMs,
          language: settings.language,
          minTier: eng.s.minTier(),
        );
      } else {
        lastDepthAnalysis = null;
      }
      final frameResult = eng.process(
        stabilizedDets,
        result.frameWidth,
        result.frameHeight,
        tMs: tMs,
        describe: describe,
        cameraHealthy: cameraHealthy,
      );

      if (!isSimulating) {
        lastObjects = frameResult.objects;
      }
      lastAspect = result.frameWidth > 0 && result.frameHeight > 0
          ? result.frameWidth / result.frameHeight
          : 4 / 3;
      lastFrameMs = result.totalMs;
      lastInferenceMs = result.inferenceMs;
      framesProcessed++;
      boxesIgnored = frameResult.dropped;
      _countFps();
      _consecutiveProcessErrors = 0;

      if (!_liveSource) {
        // Nguồn không phải live (ảnh mẫu, ReplayFrameSource): chỉ hiển thị HUD
        // và lưu nhật ký, TUYỆT ĐỐI không phát lời cảnh báo vật cản vào hàng đợi
        // để tránh cảnh báo giả nguy hiểm cho người khiếm thị.
        final suppressed = [...frameResult.alerts, ...depthAlerts];
        alertsSuppressed += suppressed.length;
        for (final a in suppressed) {
          log.insert(
            0,
            AlertLine(text: a.text, tier: a.tier, kind: 'demo', at: DateTime.now()),
          );
          if (log.length > 8) log.removeLast();
        }
        if (describe && !speech.announce(kDemoNotice)) {
          try {
            HapticFeedback.heavyImpact();
          } catch (_) {}
        }
        _maybeNotify();
        return;
      }

      if (!isSimulating) {
        emitLiveAlerts([
          ..._withStreet(frame, result.detections, frameResult, tMs),
          ...depthAlerts,
        ]);
      }
      if (frameResult.heartbeat) {
        // nhịp "vẫn đang quét": chạm nhẹ, không tốn ngân sách lời nói
        try {
          HapticFeedback.lightImpact();
        } catch (_) {}
      }
      _maybeNotify();
    } catch (e, st) {
      debugPrint('Lỗi xử lý khung hình: $e\n$st');
      if (_shift != shift || _disposed || phase != GuardPhase.running) {
        return;
      }
      framesRejected++;
      _consecutiveProcessErrors++;
      // Một lỗi khung hình riêng lẻ không được phép làm dừng ca trực hay sập app.
      // Chỉ khi gặp lỗi liên tục kéo dài mới thông báo cho người dùng.
      if (_consecutiveProcessErrors >= 10) {
        await _failAndSay('Lỗi xử lý khung hình liên tục: $e');
      }
    } finally {
      _busy = false;
    }
  }

  /// Gộp cảnh báo vật cản (đã đổi sang câu có hướng đi) với sự kiện cảnh phố.
  ///
  /// Cảnh phố bọc trong try/catch: đây là tính năng gợi ý, một lỗi phân tích điểm
  /// ảnh không được phép làm dừng ca trực hay mất cảnh báo vật cản.
  List<Alert> _withStreet(
    RawFrame frame,
    List<RawDetection> detections,
    FrameResult frameResult,
    int tMs,
  ) {
    final alerts = directionalizeAlerts(
      frameResult.alerts,
      frameResult.objects,
      settings.language,
    );
    final tracker = _street;
    if (tracker == null || !store.streetScene) return alerts;
    try {
      tracker.language = settings.language;
      final street = tracker.update(
        frame: frame,
        detections: detections,
        tMs: tMs,
        minTier: settings.minTier(),
      );
      if (street.isEmpty) return alerts;
      return [...alerts, ...street];
    } catch (e) {
      debugPrint('street scene: $e');
      return alerts;
    }
  }

  static int _kindPriority(String kind) => switch (kind) {
    kindAlert => 3,
    kindDepth => 2,
    kindStreet => 1,
    _ => 0,
  };

  static int _compareObstacleAlert(Alert a, Alert b) {
    final byTier = b.tier.rank.compareTo(a.tier.rank);
    if (byTier != 0) return byTier;
    final byKind = _kindPriority(b.kind).compareTo(_kindPriority(a.kind));
    if (byKind != 0) return byKind;
    return a.meters.compareTo(b.meters);
  }

  /// Điều phối cảnh báo khi quét camera thật: chọn tối đa 1 cảnh báo quan trọng
  /// nhất mỗi khung hình và không tự cắt ngang khi loa đang đọc dở cảnh báo khác.
  @visibleForTesting
  void emitLiveAlerts(List<Alert> alerts) {
    if (alerts.isEmpty) return;

    final special = <Alert>[];
    final obstacles = <Alert>[];
    for (final a in alerts) {
      if (a.kind == kindSummary || a.kind == kindDisclaimer) {
        special.add(a);
      } else {
        obstacles.add(a);
      }
    }

    if (special.isNotEmpty) {
      emitAlerts(special);
      for (final dropped in obstacles) {
        if (dropped.kind == kindAlert) {
          engine?.onAlertRejected(dropped, wasAnySpoken: true);
        }
      }
      return;
    }

    if (obstacles.isEmpty) return;

    var chosen = obstacles.first;
    for (var i = 1; i < obstacles.length; i++) {
      if (_compareObstacleAlert(obstacles[i], chosen) < 0) {
        chosen = obstacles[i];
      }
    }
    final a = chosen;
    final activeTag = speech.activeTag;
    final speakingObstacle =
        speech.speaking &&
        (activeTag == kindAlert || activeTag == kindDepth || activeTag == kindStreet);

    void rejectAllFrameAlerts({required bool wasAnySpoken}) {
      for (final o in obstacles) {
        if (o.kind == kindAlert) {
          engine?.onAlertRejected(o, wasAnySpoken: wasAnySpoken);
        }
      }
    }

    if (speakingObstacle) {
      if (a.tier == Tier.critical) {
        _hapticFor(a.tier);
        final accepted = speech.enqueueOrReplacePendingAlert(
          Utterance(
            a.text,
            preempt: false,
            tag: a.kind,
            zone: (a.kind == kindAlert || a.kind == kindStreet || a.kind == kindDepth)
                ? a.zone
                : null,
            tier: a.tier,
            meters: a.meters,
          ),
        );
        if (accepted) {
          alertsSpoken++;
          log.insert(0, AlertLine(text: a.text, tier: a.tier, kind: a.kind, at: DateTime.now()));
          if (log.length > 8) log.removeLast();
          for (final dropped in obstacles) {
            if (!identical(dropped, a) && dropped.kind == kindAlert) {
              engine?.onAlertRejected(dropped, wasAnySpoken: true);
            }
          }
        } else {
          alertsDropped++;
          if (speech.activeText != a.text) {
            rejectAllFrameAlerts(wasAnySpoken: false);
          }
        }
      } else {
        rejectAllFrameAlerts(wasAnySpoken: false);
      }
      return;
    }

    if (speech.speaking && a.tier != Tier.critical) {
      rejectAllFrameAlerts(wasAnySpoken: false);
      return;
    }

    for (final dropped in obstacles) {
      if (!identical(dropped, a) && dropped.kind == kindAlert) {
        engine?.onAlertRejected(dropped, wasAnySpoken: true);
      }
    }
    emitAlerts([a]);
  }

  /// Đưa một loạt cảnh báo ra hai kênh: rung thì luôn, tiếng khi nói được.
  ///
  /// Công khai (chỉ để test) vì đây là chỗ chứa bất biến an toàn quan trọng nhất
  /// của app: tắt tiếng không được phép tắt luôn cả rung.
  @visibleForTesting
  void emitAlerts(List<Alert> alerts) {
    var anyAccepted = false;
    for (final a in alerts) {
      // Rung là KÊNH ĐỘC LẬP với tiếng, không phải phần thưởng khi nói thành
      // công. Để `_hapticFor` bên trong `if (accepted)` nghĩa là bật Im lặng sẽ
      // mất LUÔN cả rung - người dùng bấm Im lặng vì ồn rồi đứng trước xe đang
      // tới mà không thấy gì. Engine đã quyết định cảnh báo này đáng báo.
      _hapticFor(a.tier);
      final accepted = speech.enqueue(
        Utterance(
          a.text,
          preempt: a.preempt,
          tag: a.kind,
          zone: (a.kind == kindAlert || a.kind == kindStreet || a.kind == kindDepth)
              ? a.zone
              : null,
          tier: a.tier,
          meters: a.meters,
        ),
      );
      if (accepted) {
        anyAccepted = true;
        alertsSpoken++;
        log.insert(0, AlertLine(text: a.text, tier: a.tier, kind: a.kind, at: DateTime.now()));
        if (log.length > 8) log.removeLast();
      } else {
        alertsDropped++;
        engine?.onAlertRejected(a, wasAnySpoken: anyAccepted);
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
  int _lastObjectCount = 0;
  int _lastAlertCount = 0;

  /// Báo UI khi có cảnh báo mới / vật mới xuất hiện, hoặc mỗi 160 ms để cập nhật
  /// hộp vật thể mượt mà mà không rebuild quá dày.
  void _maybeNotify() {
    final now = DateTime.now();
    final notable = alertsSpoken != _lastAlertCount ||
        (lastObjects.isNotEmpty) != _lastHadObjects ||
        lastObjects.length != _lastObjectCount ||
        now.difference(_lastNotify).inMilliseconds >= 160;
    _lastHadObjects = lastObjects.isNotEmpty;
    _lastObjectCount = lastObjects.length;
    _lastAlertCount = alertsSpoken;
    if (notable) {
      _lastNotify = now;
      notifyListeners();
    }
  }

  /// Dừng mọi thứ rồi báo bằng lời. Thứ tự quan trọng: phải TẮT camera/wakelock
  /// trước, vì `speech.silence()` trong `stopGuard` xóa hàng đợi - nếu nói trước
  /// rồi mới dừng thì câu báo lỗi bị xóa mất, người dùng chỉ thấy app im lặng rồi
  /// camera vẫn sáng.
  Future<void> _failAndSay(String why) async {
    debugPrint('guard failed: $why');
    statusMessage = why;
    // Đặt `failed` TRƯỚC khi gọi stopGuard: stopGuard giữ nguyên `statusMessage`
    // khi thấy phase đã là failed. Nếu làm ngược thứ tự thì người dùng chỉ nghe
    // "Ứng dụng gặp sự cố. Đã dừng." và không bao giờ biết thứ gì hỏng (camera?
    // model? giọng nói?) để tự xử lý - cấp quyền, bật tiếng, hoặc sạc máy.
    phase = GuardPhase.failed;
    await stopGuard();
    if (_disposed) return;
    phase = GuardPhase.failed;
    final said = speech.announce('Ứng dụng gặp sự cố. $why');
    if (!said) {
      // mất giọng rồi thì rung là kênh cuối cùng còn lại
      HapticFeedback.heavyImpact();
    }
    notifyListeners();
  }

  /// Tóm tắt trạng thái bằng lời cho người dùng hỏi hoặc cho màn hình kiểm tra.
  ///
  /// Phải phân biệt "vào được hàng đợi" với "thực sự tới loa": `alertsSpoken` đếm
  /// lúc `enqueue` nhận câu, còn số đã phát thật là `speech.spokenCount`. Nói
  /// "12 cảnh báo đã nói" trong khi 5 câu bị hàng đầy chưa từng thành tiếng là để
  /// app tự xác nhận mình còn sống - sai theo cách nguy hiểm nhất.
  String healthLine() =>
      '${fps.toStringAsFixed(1)} khung/giây, $lastFrameMs ms mỗi khung, '
      '$framesSkipped khung bị bỏ, '
      '${framesRejected > 0 ? '$framesRejected khung hỏng bị từ chối, ' : ''}'
      '$alertsSpoken cảnh báo vào hàng, ${speech.spokenCount} câu đã phát, '
      '$alertsDropped cảnh báo không nói được'
      '${_liveSource ? '' : ', $alertsSuppressed cảnh báo bị giữ lại vì là ảnh mẫu'}';

  Duration get elapsed => _since == null ? Duration.zero : DateTime.now().difference(_since!);

  bool _pausedByLifecycle = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_disposed) return;
    switch (state) {
      case AppLifecycleState.paused:
        if (phase == GuardPhase.running) {
          _pausedByLifecycle = true;
          speech.announce('Ứng dụng vào nền, tạm dừng canh đường.');
          try {
            HapticFeedback.mediumImpact();
          } catch (_) {}
          unawaited(stopGuard());
          statusMessage = 'Tạm dừng do vào nền. Quay lại app để tiếp tục.';
          notifyListeners();
        }
        break;
      case AppLifecycleState.resumed:
        if (_pausedByLifecycle) {
          _pausedByLifecycle = false;
          speech.announce('Đã quay lại ứng dụng. Đang tiếp tục canh đường.');
          try {
            HapticFeedback.mediumImpact();
          } catch (_) {}
          unawaited(startGuard());
        }
        break;
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        // Không tắt camera khi hiện dialog xin quyền Camera/Micro, bảng âm lượng
        // hay thanh thông báo (những sự kiện này chỉ phát `inactive`).
        break;
    }
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    try {
      WidgetsBinding.instance.removeObserver(this);
    } catch (_) {}
    _shift++; // mọi await đang dở trong startGuard/_process sẽ tự hủy
    _autoPocketTimer?.cancel();
    _autoPocketTimer = null;
    unawaited(_control.setLightSensor(false));
    _autoTorch.reset();
    isTorchOn = false;
    if (isPocketMode) {
      isPocketMode = false;
      unawaited(_control.setPocketScreen(false));
    }
    _describeTimer?.cancel();
    _watchdog?.cancel();
    _control.dispose();
    _liveSource = false;
    final s = source;
    source = null;
    unawaited(_shutSource(s));
    unawaited(detector?.dispose());
    detector = null;
    unawaited(depthEstimator?.dispose());
    depthEstimator = null;
    // SpeechService giữ isolate sherpa (~63 MB) + AudioPlayer: không đóng là
    // isolate còn sống mãi sau khi widget bị hủy.
    unawaited(speech.dispose());
    super.dispose();
  }
}
