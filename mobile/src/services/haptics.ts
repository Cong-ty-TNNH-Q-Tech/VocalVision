/** Rung - kênh dự phòng khi môi trường ồn, và là "ngôn ngữ" riêng cho hướng.
 *
 *  Quy ước (phải nhất quán, in vào màn hình hướng dẫn):
 *   - INFO      : 1 nhịp nhẹ
 *   - WARNING   : 1 nhịp mạnh
 *   - CRITICAL  : 3 nhịp mạnh liên tiếp
 *   - trái/phải : rung một bên không có -> dùng số nhịp: trái 1, giữa 2, phải 3
 *     (RN không định vị rung theo cạnh máy, nên chỉ dùng làm tín hiệu phụ).
 */
import * as Haptics from 'expo-haptics';
import { Platform } from 'react-native';

import { Alert, Zone } from '../types';

export class Buzz {
  private enabled = true;

  configure(enabled: boolean): void {
    this.enabled = enabled;
  }

  async fire(alert: Alert): Promise<void> {
    if (!this.enabled) return;
    try {
      if (alert.tier === 'critical') {
        for (let i = 0; i < 3; i++) {
          await Haptics.notificationAsync(Haptics.NotificationFeedbackType.Error);
        }
        return;
      }
      if (alert.tier === 'warning') {
        await Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Heavy);
        return;
      }
      await Haptics.selectionAsync();
    } catch {
      /* Android < 6 hoặc giả lập không có motor rung */
    }
  }

  /** Tín hiệu "đi sang khu vực mới" - 2 nhịp vừa. */
  async zone(zone: Zone): Promise<void> {
    if (!this.enabled) return;
    const taps = zone === 'left' ? 1 : zone === 'center' ? 2 : 3;
    try {
      for (let i = 0; i < taps; i++) {
        await Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Medium);
        await new Promise(r => setTimeout(r, 120));
      }
    } catch {
      /* ignore */
    }
  }

  async confirm(): Promise<void> {
    try {
      await Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Light);
    } catch {
      /* ignore */
    }
  }

  /** Máy có rung không - expo-haptics v13 không có API truy vấn, giả định thiết bị thật đều có. */
  static supported(): boolean {
    return Platform.OS === 'android' || Platform.OS === 'ios';
  }
}

export const buzz = new Buzz();
