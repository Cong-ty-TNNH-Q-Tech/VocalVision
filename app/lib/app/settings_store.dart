/// Lưu cài đặt tại chỗ (không có server, không có tài khoản).
///
/// SharedPreferences là đủ: app chỉ chạy trên một máy, dữ liệu là vài chuỗi và
/// danh sách lớp được bật. Mọi khoá đều có giá trị mặc định an toàn - thiếu key
/// thì app vẫn chạy đúng như cấu hình gốc đã kiểm chứng bằng fixture.
library;

import 'package:shared_preferences/shared_preferences.dart';

import '../engine/settings.dart';
import '../tts/hybrid_synthesizer.dart';

/// Nguồn khung hình, chọn tự động theo nền tảng nhưng cho phép ép bằng tay.
enum SourceMode { auto, camera, replay }

class SettingsStore {
  SettingsStore(this._prefs);

  final SharedPreferences _prefs;

  static const _kLanguage = 'vv.language';
  static const _kVerbosity = 'vv.verbosity';
  static const _kSensitivity = 'vv.sensitivity';
  static const _kEnabled = 'vv.enabledKeys';
  static const _kDisclaimer = 'vv.announceDisclaimer';
  static const _kMuted = 'vv.muted';
  static const _kSpeed = 'vv.speechSpeed';
  static const _kTtsEngine = 'vv.ttsEngine';
  static const _kSpatialAudio = 'vv.spatialAudio';
  static const _kVolumeShortcuts = 'vv.volumeShortcuts';
  static const _kAutoStart = 'vv.autoStart';
  static const _kStreetScene = 'vv.streetScene';
  static const _kConsent = 'vv.consentV1';
  static const _kSource = 'vv.sourceMode';
  static const _kDescribeEvery = 'vv.describeEverySec';
  static const _kVisionModel = 'vv.visionModel';
  static const _kEnabledO365 = 'vv.enabledKeys.o365';
  static const _kConfThreshold = 'vv.confThreshold';

  /// Bản 1 của lời từ chối: đổi nội dung là đổi key, người dùng phải nghe lại.
  static const consentVersion = 1;

  static Future<SettingsStore> open() async => SettingsStore(await SharedPreferences.getInstance());

  GuardSettings loadGuardSettings() {
    final isO365 = visionModel == 'o365';
    final key = isO365 ? _kEnabledO365 : _kEnabled;
    return GuardSettings(
      language: _prefs.getString(_kLanguage) ?? 'vi',
      verbosity: _prefs.getString(_kVerbosity) ?? 'standard',
      sensitivity: _prefs.getString(_kSensitivity) ?? 'medium',
      confThreshold: confThreshold,
      enabledKeys: _prefs.getStringList(key) ?? defaultEnabledKeysSnapshot(),
      announceDisclaimer: _prefs.getBool(_kDisclaimer) ?? true,
    );
  }

  Future<void> saveGuardSettings(GuardSettings s) async {
    final isO365 = visionModel == 'o365';
    final key = isO365 ? _kEnabledO365 : _kEnabled;
    await _prefs.setString(_kLanguage, s.language);
    await _prefs.setString(_kVerbosity, s.verbosity);
    await _prefs.setString(_kSensitivity, s.sensitivity);
    await setConfThreshold(s.confThreshold);
    await _prefs.setStringList(key, s.enabledKeys);
    await _prefs.setBool(_kDisclaimer, s.announceDisclaimer);
  }

  /// Ngưỡng xác suất tin cậy nhận diện YOLO (0.25 = nhạy tối đa, 0.45 = độ chính xác cao). Mặc định 0.45.
  double get confThreshold => (_prefs.getDouble(_kConfThreshold) ?? 0.45).clamp(0.15, 0.90);
  Future<void> setConfThreshold(double v) => _prefs.setDouble(_kConfThreshold, v.clamp(0.15, 0.90));

  /// Mô hình thị giác: 'o365' (Objects365 v2 - 365 lớp) hoặc 'coco' (COCO 80 lớp).
  String get visionModel => _prefs.getString(_kVisionModel) ?? 'o365';
  Future<void> setVisionModel(String m) => _prefs.setString(_kVisionModel, m);

  bool get muted => _prefs.getBool(_kMuted) ?? false;
  Future<void> setMuted(bool v) => _prefs.setBool(_kMuted, v);

  /// Tốc độ đọc: 0.85 mặc định điềm tĩnh rõ chữ, 0.50 rất chậm, 1.40 nhanh.
  double get speechSpeed => (_prefs.getDouble(_kSpeed) ?? 0.85).clamp(0.5, 1.4);
  Future<void> setSpeechSpeed(double v) => _prefs.setDouble(_kSpeed, v.clamp(0.5, 1.4));

  /// Bộ máy giọng nói ở FE (`auto` = VieNeu Neural + Hệ thống, `system`, `piper`).
  TtsEngineMode get ttsEngine => TtsEngineMode.parse(_prefs.getString(_kTtsEngine));
  Future<void> setTtsEngine(TtsEngineMode m) => _prefs.setString(_kTtsEngine, m.name);

  /// Âm thanh không gian 3D (Binaural Radar Sonar trước lời nói). Mặc định bật.
  bool get spatialAudio => _prefs.getBool(_kSpatialAudio) ?? true;
  Future<void> setSpatialAudio(bool v) => _prefs.setBool(_kSpatialAudio, v);

  /// Điều khiển nhanh bằng phím cứng Âm lượng (bấm đúp Tăng/Giảm âm lượng). Mặc định bật.
  bool get volumeShortcuts => _prefs.getBool(_kVolumeShortcuts) ?? true;
  Future<void> setVolumeShortcuts(bool v) => _prefs.setBool(_kVolumeShortcuts, v);

  /// Tự động vào thẳng màn hình Canh đường ngay khi mở app. Mặc định bật cho người khiếm thị.
  bool get autoStart => _prefs.getBool(_kAutoStart) ?? true;
  Future<void> setAutoStart(bool v) => _prefs.setBool(_kAutoStart, v);

  /// Báo đèn giao thông và vạch qua đường. Mặc định bật; tắt được nếu hay báo nhầm.
  bool get streetScene => _prefs.getBool(_kStreetScene) ?? true;
  Future<void> setStreetScene(bool v) => _prefs.setBool(_kStreetScene, v);

  bool get consented => _prefs.getBool(_kConsent) ?? false;
  Future<void> setConsented(bool v) => _prefs.setBool(_kConsent, v);

  SourceMode get sourceMode {
    final raw = _prefs.getString(_kSource);
    return SourceMode.values.firstWhere(
      (m) => m.name == raw,
      orElse: () => SourceMode.auto,
    );
  }

  Future<void> setSourceMode(SourceMode m) => _prefs.setString(_kSource, m.name);

  /// 0 = tắt. Có thể cho app tự mô tả cảnh định kỳ khi người dùng đứng yên.
  int get describeEverySec => _prefs.getInt(_kDescribeEvery) ?? 0;
  Future<void> setDescribeEverySec(int v) => _prefs.setInt(_kDescribeEvery, v);

  /// Đặt lại toàn bộ, trừ consent: người dùng đã nghe lời giới hạn thì không bắt
  /// nghe lại chỉ vì họ chỉnh sai cài đặt.
  Future<void> resetKeepingConsent() async {
    for (final k in <String>[
      _kLanguage,
      _kVerbosity,
      _kSensitivity,
      _kEnabled,
      _kDisclaimer,
      _kMuted,
      _kSpeed,
      _kTtsEngine,
      _kSpatialAudio,
      _kVolumeShortcuts,
      _kAutoStart,
      _kStreetScene,
      _kSource,
      _kDescribeEvery,
      _kVisionModel,
      _kEnabledO365,
      _kConfThreshold,
    ]) {
      await _prefs.remove(k);
    }
  }
}
