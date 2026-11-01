/** Hợp đồng dữ liệu giữa app Expo và backend FastAPI (khớp app/schemas.py). */

export type Tier = 'none' | 'info' | 'warning' | 'critical';
export type Zone = 'left' | 'center' | 'right';
export type Band = 'near' | 'mid' | 'far' | 'ignore';
export type AlertKind = 'alert' | 'clear' | 'summary' | 'disclaimer';
export type Language = 'vi' | 'en';
export type Verbosity = 'minimal' | 'standard' | 'detailed';
export type Sensitivity = 'low' | 'medium' | 'high';

export interface Alert {
  key: string;
  kind: AlertKind;
  text: string;
  tier: Tier;
  zone: Zone;
  band: Band;
  meters: number;
  risk: number;
  /** server yêu cầu chen ngang phần đọc đang dở */
  preempt: boolean;
  t_ms: number;
}

export interface TrackedObject {
  key: string;
  coco_id: number;
  class_key: string;
  name: string;
  zone: Zone;
  band: Band;
  tier: Tier;
  meters: number;
  risk: number;
  conf: number;
  closing: number | null;
  overhead: boolean;
  age_s: number;
  /** [x, y, w, h] theo tỉ lệ 0..1 của khung ảnh */
  box: [number, number, number, number] | number[];
}

export interface SessionStats {
  frames: number;
  alerts: number;
  criticals: number;
  dropped_frames: number;
  uptime_s: number;
}

export interface AnalyzeResponse {
  session_id: string;
  t_ms: number;
  alerts: Alert[];
  objects: TrackedObject[];
  heartbeat: boolean;
  muted: boolean;
  stats: SessionStats;
  debug?: {
    detect_ms: number;
    engine_ms: number;
    total_ms: number;
    frames: number;
    dropped: number;
    img_size: number[];
  } | null;
}

export interface CameraCalibration {
  hfov_deg?: number;
  pitch_deg?: number;
  height_m?: number;
  f_px?: number | null;
  aspect?: number;
}

export interface Settings {
  language: Language;
  verbosity: Verbosity;
  sensitivity: Sensitivity;
  enabled_keys: string[];
  min_interval_ms?: number;
  announce_disclaimer?: boolean;
  camera?: CameraCalibration;
}

export interface HealthResponse {
  ok: boolean;
  detector: string;
  weights: string;
  device: string;
  ready: boolean;
  avg_infer_ms: number;
  sessions: number;
  version: string;
}

export interface SessionCreated {
  session_id: string;
  device_id: string;
  settings: Settings;
  detector: string;
  min_interval_ms: number;
}

export interface CatalogClass {
  key: string;
  name: string;
  name_en: string;
  danger: number;
  group: string;
  low: boolean;
  overhead: boolean;
  default_on: boolean;
}

export interface CalibrateResponse {
  ok: boolean;
  f_px: number | null;
  found_tracks: number;
  message: string;
}

/** Cấu hình riêng của app, không gửi lên server. */
export interface AppConfig {
  serverUrl: string;
  /** giây giữa 2 lần gửi khung hình */
  capturePeriodMs: number;
  /** chiều rộng ảnh JPEG gửi đi */
  captureWidth: number;
  jpegQuality: number;
  speechRate: number;
  speechPitch: number;
  useEarcon: boolean;
  useHaptics: boolean;
  /** chèn ngang khi có cảnh báo critical */
  interruptOnCritical: boolean;
}

export const DEFAULT_APP_CONFIG: AppConfig = {
  serverUrl: 'http://192.168.1.10:8000',
  capturePeriodMs: 500,
  captureWidth: 640,
  jpegQuality: 0.45,
  speechRate: 1.0,
  speechPitch: 1.0,
  useEarcon: true,
  useHaptics: true,
  interruptOnCritical: true,
};

export type LinkState = 'idle' | 'connecting' | 'online' | 'offline' | 'error';

/** Cấu hình nghiệp vụ gửi lên server (khớp SettingsPatch), lưu ở máy để lần sau dùng lại. */
export interface ServerPrefs {
  language: Language;
  verbosity: Verbosity;
  sensitivity: Sensitivity;
  /** rỗng = dùng mặc định của server */
  enabledKeys: string[];
}

export const DEFAULT_SERVER_PREFS: ServerPrefs = {
  language: 'vi',
  verbosity: 'standard',
  sensitivity: 'medium',
  enabledKeys: [],
};

export interface GuardSnapshot {
  state: 'off' | 'running' | 'paused';
  link: LinkState;
  linkMessage: string;
  lastAlert: Alert | null;
  history: Alert[];
  objects: TrackedObject[];
  stats: SessionStats | null;
  rttMs: number;
  mutedUntilMs: number;
  speechAvailable: boolean;
}

export const EMPTY_STATS: SessionStats = {
  frames: 0,
  alerts: 0,
  criticals: 0,
  dropped_frames: 0,
  uptime_s: 0,
};
