/** Vòng lặp bảo vệ: chụp -> gửi -> nhận cảnh báo -> phát âm/rung.
 *
 *  Đặt ở tầng này (không nằm trong React) để:
 *   - nhịp thời gian không bị render của UI làm lệch,
 *   - test được bằng cách bơm ``getFrame`` giả,
 *   - một phiên bản dùng chung cho cả màn hình Guard lẫn script demo.
 *
 *  Bất biến an toàn:
 *   1. Không bao giờ gửi hai khung hình cùng lúc - khung mới luôn được ưu tiên,
 *      khung thừa bị bỏ (đếm dropped) thay vì xếp hàng.
 *   2. Mất kết nối **phải được nói ra**. Im lặng vì server chết nguy hiểm hơn
 *      một cảnh báo sai.
 *   3. Mọi hàm phát âm thanh đều không được làm chết vòng lặp (bọc try).
 */
import { ApiError, FramePayload, GuardApi } from '../services/api';
import { earcons } from '../services/earcon';
import { buzz } from '../services/haptics';
import { voice } from '../services/speech';
import {
  Alert,
  AppConfig,
  EMPTY_STATS,
  GuardSnapshot,
  LinkState,
  SessionStats,
} from '../types';

export type FrameGetter = () => Promise<FramePayload | null>;

export interface ServerSettings {
  language: 'vi' | 'en';
  verbosity: 'minimal' | 'standard' | 'detailed';
  sensitivity: 'low' | 'medium' | 'high';
  enabledKeys?: string[];
}

const HISTORY_MAX = 6;
const MAX_LINK_FAILS = 3;
const BACKOFF_STEPS = [1000, 2000, 4000, 8000];

const delay = (ms: number) => new Promise<void>(r => setTimeout(r, ms));

export class GuardController {
  private api: GuardApi;
  private listeners = new Set<(s: GuardSnapshot) => void>();
  private running = false;
  private inFlight = false;
  private fails = 0;
  private sessionId: string | null = null;
  private deviceId = 'unknown';
  private getFrame: FrameGetter = async () => null;
  private serverSettings: ServerSettings = { language: 'vi', verbosity: 'standard', sensitivity: 'medium' };
  private mutedUntil = 0;
  private lastAnnounce = 0;

  snapshot: GuardSnapshot = {
    state: 'off',
    link: 'idle',
    linkMessage: 'Chưa kết nối',
    lastAlert: null,
    history: [],
    objects: [],
    stats: null,
    rttMs: 0,
    mutedUntilMs: 0,
    speechAvailable: true,
  };

  constructor(public config: AppConfig) {
    this.api = new GuardApi(GuardApi.normalizeBase(config.serverUrl));
  }

  // ------------------------------------------------------------------ glue
  subscribe(fn: (s: GuardSnapshot) => void): () => void {
    this.listeners.add(fn);
    fn(this.snapshot);
    return () => this.listeners.delete(fn);
  }

  private publish(patch: Partial<GuardSnapshot>): void {
    this.snapshot = { ...this.snapshot, ...patch };
    for (const fn of this.listeners) fn(this.snapshot);
  }

  attach(getFrame: FrameGetter): void {
    this.getFrame = getFrame;
  }

  setConfig(patch: Partial<AppConfig>): void {
    const urlChanged = patch.serverUrl !== undefined && patch.serverUrl !== this.config.serverUrl;
    this.config = { ...this.config, ...patch };
    if (urlChanged) {
      this.api = new GuardApi(GuardApi.normalizeBase(this.config.serverUrl));
      this.sessionId = null;
    }
    voice.configure({
      language: this.serverSettings.language,
      rate: this.config.speechRate,
      pitch: this.config.speechPitch,
    });
    earcons.configure(this.config.useEarcon);
    buzz.configure(this.config.useHaptics);
    this.publish({});
  }

  setServerSettings(s: ServerSettings): void {
    this.serverSettings = { ...this.serverSettings, ...s };
    voice.configure({ language: this.serverSettings.language });
    if (this.sessionId) {
      this.api.patchSettings(this.sessionId, {
        language: s.language, verbosity: s.verbosity, sensitivity: s.sensitivity,
        enabled_keys: s.enabledKeys,
      }).catch(() => { /* phiên có thể đã hết hạn - lần nối lại sẽ mang cấu hình mới */ });
    }
  }

  get sessionActive(): boolean {
    return !!this.sessionId;
  }

  // ------------------------------------------------------------------ lifecycle
  async start(deviceId: string): Promise<void> {
    if (this.running) return;
    this.running = true;
    this.deviceId = deviceId;
    this.fails = 0;
    this.setConfig({});
    this.publish({ state: 'running', link: 'connecting', linkMessage: 'Đang kết nối tới máy chủ…' });

    const probed = await voice.probe();
    this.publish({ speechAvailable: probed });
    await earcons.load();
    await this.announce('Đã bật chế độ bảo vệ. Giữ điện thoại ngang tầm ngực, hướng camera về phía trước.', 'info');
    await earcons.play('start');

    // vòng lặp tự quản lý nhịp; không await ở đây
    void this.loop();
  }

  async stop(reason = 'Đã tắt chế độ bảo vệ.'): Promise<void> {
    this.running = false;
    const sid = this.sessionId;
    this.sessionId = null;
    this.publish({ state: 'off', objects: [] });
    voice.stop();
    await earcons.play('stop');
    await this.announce(reason, 'info');
    if (sid) {
      try {
        await this.api.closeSession(sid);
      } catch {
        /* server tự hết hạn phiên */
      }
    }
    this.publish({ link: 'idle', linkMessage: 'Đã dừng' });
  }

  pause(): void {
    if (!this.running) return;
    this.running = false;
    voice.stop();
    this.publish({ state: 'paused', linkMessage: 'Tạm dừng' });
    void this.announce('Tạm dừng. Cảnh báo đang tắt.', 'info');
  }

  resume(): void {
    if (this.snapshot.state !== 'paused') return;
    this.running = true;
    this.fails = 0;
    this.publish({ state: 'running', link: 'connecting', linkMessage: 'Đang chạy lại…' });
    void this.loop();
    void this.announce('Đã tiếp tục.', 'info');
  }

  // ------------------------------------------------------------------ actions
  /** Người dùng hỏi "quanh tôi có gì?" - một khung hình, trả lời mô tả. */
  async describeNow(): Promise<void> {
    if (!this.sessionId) {
      await this.announce('Chưa kết nối được máy chủ.', 'warning');
      return;
    }
    const frame = await this.getFrame();
    if (!frame) return;
    try {
      const res = await this.api.describe(this.sessionId, frame);
      for (const a of res.alerts) await this.speak(a);
      if (!res.alerts.length) await this.speakText('Không phát hiện vật cản nào trong tầm nhìn.', 'info');
      this.publish({ objects: res.objects });
    } catch (err) {
      await this.handleFailure(err as Error);
    }
  }

  /** Im lặng có thời hạn (vd khi người dùng đang nói chuyện với ai). */
  async mute(seconds: number): Promise<void> {
    this.mutedUntil = Date.now() + seconds * 1000;
    this.publish({ mutedUntilMs: this.mutedUntil });
    voice.stop();
    if (this.sessionId) {
      try {
        await this.api.mute(this.sessionId, seconds * 1000);
      } catch {
        /* chế độ im lặng client vẫn có tác dụng */
      }
    }
    await this.speakText(`Tắt cảnh báo trong ${seconds} giây.`, 'info');
  }

  /** Đi sang khu vực khác: quên các theo dõi cũ để không lặp lại cảnh báo cũ. */
  async resetView(): Promise<void> {
    if (!this.sessionId) return;
    try {
      await this.api.reset(this.sessionId);
    } catch {
      /* ignore */
    }
    this.publish({ history: [], objects: [] });
    await this.announce('Đã đặt lại. Đang quét khu vực mới.', 'info');
  }

  // ------------------------------------------------------------------ loop
  private async loop(): Promise<void> {
    while (this.running) {
      const t0 = Date.now();
      try {
        await this.step();
      } catch (err) {
        // không để bất kỳ lỗi nào làm chết vòng lặp
        console.warn('[guard] step lỗi:', err);
      }
      if (!this.running) break;
      const period = Math.max(120, this.config.capturePeriodMs);
      const wait = this.snapshot.link === 'offline'
        ? BACKOFF_STEPS[Math.min(this.fails, BACKOFF_STEPS.length) - 1] ?? 8000
        : period;
      await delay(Math.max(60, wait - (Date.now() - t0)));
    }
  }

  private async step(): Promise<void> {
    if (!this.sessionId) {
      const ok = await this.connect();
      if (!ok) return;
    }
    if (this.inFlight) return;                 // khung mới được ưu tiên, không xếp hàng
    const frame = await this.getFrame();
    if (!frame) {
      this.publish({ linkMessage: 'Camera chưa sẵn sàng' });
      return;
    }

    this.inFlight = true;
    const t0 = Date.now();
    try {
      const res = await this.api.analyze(this.sessionId!, frame, { debug: false });
      const rtt = Date.now() - t0;
      this.fails = 0;
      if (this.snapshot.link !== 'online') {
        this.publish({ link: 'online', linkMessage: 'Kết nối tốt' });
        void this.announce('Đã kết nối lại máy chủ.', 'info');
      }
      this.publish({ rttMs: rtt, objects: res.objects, stats: res.stats as SessionStats });
      await this.dispatch(res.alerts, res.heartbeat, res.muted, res.stats?.dropped_frames ?? 0);
    } finally {
      this.inFlight = false;
    }
  }

  private async connect(): Promise<boolean> {
    try {
      const health = await this.api.health();
      if (!health.ready) {
        this.publish({ link: 'connecting', linkMessage: 'Máy chủ đang nạp mô hình…' });
        return false;
      }
      const sess = await this.api.createSession({
        deviceId: this.deviceId,
        language: this.serverSettings.language,
        verbosity: this.serverSettings.verbosity,
        sensitivity: this.serverSettings.sensitivity,
      });
      this.sessionId = sess.session_id;
      this.fails = 0;
      this.publish({ link: 'online', linkMessage: `Kết nối OK · ${health.detector} · ${Math.round(health.avg_infer_ms)} ms/khung` });
      await earcons.play('start');
      await this.announce(`Đã kết nối. Máy chủ dùng ${health.detector}.`, 'info');
      return true;
    } catch (err) {
      await this.handleFailure(err as Error);
      return false;
    }
  }

  private async handleFailure(err: Error): Promise<void> {
    if (err instanceof ApiError && err.isStaleSession) {
      this.sessionId = null;
      this.publish({ linkMessage: 'Phiên hết hạn, tạo phiên mới…' });
      return;
    }
    this.fails++;
    const link: LinkState = this.fails >= MAX_LINK_FAILS ? 'offline' : 'error';
    const message = err instanceof ApiError && err.status === 0
      ? `Không gọi được máy chủ: ${err.detail || err.message}`
      : `Lỗi máy chủ: ${err.message}`;
    this.publish({ link, linkMessage: message });
    if (this.fails === MAX_LINK_FAILS) {
      // thông báo MỘT lần, không lặp lại mỗi khung hình
      await this.announce('Mất kết nối máy chủ. Cảnh báo đang ngừng hoạt động.', 'critical');
      await earcons.play('offline');
    }
    if (err instanceof ApiError && err.status === 429) {
      await this.announce('Máy chủ đang bận, chờ thử lại.', 'info');
    }
  }

  // ------------------------------------------------------------------ dispatch
  private async dispatch(alerts: Alert[], heartbeat: boolean, muted: boolean, dropped: number): Promise<void> {
    if (muted || Date.now() < this.mutedUntil) {
      if (alerts.length) {
        this.publish({ history: [...alerts.slice(-2), ...this.snapshot.history].slice(0, HISTORY_MAX) });
      }
      return;
    }
    if (!alerts.length) {
      if (heartbeat) await earcons.play('heartbeat', 0.5);
      if (dropped > 0 && this.snapshot.stats?.dropped_frames !== dropped) {
        this.publish({ stats: { ...(this.snapshot.stats ?? EMPTY_STATS), dropped_frames: dropped } });
      }
      return;
    }

    const top = alerts.reduce((a, b) => RANK[b.tier] > RANK[a.tier] ? b : a, alerts[0]);
    await earcons.forTier(top.tier, top.tier === 'critical' ? 1.0 : 0.75);
    if (this.config.useHaptics) await buzz.fire(top);

    this.publish({
      lastAlert: top,
      history: [...alerts, ...this.snapshot.history].slice(0, HISTORY_MAX),
    });

    for (const a of alerts) {
      if (a.kind === 'disclaimer' && !this.config.interruptOnCritical) continue;
      await this.speak(a);
    }
  }

  private async speak(a: Alert): Promise<void> {
    if (this.config.interruptOnCritical && (a.tier === 'critical' || a.preempt)) {
      voice.speakNow(a.text, a.tier);
      return;
    }
    voice.push(a);
  }

  private async speakText(text: string, tier: Alert['tier']): Promise<void> {
    voice.speakNow(text, tier);
    await new Promise<void>(r => setTimeout(r, Math.min(2500, text.length * 55)));
  }

  /** Lời thoại của chính controller (trạng thái kết nối, nhắc đặt máy). */
  private async announce(text: string, tier: Alert['tier']): Promise<void> {
    const now = Date.now();
    if (now - this.lastAnnounce < 700) return;    // gộp, tránh nói chồng
    this.lastAnnounce = now;
    await this.speakText(text, tier);
  }
}

const RANK: Record<Alert['tier'], number> = { none: 0, info: 1, warning: 2, critical: 3 };
