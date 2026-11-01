/** Client HTTP nói chuyện với backend FastAPI.
 *
 *  Mọi hàm ở đây **không phụ thuộc React** để GuardController dùng được độc lập
 *  (và để test bằng fetch giả).
 */
import {
  Alert,
  AnalyzeResponse,
  CalibrateResponse,
  CameraCalibration,
  CatalogClass,
  HealthResponse,
  Language,
  Sensitivity,
  SessionCreated,
  Settings,
  Verbosity,
} from '../types';

export class ApiError extends Error {
  status: number;
  detail: string;

  constructor(status: number, message: string, detail = '') {
    super(message);
    this.name = 'ApiError';
    this.status = status;
    this.detail = detail;
  }

  /** phiên bị hết hạn ở server -> controller nên tạo phiên mới thay vì báo lỗi */
  get isStaleSession(): boolean {
    return this.status === 404;
  }
}

export interface FramePayload {
  base64: string;
  width?: number;
  height?: number;
}

const TIMEOUT_MS = 6000;

async function request<T>(url: string, init: RequestInit = {}, timeoutMs = TIMEOUT_MS): Promise<T> {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), timeoutMs);
  let res: Response;
  try {
    res = await fetch(url, { ...init, signal: ctrl.signal });
  } catch (err) {
    const aborted = (err as Error).name === 'AbortError';
    throw new ApiError(0, aborted ? 'hết thời gian chờ server' : 'không kết nối được server',
      String((err as Error).message ?? err));
  } finally {
    clearTimeout(timer);
  }

  const text = await res.text();
  if (!res.ok) {
    let detail = text.slice(0, 200);
    try {
      const parsed = JSON.parse(text);
      detail = typeof parsed.detail === 'string' ? parsed.detail : JSON.stringify(parsed.detail ?? parsed);
    } catch {
      /* giữ nguyên text */
    }
    throw new ApiError(res.status, `HTTP ${res.status}`, detail);
  }
  try {
    return JSON.parse(text) as T;
  } catch {
    throw new ApiError(res.status, 'phản hồi không phải JSON', text.slice(0, 120));
  }
}

const json = (body: unknown): RequestInit => ({
  method: 'POST',
  headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify(body),
});

export class GuardApi {
  base: string;

  constructor(baseUrl: string) {
    this.base = baseUrl.replace(/\/+$/, '');
  }

  /** Server chạy trên máy tính, điện thoại phải dùng IP LAN - kiểm tra giúp anh. */
  static normalizeBase(url: string): string {
    const cleaned = url.trim().replace(/\/+$/, '');
    if (!cleaned) return cleaned;
    if (/^https?:\/\//i.test(cleaned)) return cleaned;
    return `http://${cleaned}`;
  }

  health(): Promise<HealthResponse> {
    return request<HealthResponse>(`${this.base}/health`, { method: 'GET' }, 4000);
  }

  catalog(): Promise<{ classes: CatalogClass[]; default_enabled: string[] }> {
    return request(`${this.base}/v1/catalog`, { method: 'GET' });
  }

  createSession(args: {
    deviceId: string;
    language: Language;
    verbosity: Verbosity;
    sensitivity: Sensitivity;
    camera?: CameraCalibration;
    frameSize?: [number, number];
  }): Promise<SessionCreated> {
    return request<SessionCreated>(`${this.base}/v1/sessions`, json(args));
  }

  patchSettings(sid: string, patch: Partial<Settings>): Promise<{ settings: Settings }> {
    return request(`${this.base}/v1/sessions/${sid}/settings`, {
      method: 'PATCH',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(patch),
    });
  }

  analyze(sid: string, frame: FramePayload, opts: { describe?: boolean; debug?: boolean } = {}):
    Promise<AnalyzeResponse> {
    return request<AnalyzeResponse>(
      `${this.base}/v1/sessions/${sid}/analyze`,
      json({ image_b64: frame.base64, width: frame.width, height: frame.height,
             describe: !!opts.describe, debug: !!opts.debug }),
      TIMEOUT_MS,
    );
  }

  describe(sid: string, frame: FramePayload): Promise<AnalyzeResponse> {
    return request<AnalyzeResponse>(
      `${this.base}/v1/sessions/${sid}/describe`,
      json({ image_b64: frame.base64, width: frame.width, height: frame.height }),
    );
  }

  mute(sid: string, durationMs: number): Promise<unknown> {
    return request(`${this.base}/v1/sessions/${sid}/mute`, json({ duration_ms: durationMs }));
  }

  reset(sid: string): Promise<unknown> {
    return request(`${this.base}/v1/sessions/${sid}/reset`, json({}), 4000);
  }

  closeSession(sid: string): Promise<unknown> {
    return request(`${this.base}/v1/sessions/${sid}`, { method: 'DELETE' }, 4000);
  }

  calibrate(args: { distanceM: number; frame: FramePayload; classKey?: string; sid?: string }):
    Promise<CalibrateResponse> {
    const q = args.sid ? `?sid=${encodeURIComponent(args.sid)}` : '';
    return request<CalibrateResponse>(`${this.base}/v1/calibrate${q}`, json({
      distance_m: args.distanceM,
      image_b64: args.frame.base64,
      class_key: args.classKey ?? 'person',
    }));
  }
}

/** Dùng cho log/đọc lỗi: tóm tắt cảnh báo thành một dòng. */
export function describeAlert(a: Alert): string {
  return `[${a.kind}/${a.tier}] ${a.text}`;
}
