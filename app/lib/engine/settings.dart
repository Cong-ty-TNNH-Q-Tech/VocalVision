/// Cài đặt phiên cảnh báo + các bảng hằng số debounce/cooldown.
///
/// Port từ `session/models.py` của oracle Python (phần thuần logic).
library;

import 'class_spec.dart';
import 'geometry.dart';
import 'risk.dart';

/// Ngưỡng im lặng tối thiểu giữa hai cảnh báo không khẩn cấp (ms).
const int defaultMinIntervalMs = 1500;

/// Cooldown theo mức: nói lại cùng một vật sớm nhất sau bao lâu (ms).
const Map<Tier, int> cooldownMs = {
  Tier.info: 8000,
  Tier.warning: 5000,
  Tier.critical: 2000,
};

/// Độ chi tiết -> mức thấp nhất được bật tiếng.
const Map<String, Tier> verbosityMinTier = {
  'minimal': Tier.critical,
  'standard': Tier.warning,
  'detailed': Tier.info,
};

class GuardSettings {
  GuardSettings({
    this.language = 'vi',
    this.verbosity = 'standard',
    this.sensitivity = 'medium',
    this.confThreshold = 0.35,
    List<String>? enabledKeys,
    this.minIntervalMs = defaultMinIntervalMs,
    this.maxAlertsPerFrame = 2,
    this.announceDisclaimer = true,
    this.camera = const CameraModel(),
    Set<String>? enabledSet,
  }) : enabledKeys = enabledKeys ?? defaultEnabledKeysSnapshot(),
       enabledSet = enabledSet ?? (enabledKeys ?? defaultEnabledKeysSnapshot()).toSet();

  final String language;
  final String verbosity;
  final String sensitivity;

  /// Ngưỡng xác suất tin cậy tối thiểu của YOLO (0.25 = nhạy tối đa, 0.45 = độ chính xác cao).
  final double confThreshold;

  /// Danh sách key lớp người dùng bật (mặc định = mọi lớp đang cảnh báo).
  final List<String> enabledKeys;

  /// Bộ Set băm sẵn để tra cứu O(1) không tốn chi phí cấp phát mỗi khung hình.
  final Set<String> enabledSet;
  final int minIntervalMs;
  final int maxAlertsPerFrame;
  final bool announceDisclaimer;
  final CameraModel camera;

  Tier minTier() => verbosityMinTier[verbosity] ?? Tier.warning;

  GuardSettings copyWith({
    String? language,
    String? verbosity,
    String? sensitivity,
    double? confThreshold,
    List<String>? enabledKeys,
    Set<String>? enabledSet,
    int? minIntervalMs,
    int? maxAlertsPerFrame,
    bool? announceDisclaimer,
    CameraModel? camera,
  }) => GuardSettings(
    language: language ?? this.language,
    verbosity: verbosity ?? this.verbosity,
    sensitivity: sensitivity ?? this.sensitivity,
    confThreshold: confThreshold ?? this.confThreshold,
    enabledKeys: enabledKeys ?? this.enabledKeys,
    enabledSet: enabledSet ?? (enabledKeys != null ? enabledKeys.toSet() : this.enabledSet),
    minIntervalMs: minIntervalMs ?? this.minIntervalMs,
    maxAlertsPerFrame: maxAlertsPerFrame ?? this.maxAlertsPerFrame,
    announceDisclaimer: announceDisclaimer ?? this.announceDisclaimer,
    camera: camera ?? this.camera,
  );
}

/// Mặc định lấy từ registry - cùng nguồn với Python `default_enabled_keys()`.
List<String> defaultEnabledKeysSnapshot() => [
  for (final s in enabledSpecs()) s.key,
];
