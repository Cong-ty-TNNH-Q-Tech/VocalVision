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
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart' show debugPrint, kIsWeb, visibleForTesting;
import 'package:flutter/services.dart' show HapticFeedback;

import '../engine/geometry.dart';
import '../engine/risk.dart';
import 'hybrid_synthesizer.dart';
import 'speech_worker.dart';
import 'tts_assets.dart';
import 'vieneu_composer.dart';
import 'wav.dart';
import 'web_voice_bridge.dart';

/// Một câu cần đọc.
class Utterance {
  const Utterance(
    this.text, {
    this.preempt = false,
    this.tag = '',
    this.zone,
    this.tier = Tier.none,
    this.meters = 2.0,
  });

  final String text;

  /// true -> dừng lời đang đọc và đặt câu này lên đầu hàng.
  final bool preempt;

  /// Nhãn debug: alert / clear / summary / disclaimer / test.
  final String tag;

  /// Hướng không gian 3D (Trái / Giữa / Phải) để tạo tín hiệu Radar Sonar +
  /// định vị âm thanh vòm Binaural trước lời nói.
  final Zone? zone;

  /// Mức độ nguy hiểm để chọn nhịp Sonar (Critical: 2 nhịp gấp, Warning: 1 nhịp).
  final Tier tier;

  /// Khoảng cách ước lượng (m) để điều chỉnh cường độ âm báo Sonar.
  final double meters;

  @override
  String toString() => '${preempt ? "!" : ""}[$tag] $text';
}

/// Trạng thái bộ máy giọng nói, để UI báo đúng mức.
enum SpeechPhase { off, staging, loading, ready, broken }

/// Loa trừu tượng: `SpeechService` chỉ biết "phát", "cắt", "đóng".
///
/// Tầng đặt lịch lời nói (chen ngang, Im lặng, đếm câu hỏng) mới là phần nguy
/// hiểm và phải test được trên máy không có plugin audio, nên `AudioPlayer` thật
/// nằm sau interface này chứ không nằm trong `SpeechService`.
abstract interface class AudioOut {
  /// Phát hết [wav]; future hoàn tất khi nghe xong hoặc khi driver báo lỗi.
  Future<void> play(Uint8List wav, double seconds);

  /// Cắt lời đang đọc. Không được ném lỗi khi máy không có loa.
  Future<void> stop();

  Future<void> dispose();
}

/// Bản thật, dùng `audioplayers` - đường đi trên điện thoại và Windows.
class PlayerAudioOut implements AudioOut {
  final AudioPlayer _player = AudioPlayer();
  bool _configured = false;
  Completer<void>? _done;
  StreamSubscription<void>? _subComplete;
  StreamSubscription<PlayerState>? _subState;
  bool _disposed = false;
  int _playSeq = 0;
  int _activePlaySeq = 0;
  Future<void>? _pendingStop;

  static final _audioContext = AudioContext(
    android: const AudioContextAndroid(
      stayAwake: true,
      contentType: AndroidContentType.speech,
      usageType: AndroidUsageType.media,
      audioFocus: AndroidAudioFocus.gainTransient,
    ),
    iOS: AudioContextIOS(
      category: AVAudioSessionCategory.playback,
      options: const {
        AVAudioSessionOptions.duckOthers,
        AVAudioSessionOptions.defaultToSpeaker,
      },
    ),
  );

  void _ensureConfigured() {
    if (_configured) return;
    _configured = true;
    _player.setReleaseMode(ReleaseMode.stop);
    try {
      _player.setVolume(1.0);
      if (!kIsWeb) {
        AudioPlayer.global.setAudioContext(_audioContext);
        _player.setAudioContext(_audioContext);
      }
    } catch (_) {
      // Bỏ qua trên các nền tảng không hỗ trợ AudioContext (Windows/Linux/Web)
    }
    // Đăng ký stream sự kiện một lần duy nhất, tránh huỷ và đăng ký lại
    // qua MethodChannel JNI liên tục ở mỗi câu cảnh báo.
    _subComplete = _player.onPlayerComplete.listen((_) {
      final d = _done;
      if (d != null && !d.isCompleted && _activePlaySeq == _playSeq) {
        d.complete();
      }
    });
  }

  @override
  Future<void> play(Uint8List wav, double seconds) async {
    if (_disposed) return;
    final pendingStop = _pendingStop;
    if (pendingStop != null) {
      try {
        await pendingStop;
      } catch (_) {}
    }
    if (_disposed) return;
    _ensureConfigured();
    final seq = ++_playSeq;
    _activePlaySeq = seq;
    final done = Completer<void>();
    _done = done;
    try {
      await _player.play(BytesSource(wav, mimeType: 'audio/wav'));
      if (seq != _playSeq) return;
      // Tối ưu hóa độ trễ: dùng completer khi phát xong; nếu driver trễ khởi động
      // cho phép biên độ an toàn (+2500ms) để không bị ngắt cụt câu trên thiết bị thật.
      final maxWaitMs = math.max(800, (seconds * 1000).round() + 2500);
      await Future.any<void>([
        done.future,
        Future<void>.delayed(Duration(milliseconds: maxWaitMs)),
      ]);
    } finally {
      if (identical(_done, done)) _done = null;
    }
  }

  @override
  Future<void> stop() async {
    _playSeq++;
    final d = _done;
    if (d != null && !d.isCompleted) d.complete();
    final stopFuture = _player.stop();
    _pendingStop = stopFuture;
    try {
      await stopFuture;
    } finally {
      if (identical(_pendingStop, stopFuture)) _pendingStop = null;
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _subComplete?.cancel();
    _subComplete = null;
    await _subState?.cancel();
    _subState = null;
    await _player.dispose();
  }
}

/// Loa trình duyệt dùng Web Audio API / Blob URL thay cho URI %encoded của `audioplayers_web`.
class WebAudioOut implements AudioOut {
  @override
  Future<void> play(Uint8List wav, double seconds) async {
    await playWebWav(wav, seconds);
  }

  @override
  Future<void> stop() => stopWebAudio();

  @override
  Future<void> dispose() => stopWebAudio();
}

/// Bộ tổng hợp dự phòng thuần Dart (dùng kho giọng VieNeu) trong trường hợp hiếm
/// hoi FFI `sherpa-onnx` không nạp được trên một số máy ảo lạ: giúp ứng dụng
/// VẪN khởi động `ready` và đọc đầy đủ toàn bộ câu cảnh báo bằng giọng VieNeu.
@visibleForTesting
class PureVieNeuFallback implements SpeechSynthesizer {
  PureVieNeuFallback(this._vieneu);

  final VieNeuComposer _vieneu;
  bool _closed = false;

  @override
  int get sampleRate => _vieneu.sampleRate;

  @override
  bool get healthy => !_closed;

  @override
  Future<SynthesizedAudio> synthesize(String text, {double speed = 1.0}) async {
    final direct = await _vieneu.synthesize(text, speed: speed);
    if (direct != null) return direct;
    // Ném lỗi khi câu ngoài từ điển để tầng gọi biết câu không nói được,
    // ghi nhận dropped và rung cảnh báo thay vì đọc sai câu mặc định nguy hiểm.
    throw StateError('VieNeu không tổng hợp được câu ngoài từ điển: $text');
  }

  @override
  void cancelPending() {}

  @override
  Future<void> dispose() async {
    _closed = true;
  }
}

class SpeechService {
  SpeechService({
    AudioOut? out,
    double speed = 1.0,
    this.spatialAudio = true,
    this.threads = 2,
    this.synthTimeout = const Duration(seconds: 8),
  })  : _speed = speed,
        _out = out ?? (kIsWeb ? WebAudioOut() : PlayerAudioOut());

  double _speed;

  /// Tốc độ đọc (0.85 = điềm tĩnh rõ chữ, 0.55 = rất chậm, 1.10 = nhanh).
  double get speed => _speed;
  set speed(double value) {
    _speed = value;
    final w = _worker;
    if (w is HybridSpeechSynthesizer) {
      unawaited(w.vieneu?.prewarmCoreAlertsAsync(speed: value));
    }
  }

  /// Bật/tắt Âm thanh không gian 3D (Binaural Radar Sonar + định vị hướng Trái/Giữa/Phải).
  bool spatialAudio;

  final int threads;

  TtsEngineMode _engineMode = TtsEngineMode.auto;
  String _language = 'vi';

  TtsEngineMode get engineMode => _engineMode;
  set engineMode(TtsEngineMode value) {
    _engineMode = value;
    final w = _worker;
    if (w is HybridSpeechSynthesizer) {
      w.mode = value;
    }
  }

  String get language => _language;
  set language(String value) {
    _language = value;
    final w = _worker;
    if (w is HybridSpeechSynthesizer) {
      w.language = value;
    }
  }

  /// Số câu tối đa chờ trong hàng. Engine đã giới hạn ngân sách lời nói, nên
  /// hàng dài nghĩa là bất thường -> bỏ bớt để lời không dồn thành cục.
  static const int maxQueue = 4;

  /// Hàng đợi cho lời *hướng dẫn* (consent, trợ giúp): người dùng chưa bật ca
  /// trực thì chưa có gì khẩn cấp, được phép xếp dài để KHÔNG bị cắt câu.
  static const int maxBacklog = 12;

  /// Trần thời gian chờ một câu tổng hợp xong. Isolate có thể chết âm thầm mà
  /// không báo lỗi; không có trần này thì `_pumping` kẹt `true` vĩnh viễn và app
  /// câm. Rút ngắn trong test để không phải chờ 8 giây thật.
  final Duration synthTimeout;

  final AudioOut _out;
  final List<Utterance> _queue = [];

  SpeechSynthesizer? _worker;
  SpeechPhase _phase = SpeechPhase.off;
  String? _error;
  bool _pumping = false;
  bool _muted = false;

  /// Tăng mỗi lần chen ngang/dừng để các lần tổng hợp dở dang bị vô hiệu.
  int _generation = 0;

  /// Được complete khi lời đang đọc bị cắt, để `_play` về ngay thay vì chờ hết
  /// thời lượng (hoặc chờ bảo hiểm quá giờ 3 s).
  Completer<void>? _interrupt;

  /// Câu cảnh báo đang được tổng hợp hoặc đang phát ra loa. Dùng để chặn một
  /// câu CRITICAL trùng hệt nội dung tự cắt ngang chính nó giữa chừng.
  String? _activeText;
  Tier? _activeTier;
  String? _activeTag;
  Utterance? _activeSynthUtterance;

  SpeechPhase get phase => _phase;
  String? get error => _error;
  bool get speaking => _pumping;
  int get backlog => _queue.length;
  String? get activeTag => _activeTag;
  Tier? get activeTier => _activeTier;
  String? get activeText => _activeText;

  int get cacheHits =>
      _worker is HybridSpeechSynthesizer ? (_worker as HybridSpeechSynthesizer).cacheHits : 0;

  String get lastBackendUsed =>
      _worker is HybridSpeechSynthesizer ? (_worker as HybridSpeechSynthesizer).lastBackendUsed : 'vits';

  /// Đo hiệu năng thật, hiển thị ở màn hình kiểm tra.
  int lastSynthMs = 0;
  double lastSeconds = 0;
  int spokenCount = 0;

  /// Câu bị bỏ vì hàng đầy / giọng chưa sẵn sàng. Phải đếm để controller còn
  /// rung thay lời, chứ im lặng với người mù là "không có gì" - tức là sai.
  int droppedCount = 0;

  /// Số lần loa/synthesize hỏng liên tiếp - vượt ngưỡng thì coi như mất giọng.
  int _voiceFailures = 0;

  bool get muted => _muted;

  /// Tắt tiếng ngay: dừng loa và bỏ hết hàng đợi.
  void setMuted(bool value) {
    _muted = value;
    if (value) {
      // PHẢI tăng generation: nếu không, `_pump` đang chờ tổng hợp sẽ coi câu
      // cũ vẫn còn hiệu lực, gọi removeAt(0) trên hàng đợi đã rỗng (RangeError)
      // và đọc trọn câu đó dù người dùng đã bấm Im lặng.
      _generation++;
      _queue.clear();
      _worker?.cancelPending();
      unawaited(_interruptPlayback());
    }
  }

  /// Copy asset + nạp model. Chậm (63 MB lần đầu, ~2 s khởi tạo sherpa) nên chỉ
  /// chạy lúc mở app, tuyệt đối không chạy lúc đang cảnh báo.
  ///
  /// Lần gọi thứ hai khi lần thứ nhất còn đang chạy phải CHỜ đúng lần đó, không
  /// được "return ngay" rồi để caller tưởng giọng đã sẵn sàng.
  bool _disposed = false;
  bool get isDisposed => _disposed;

  Future<void> boot({void Function(int done, int total)? onStageProgress}) {
    if (_disposed) return Future<void>.error(StateError('SpeechService đã bị dispose'));
    final inflight = _bootInFlight;
    if (inflight != null) return inflight;
    if (_phase == SpeechPhase.ready) return Future<void>.value();
    final f = _stageAndLoad(onStageProgress);
    _bootInFlight = f;
    return f.whenComplete(() => _bootInFlight = null);
  }

  Future<void>? _bootInFlight;

  Future<void> _stageAndLoad(void Function(int done, int total)? onStageProgress) async {
    if (_disposed) return;
    _phase = SpeechPhase.staging;
    _error = null;
    try {
      // 1. Nạp trước bộ ghép giọng tự nhiên VieNeu-TTS đóng gói sẵn trong asset (~2.5 MB)
      final vieneu = await VieNeuComposer.loadFromAssets();
      if (_disposed) return;
      if (vieneu != null) {
        unawaited(vieneu.prewarmCoreAlertsAsync(speed: speed));
      }

      // 2. Nạp thêm bộ tổng hợp VITS (sherpa-onnx) làm tầng dự phòng ngoại tuyến.
      //    Nếu máy ảo thiếu/lỗi thư viện native C-API của sherpa nhưng đã có
      //    VieNeu-TTS + Android System TTS thì KHÔNG làm sập app, vẫn vào trạng
      //    thái `ready` để đọc cảnh báo bằng VieNeu Neural!
      SpeechSynthesizer fallback;
      try {
        final paths = await stageTtsAssets(onProgress: onStageProgress);
        if (_disposed) return;
        _phase = SpeechPhase.loading;
        fallback = await SpeechWorker.start(paths, threads: threads);
      } catch (e) {
        if (_disposed) return;
        if (vieneu == null) rethrow;
        debugPrint('sherpa-onnx fallback không khởi tạo được, dùng thuần VieNeu + System TTS: $e');
        fallback = PureVieNeuFallback(vieneu);
      }

      if (_disposed) {
        await fallback.dispose();
        return;
      }

      if (vieneu != null) {
        vieneu.prewarmCoreAlerts(speed: speed);
      }

      final newWorker = HybridSpeechSynthesizer(
        fallback: fallback,
        vieneu: vieneu,
        mode: _engineMode,
        language: _language,
      );
      unawaited(newWorker.prewarmObjects365Async(speed: speed));

      // Giải phóng worker cũ trước khi gán mới để tránh rò rỉ isolate sherpa 63 MB
      final oldWorker = _worker;
      _worker = newWorker;
      await oldWorker?.dispose();

      if (_disposed) {
        _worker = null;
        await newWorker.dispose();
        return;
      }

      _phase = SpeechPhase.ready;
    } catch (e) {
      if (_disposed) return;
      _phase = SpeechPhase.broken;
      _error = '$e';
      rethrow;
    }
  }

  /// Nạp sẵn bộ tổng hợp (test, và mọi kịch bản chạy không có FFI).
  void attachSynthesizer(SpeechSynthesizer synthesizer) {
    if (_disposed) {
      unawaited(synthesizer.dispose());
      return;
    }
    final old = _worker;
    _worker = synthesizer;
    if (old != null && !identical(old, synthesizer)) {
      unawaited(old.dispose());
    }
    _phase = SpeechPhase.ready;
  }

  /// Đưa một câu vào hàng. Trả về `false` nếu câu bị bỏ (tắt tiếng, hàng đầy,
  /// chưa có giọng) - caller dùng để đếm số cảnh báo bị rơi.
  ///
  /// `backlog: true` dành cho lời hướng dẫn dài (consent/trợ giúp): nếu không,
  /// vòng lặp nạp 6 câu một lúc sẽ chạm `maxQueue` và **mất 2 câu cuối mà không
  /// ai báo** - đúng phần "app không gửi dữ liệu đi đâu" và "bấm nút để bắt đầu".
  bool enqueue(Utterance u, {bool backlog = false}) {
    if (_muted || u.text.trim().isEmpty) {
      if (!_muted) droppedCount++;
      return false;
    }
    if (_phase != SpeechPhase.ready) {
      droppedCount++;
      return false;
    }
    final activeCritical = _pumping && _activeTier == Tier.critical;
    if (u.preempt && (!activeCritical || u.tier == Tier.critical)) {
      // Nếu đây là cảnh báo vật cản (`tag == 'alert'`) trùng hệt câu đang đọc
      // hoặc đã đầu hàng đợi, KHÔNG được tự cắt ngang chính mình giữa chừng (ví dụ
      // cooldown 2 s nổ khi câu đọc chậm dài 2,5 s chưa kịp dứt lời -> lặp lắp bắp
      // "Dừng lại. Xe... Dừng lại. Xe...").
      if (u.tag == 'alert' &&
          _pumping &&
          (_activeText == u.text || _queue.any((x) => x.text == u.text))) {
        return false;
      }
      _generation++;
      // Hủy luôn phần đang tổng hợp dở: nếu không, câu CRITICAL vừa được ưu tiên
      // vẫn phải chờ trọn lượt của câu đã bị tuyên bố vô hiệu (+150-800 ms), mà
      // một giây với người đang đi là một giây không kịp phản ứng.
      _worker?.cancelPending();
      _queue.removeWhere((x) => !x.preempt);
      _queue.insert(0, u);
      unawaited(_interruptPlayback());
    } else if (_queue.length >= (backlog ? maxBacklog : maxQueue)) {
      droppedCount++;
      return false;
    } else {
      _queue.add(u);
    }
    unawaited(_pump());
    return true;
  }

  /// Đặt một cảnh báo khẩn cấp làm câu kế tiếp duy nhất khi loa đang đọc dở
  /// một cảnh báo khác, thay vì cắt ngang câu đang đọc hoặc dồn hàng đợi câu cũ.
  bool enqueueOrReplacePendingAlert(Utterance u) {
    if (_muted || u.text.trim().isEmpty) {
      if (!_muted) droppedCount++;
      return false;
    }
    if (_phase != SpeechPhase.ready) {
      droppedCount++;
      return false;
    }
    if (_pumping && _activeText == u.text) {
      return false;
    }
    if (_queue.any((x) => x.text == u.text)) {
      return false;
    }
    final isSynthHead =
        _pumping && _queue.isNotEmpty && identical(_queue.first, _activeSynthUtterance);
    final startIdx = isSynthHead ? 1 : 0;
    for (var i = _queue.length - 1; i >= startIdx; i--) {
      final tag = _queue[i].tag;
      if (tag == 'alert' || tag == 'depth' || tag == 'street') {
        _queue.removeAt(i);
      }
    }
    if (_queue.length >= maxQueue) {
      droppedCount++;
      return false;
    }
    _queue.insert(
      startIdx,
      Utterance(
        u.text,
        preempt: false,
        tag: u.tag,
        zone: u.zone,
        tier: u.tier,
        meters: u.meters,
      ),
    );
    unawaited(_pump());
    return true;
  }

  /// Xóa sạch hàng đợi đang chờ để câu khẩn cấp mới được phát ngay lập tức.
  void clearQueue() {
    _queue.clear();
  }

  /// Dừng ngay và xóa hàng - nút "im lặng", lúc dừng ca trực, lúc thoát app.
  Future<void> silence() async {
    _generation++;
    _queue.clear();
    _worker?.cancelPending();
    await _interruptPlayback();
  }

  /// Nói ngay một câu thăm dò (màn hình kiểm tra, hướng dẫn bằng lời). Trả về
  /// `false` khi câu không vào được hàng (muted/hỏng giọng) để caller còn rung.
  bool announce(String text) => enqueue(Utterance(text, preempt: true, tag: 'test'));

  /// Phát thử chuỗi cảnh báo Âm thanh không gian 3D (Trái -> Giữa -> Phải) để
  /// người dùng cảm nhận rõ hiệu ứng Sonar + định vị hướng tai nghe.
  void announceSpatialPreview() {
    enqueue(
      const Utterance(
        'Cẩn thận. Xe đạp bên trái, cách hai bước.',
        preempt: true,
        tag: 'spatial_demo',
        zone: Zone.left,
        tier: Tier.warning,
        meters: 1.6,
      ),
      backlog: true,
    );
    enqueue(
      const Utterance(
        'Dừng lại. Xe máy đang tới rất nhanh.',
        tag: 'spatial_demo',
        zone: Zone.center,
        tier: Tier.critical,
        meters: 1.0,
      ),
      backlog: true,
    );
    enqueue(
      const Utterance(
        'Cẩn thận. Người bên phải, cách hai bước.',
        tag: 'spatial_demo',
        zone: Zone.right,
        tier: Tier.warning,
        meters: 1.6,
      ),
      backlog: true,
    );
  }

  Future<void> _pump() async {
    if (_pumping) return;
    _pumping = true;
    try {
      while (_queue.isNotEmpty) {
        if (_muted || _phase == SpeechPhase.broken) break;
        final generation = _generation;
        final u = _queue.first;
        _activeText = u.text;
        _activeTier = u.tier;
        _activeTag = u.tag;
        _activeSynthUtterance = u;
        final worker = _worker;
        if (worker == null) break;
        if (!worker.healthy) {
          // Bộ máy đã chết hẳn (isolate sập, hoặc đã dispose): nói ra cũng không
          // được, nên chuyển sang broken NGAY và rung, thay vì nạp tiếp câu cho
          // một cái máy không bao giờ trả lời rồi chờ hết trần thời gian từng câu.
          _phase = SpeechPhase.broken;
          _error = 'bộ máy giọng nói đã tắt';
          unawaited(HapticFeedback.heavyImpact());
          break;
        }
        SynthesizedAudio audio;
        try {
          // Có giới hạn thời gian: isolate có thể chết âm thầm (sherpa chạm chỗ
          // bộ nhớ hỏng), và `completer` sẽ không bao giờ complete. Không timeout
          // thì `_pumping` kẹt true vĩnh viễn -> hàng đợi lời đóng băng, app câm.
          audio = await worker
              .synthesize(u.text, speed: speed)
              .timeout(synthTimeout);
        } catch (e) {
          if (identical(_activeSynthUtterance, u)) _activeSynthUtterance = null;
          _queue.remove(u);
          // câu bị hủy do chen ngang hoặc do bấm Im lặng: bỏ qua im lặng, chưa
          // phải lỗi hệ thống. So bằng KIỂU ngoại lệ chứ không bằng chuỗi: dựa
          // vào `'$e'.contains('hủy')` thì sửa một dấu câu cũng biến mỗi lần cancel
          // thành một "lỗi loa", đủ 3 lần là app tự báo mất giọng giữa ca.
          if (e is UtteranceCancelled) continue;
          if (kIsWeb) {
            final webLang = _language.startsWith('en') ? 'en-US' : 'vi-VN';
            final spokenWeb = await speakWebText(u.text, speed: speed, lang: webLang);
            if (spokenWeb && generation == _generation) {
              _voiceFailures = 0;
              spokenCount++;
              continue;
            }
          }
          if (!worker.healthy) {
            _phase = SpeechPhase.broken;
            _error = '$e';
            unawaited(HapticFeedback.heavyImpact());
            break;
          }
          _error = '$e';
          if (++_voiceFailures >= 3) {
            _phase = SpeechPhase.broken;
            // không còn cách nào *nói* rằng mình đã mất giọng, nên phải rung
            unawaited(HapticFeedback.heavyImpact());
            break;
          }
          continue;
        }
        if (generation != _generation) {
          // có CRITICAL chen ngang lúc đang tổng hợp: câu này hết chỗ trong hàng
          if (identical(_activeSynthUtterance, u)) _activeSynthUtterance = null;
          _queue.remove(u);
          continue;
        }
        if (identical(_activeSynthUtterance, u)) _activeSynthUtterance = null;
        _queue.remove(u);
        _voiceFailures = 0;
        lastSynthMs = audio.synthMs;

        var wavToPlay = audio.wav;
        var secsToPlay = audio.seconds;
        if (spatialAudio && u.zone != null && audio.wav.length > 44) {
          final spatial = applySpatialRadarCue(
            audio.wav,
            zone: u.zone!,
            tier: u.tier,
            meters: u.meters,
          );
          if (spatial.seconds > 0) {
            wavToPlay = spatial.wav;
            secsToPlay = spatial.seconds;
          }
        }

        lastSeconds = secsToPlay;
        spokenCount++;
        await _play(wavToPlay, secsToPlay);
        if (_queue.isNotEmpty && generation == _generation) {
          // Nghỉ 35ms giữa 2 câu liên tiếp để AudioTrack / AudioFlinger của Android
          // xả hết ring-buffer, triệt tiêu tiếng click/pop phần cứng giữa 2 file WAV.
          await Future<void>.delayed(const Duration(milliseconds: 35));
        }
      }
    } finally {
      _activeText = null;
      _activeTier = null;
      _activeTag = null;
      _activeSynthUtterance = null;
      _pumping = false;
    }
  }

  Future<void> _interruptPlayback() async {
    final pending = _interrupt;
    _interrupt = null;
    if (pending != null && !pending.isCompleted) pending.complete();
    try {
      await _out.stop();
    } catch (_) {
      // máy không có loa / driver chết: không được làm sập app
    }
  }

  /// Phát trọn câu, nhưng có thể bị cắt giữa chừng bởi `_interruptPlayback`.
  /// Thời lượng dự phòng đã nằm trong [AudioOut.play]; ở đây chỉ races với lệnh
  /// cắt để CRITICAL chen ngang là im lời cũ ngay lập tức.
  Future<void> _play(Uint8List bytes, double seconds) async {
    final interrupt = Completer<void>();
    _interrupt = interrupt;
    try {
      final playing = _out.play(bytes, seconds);
      // Lỗi đến MUỘN (sau khi câu đã bị cắt) vẫn phải được ghi lại: Future.any đã
      // complete nên nhánh catch dưới đây không chạy nữa, nếu không chặn sẵn thì
      // hỏng hóc của driver biến mất không dấu vết.
      unawaited(
        playing.catchError((Object e) {
          _error = 'không phát được: $e';
          debugPrint('loa báo lỗi muộn: $e');
        }),
      );
      final winner = await Future.any<String>([
        playing.then((_) => 'done'),
        interrupt.future.then((_) => 'cut'),
      ]);
      // Chỉ được coi là "còn nói được" khi phát XONG. Bị cắt giữa câu không phải
      // bằng chứng loa tốt - nếu xóa bộ đếm hỏng ở cả hai nhánh thì một driver hỏng
      // đúng kiểu "chết khi đang phát" sẽ không bao giờ đưa app sang `broken`, và
      // người mù hiểu im lặng là "đường thoáng".
      if (winner == 'done') _voiceFailures = 0;
    } catch (e) {
      _error = 'không phát được: $e';
      // Loa chết thì app câm vĩnh viễn mà người dùng không hề biết. Đếm lần hỏng,
      // đủ 3 câu liên tiếp là chuyển sang `broken` để UI + chế độ tự kiểm báo.
      if (++_voiceFailures >= 3) {
        _phase = SpeechPhase.broken;
        unawaited(HapticFeedback.heavyImpact());
      }
    } finally {
      if (identical(_interrupt, interrupt)) _interrupt = null;
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _queue.clear();
    await _interruptPlayback();
    final worker = _worker;
    _worker = null;
    await worker?.dispose();
    await _out.dispose();
    _phase = SpeechPhase.off;
  }
}
