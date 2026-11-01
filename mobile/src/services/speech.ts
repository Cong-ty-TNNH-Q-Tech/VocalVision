/** Hàng đợi đọc cảnh báo bằng expo-speech.
 *
 *  TTS là kênh **tuần tự**: câu này đọc xong mới tới câu khác, nên app phải có
 *  bộ đệm + luật ưu tiên, nếu không cảnh báo tới tấp sẽ thành "bục nước".
 *
 *  Luật:
 *   - CRITICAL chen ngang: dừng câu đang đọc, đọc ngay (preempt từ server hoặc tier).
 *   - INFO/WARNING xếp hàng; nếu hàng đợi > ``MAX_QUEUE`` thì bỏ câu cũ nhất (cũ = hết nguy).
 *   - câu ``clear``/``summary`` chỉ đọc khi hàng đợi đang trống (tin "đã an toàn" không gấp).
 *   - khoảng nghỉ tối thiểu giữa 2 câu để người dùng kịp định vị hướng.
 */
import * as Speech from 'expo-speech';

import { Alert, Language, Tier } from '../types';

export interface VoiceOptions {
  language: Language;
  rate: number;
  pitch: number;
  enabled: boolean;
}

interface QueueItem {
  text: string;
  tier: Tier;
  preempt: boolean;
}

const MAX_QUEUE = 3;
/** nghỉ giữa 2 câu (ms) - đủ để tai "quét" lại không gian */
const GAP_MS = 350;
/** thời gian đọc ước tính cho fallback khi thiết bị không có TTS (ms/cụm từ) */
const MS_PER_WORD = 130;

export class VoiceOut {
  private opts: VoiceOptions = { language: 'vi', rate: 1.0, pitch: 1.0, enabled: true };
  private queue: QueueItem[] = [];
  private speaking = false;
  private timer: ReturnType<typeof setTimeout> | null = null;
  private available = false;
  private stoppedEpoch = 0;

  configure(patch: Partial<VoiceOptions>): void {
    this.opts = { ...this.opts, ...patch };
  }

  get isAvailable(): boolean {
    return this.available;
  }

  get busy(): boolean {
    return this.speaking || this.queue.length > 0;
  }

  get pending(): number {
    return this.queue.length;
  }

  /** Gọi một lần lúc khởi động: thiết bị có engine TTS không (giả lập/web = hiếm khi có). */
  async probe(): Promise<boolean> {
    try {
      const voices = await Speech.getAvailableVoicesAsync();
      // Android/iOS trả về danh sách giọng hệ thống; web có thể rỗng nhưng speak() vẫn chạy
      this.available = voices.length >= 0;
    } catch {
      this.available = false;
    }
    return this.available;
  }

  /** Nạp một alert từ server vào hàng đợi. Trả về true nếu nó sẽ được đọc. */
  push(alert: Alert): boolean {
    if (!this.opts.enabled || !alert.text) return false;
    const critical = alert.tier === 'critical' || alert.preempt;
    const leisurely = alert.kind === 'clear' || alert.kind === 'summary';

    if (leisurely && (this.speaking || this.queue.length > 0)) {
      return false;                      // đang có chuyện gấp hơn -> bỏ tin "đã thoáng"
    }

    const item: QueueItem = { text: alert.text, tier: alert.tier, preempt: critical };
    if (critical) {
      this.queue = this.queue.filter(q => q.tier !== 'critical');  // gộp, không đọc 2 lần "dừng lại"
      this.queue.unshift(item);
      this.interruptNow();
    } else {
      this.queue.push(item);
      if (this.queue.length > MAX_QUEUE) this.queue.shift();
    }
    this.pump();
    return true;
  }

  /** Đọc ngay một câu do người dùng yêu cầu (nút "quanh tôi có gì"). */
  speakNow(text: string, tier: Tier = 'info'): void {
    if (!this.opts.enabled || !text) return;
    this.queue.unshift({ text, tier, preempt: true });
    this.interruptNow();
    this.pump();
  }

  private interruptNow(): void {
    if (!this.speaking) return;
    this.stoppedEpoch++;
    try {
      void Speech.stop();
    } catch {
      /* engine có thể đã tự kết thúc */
    }
    this.speaking = false;
    if (this.timer) clearTimeout(this.timer);
    // Android cần một nhịp ngắn giữa stop() và speak() liên tiếp
    this.timer = setTimeout(() => this.pump(), 80);
  }

  stop(): void {
    this.queue = [];
    this.interruptNow();
  }

  private pump(): void {
    if (this.speaking || this.queue.length === 0) return;
    const item = this.queue.shift()!;
    this.speaking = true;
    const epoch = this.stoppedEpoch;
    const done = () => {
      if (epoch !== this.stoppedEpoch) return;   // bị preempt giữa câu
      this.speaking = false;
      this.timer = setTimeout(() => this.pump(), GAP_MS);
    };

    if (!this.opts.enabled) { done(); return; }

    try {
      Speech.speak(item.text, {
        language: this.opts.language === 'vi' ? 'vi-VN' : 'en-US',
        rate: this.rateFor(item.tier),
        pitch: this.opts.pitch,
        onDone: done,
        onStopped: done,
        onError: done,
      });
    } catch {
      this.available = false;
      // Không có TTS: giả lập thời gian đọc để hàng đợi vẫn trôi và UI không kẹt.
      const words = item.text.split(/\s+/).length;
      this.timer = setTimeout(done, Math.min(4000, words * MS_PER_WORD));
    }
  }

  /** Critical đọc nhanh + cao hơn một chút để "gấp" về mặt âm học. */
  private rateFor(tier: Tier): number {
    const base = this.opts.rate;
    if (tier === 'critical') return Math.min(1.6, base + 0.18);
    if (tier === 'info') return Math.max(0.7, base - 0.05);
    return base;
  }
}

/** Singleton: một hàng đợi duy nhất cho cả app. */
export const voice = new VoiceOut();
