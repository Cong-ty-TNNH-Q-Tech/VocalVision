/** Xin quyền camera. App đọc to lý do trước khi bấm, vì dialog hệ thống thường
 *  bị TalkBack đọc thiếu ngữ cảnh.
 */
import * as Camera from 'expo-camera';
import { Platform } from 'react-native';

export type PermissionResult = { granted: boolean; message: string };

type PermissionApi = {
  getCameraPermissionsAsync?: () => Promise<{ granted: boolean }>;
  requestCameraPermissionsAsync?: () => Promise<{ granted: boolean }>;
};

export async function ensureCameraPermission(): Promise<PermissionResult> {
  const api = Camera as unknown as PermissionApi;
  if (typeof api.getCameraPermissionsAsync !== 'function') {
    return { granted: false, message: 'expo-camera không có API xin quyền' };
  }
  try {
    let status = await api.getCameraPermissionsAsync();
    if (!status.granted && typeof api.requestCameraPermissionsAsync === 'function') {
      status = await api.requestCameraPermissionsAsync();
    }
    if (status.granted) return { granted: true, message: '' };
    return {
      granted: false,
      message: Platform.OS === 'android'
        ? 'Cần bật quyền Camera cho ObjectGuard trong Cài đặt ứng dụng.'
        : 'Cần bật Camera cho ObjectGuard trong Cài đặt quyền riêng tư.',
    };
  } catch (err) {
    return { granted: false, message: `Không xin được quyền camera: ${(err as Error).message}` };
  }
}
