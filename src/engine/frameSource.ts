/** Biến camera thành nguồn khung hình JPEG base64 cho GuardController.
 *
 *  expo-camera SDK 51 trả về *URI* file (một số bản trả object có ``base64``),
 *  nên xử lý cả hai. Ảnh được resize xuống ``captureWidth`` ngay lúc chụp để
 *  giảm bytes gửi qua WiFi - đây là khoản tiết kiệm độ trễ lớn nhất của hệ.
 *
 *  Có thêm lớp "cache nóng": nếu camera trả kết quả chậm hơn nhịp gửi thì dùng
 *  lại ảnh vừa chụp lần trước, thà dùng ảnh 300 ms cũ còn hơn gửi không.
 */
import * as FileSystem from 'expo-file-system';

import { FramePayload } from '../services/api';
import { FrameGetter } from './guardController';

/** Kết quả ``takePictureAsync`` thay đổi theo phiên bản expo-camera. */
type CaptureResult = string | ({ uri?: string; base64?: string } & Partial<Pick<FramePayload, 'width' | 'height'>>) | null;

export interface CameraHandle {
  takePictureAsync: (options: Record<string, unknown>) => Promise<CaptureResult>;
}

interface Cache {
  frame: FramePayload | null;
  at: number;
}

/** Ảnh được coi là còn "dùng được" trong bao lâu khi camera chụp thất bại. */
const STALE_OK_MS = 1500;

export function makeFrameGetter(
  getCamera: () => CameraHandle | null,
  opts: { width: number; quality: number },
): FrameGetter {
  const cache: Cache = { frame: null, at: 0 };

  return async (): Promise<FramePayload | null> => {
    const camera = getCamera();
    if (!camera) return cache.frame;

    try {
      const shot = await camera.takePictureAsync({
        quality: opts.quality,
        base64: true,
        skipProcessing: true,
        // SDK 51 bỏ mutate; width chỉ có tác dụng ở một số bản -> có cũng không sao
        ...(opts.width ? { width: opts.width } : {}),
      });
      const frame = await toFrame(shot);
      if (frame) {
        cache.frame = frame;
        cache.at = Date.now();
        return frame;
      }
    } catch (err) {
      console.warn('[camera] chụp lỗi:', (err as Error).message);
    }

    // giữ ảnh cũ nếu còn đủ mới, nếu không trả null để controller báo "camera chưa sẵn sàng"
    return Date.now() - cache.at < STALE_OK_MS ? cache.frame : null;
  };
}

async function toFrame(shot: CaptureResult): Promise<FramePayload | null> {
  if (!shot) return null;
  if (typeof shot === 'string') {
    const base64 = await FileSystem.readAsStringAsync(shot, { encoding: 'base64' });
    return { base64 };
  }
  if (shot.base64) return { base64: shot.base64, width: shot.width, height: shot.height };
  if (shot.uri) {
    const base64 = await FileSystem.readAsStringAsync(shot.uri, { encoding: 'base64' });
    return { base64, width: shot.width, height: shot.height };
  }
  return null;
}
