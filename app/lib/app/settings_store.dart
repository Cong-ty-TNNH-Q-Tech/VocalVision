/// Lưu cài đặt tại chỗ (không có server, không có tài khoản).
///
/// SharedPreferences là đủ: app chỉ chạy trên một máy, dữ liệu là vài chuỗi và
/// danh sách lớp được bật. Mọi khoá đều có giá trị mặc định an toàn - thiếu key
/// thì app vẫn chạy đúng như cấu hình gốc đã kiểm chứng bằng fixture.
library;

import 'package:flutter/material.dart' show ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';

import '../engine/settings.dart';
import '../tts/hybrid_synthesizer.dart';
import '../vision/low_light.dart';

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
  static const _kEnabledVn = 'vv.enabledKeys.vn';
  static const _kDepthAssist = 'vv.depthAssist';
  static const _kConfThreshold = 'vv.confThreshold';
  static const _kAutoPocketMode = 'vv.autoPocketMode';
  static const _kTorchMode = 'vv.torchMode';
  static const _kThemeMode = 'vv.themeMode';

  /// Bản 1 của lời từ chối: đổi nội dung là đổi key, người dùng phải nghe lại.
  static const consentVersion = 1;

  static Future<SettingsStore> open() async => SettingsStore(await SharedPreferences.getInstance());

  String _enabledPrefKey(String model) => switch (model) {
    'o365' => _kEnabledO365,
    'vn' => _kEnabledVn,
    _ => _kEnabled,
  };

  GuardSettings loadGuardSettings() {
    final key = _enabledPrefKey(visionModel);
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
    final key = _enabledPrefKey(visionModel);
    await _prefs.setString(_kLanguage, s.language);
    await _prefs.setString(_kVerbosity, s.verbosity);
    await _prefs.setString(_kSensitivity, s.sensitivity);
    await setConfThreshold(s.confThreshold);
    await _prefs.setStringList(key, s.enabledKeys);
    await _prefs.setBool(_kDisclaimer, s.announceDisclaimer);
  }

  /// Ngưỡng xác suất tin cậy nhận diện YOLO (0.25 = nhạy tối đa, 0.35 = cân bằng YOLO26, 0.45 = lọc chặt). Mặc định 0.35.
  double get confThreshold => (_prefs.getDouble(_kConfThreshold) ?? 0.35).clamp(0.15, 0.90);
  Future<void> setConfThreshold(double v) => _prefs.setDouble(_kConfThreshold, v.clamp(0.15, 0.90));

  /// Mô hình thị giác: 'coco' (YOLO26m COCO 80 lớp), 'o365' (YOLO26s 365 lớp), hoặc 'vn' (YOLO26m-VN 86 lớp).
  String get visionModel => _prefs.getString(_kVisionModel) ?? 'coco';
  Future<void> setVisionModel(String m) => _prefs.setString(_kVisionModel, m);

  /// Kết hợp Depth Anything V2 Small ONNX để đo khoảng cách & phát hiện vật cản lạ.
  /// Mặc định tắt để tối ưu RAM/FPS trên điện thoại tầm trung (nạp lười khi người dùng bật).
  bool get depthAssist => _prefs.getBool(_kDepthAssist) ?? false;
  Future<void> setDepthAssist(bool v) => _prefs.setBool(_kDepthAssist, v);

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

  /// Tự động phủ màn hình đen tiết kiệm pin sau 20 giây khi đang quét.
  bool get autoPocketMode => _prefs.getBool(_kAutoPocketMode) ?? false;
  Future<void> setAutoPocketMode(bool v) => _prefs.setBool(_kAutoPocketMode, v);

  /// Chế độ đèn Flash trợ sáng ban đêm (`auto` / `on` / `off`). Mặc định tự động.
  TorchMode get torchMode => TorchMode.parse(_prefs.getString(_kTorchMode));
  Future<void> setTorchMode(TorchMode m) => _prefs.setString(_kTorchMode, m.name);

  /// Giao diện hiển thị: Theo hệ thống (`system`), Sáng (`light`), hoặc Tối (`dark`).
  ThemeMode get themeMode => switch (_prefs.getString(_kThemeMode)) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };
  Future<void> setThemeMode(ThemeMode mode) => _prefs.setString(_kThemeMode, mode.name);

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
      _kEnabledVn,
      _kDepthAssist,
      _kConfThreshold,
      _kAutoPocketMode,
      _kTorchMode,
      _kThemeMode,
    ]) {
      await _prefs.remove(k);
    }
  }
}
