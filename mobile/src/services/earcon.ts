/** Âm ký hiệu (earcon) - phát trước câu TTS để nhận cấp độ nguy hiểm tức thì.
 *
 *  File .wav sinh bởi ``backend/tools/gen_earcons.py`` (chỉ 83 KB cho cả bộ).
 *  Audio mode chọn "chen ngang" (DoNotMix) trên Android vì một tiếng bíp bị nhạc
 *  nền lấp thì coi như không tồn tại; iOS dùng DuckOthers để không cắt mất chỉ
 *  dẫn đường của app khác.
 */
import { Audio, InterruptionModeAndroid, InterruptionModeIOS } from 'expo-av';

import { Tier } from '../types';

const { Sound } = Audio;
type SoundInstance = InstanceType<typeof Sound>;

const SOUNDS = {
  info: require('../../assets/sounds/info.wav'),
  warn: require('../../assets/sounds/warn.wav'),
  critical: require('../../assets/sounds/critical.wav'),
  clear: require('../../assets/sounds/clear.wav'),
  heartbeat: require('../../assets/sounds/heartbeat.wav'),
  start: require('../../assets/sounds/start.wav'),
  stop: require('../../assets/sounds/stop.wav'),
  offline: require('../../assets/sounds/offline.wav'),
} as const;

export type EarconName = keyof typeof SOUNDS;

const TIER_EARCON: Record<Tier, EarconName | null> = {
  none: null,
  info: 'info',
  warning: 'warn',
  critical: 'critical',
};

export class Earcons {
  private pool = new Map<EarconName, SoundInstance>();
  private enabled = true;
  private ready = false;
  private lastAt = new Map<EarconName, number>();
  /** chặn cùng một âm lặp lại quá dày (ms) */
  private repeatGuardMs = 900;

  configure(enabled: boolean): void {
    this.enabled = enabled;
  }

  /** Gọi một lần khi vào màn hình bảo vệ. Không ném lỗi nếu thiếu file. */
  async load(): Promise<boolean> {
    if (this.ready) return true;
    try {
      await Audio.setAudioModeAsync({
        allowsRecordingIOS: false,
        playsInSilentModeIOS: true,
        staysActiveInBackground: false,
        playThroughEarpieceAndroid: false,
        shouldDuckAndroid: false,
        // Cảnh báo an toàn phải chen được vào nhạc/YouTube -> DoNotMix trên Android.
        interruptionModeAndroid: InterruptionModeAndroid.DoNotMix,
        // iOS: giảm nhạc người khác một nửa thay vì cắt hẳn, để không mất chỉ dẫn đường.
        interruptionModeIOS: InterruptionModeIOS.DuckOthers,
      });
    } catch {
      /* một số thiết bị/Expo Go từ chối đổi audio mode - vẫn phát được */
    }
    const entries = Object.entries(SOUNDS) as [EarconName, number][];
    await Promise.all(
      entries.map(async ([name, source]) => {
        try {
          const { sound, status } = await Sound.createAsync(source, { shouldPlay: false });
          if (status.isLoaded) this.pool.set(name, sound);
        } catch {
          /* thiếu asset -> bỏ qua, earcon chỉ là kênh phụ */
        }
      }),
    );
    this.ready = this.pool.size > 0;
    return this.ready;
  }

  async play(name: EarconName, volume = 1.0): Promise<void> {
    if (!this.enabled) return;
    const now = Date.now();
    const last = this.lastAt.get(name) ?? -1e9;
    if (now - last < this.repeatGuardMs && name !== 'critical') return;
    this.lastAt.set(name, now);

    const sound = this.pool.get(name);
    if (!sound) return;
    try {
      await sound.setPositionAsync(0);
      await sound.setVolumeAsync(Math.min(1, Math.max(0.1, volume)));
      await sound.playAsync();
    } catch {
      /* Sound có thể bị unload khi app background - lần sau load lại */
    }
  }

  /** Âm theo mức rủi ro của một alert. */
  async forTier(tier: Tier, volume = 1.0): Promise<void> {
    const name = TIER_EARCON[tier];
    if (name) await this.play(name, volume);
  }

  async unload(): Promise<void> {
    for (const s of this.pool.values()) {
      try {
        await s.unloadAsync();
      } catch {
        /* ignore */
      }
    }
    this.pool.clear();
    this.ready = false;
  }
}

export const earcons = new Earcons();
