import AsyncStorage from '@react-native-async-storage/async-storage';

import { AppConfig, DEFAULT_APP_CONFIG, DEFAULT_SERVER_PREFS, ServerPrefs } from '../types';

const KEY_CONFIG = 'guard.config.v1';
const KEY_PREFS = 'guard.prefs.v1';
const KEY_SESSION = 'guard.session.v1';
const KEY_DEVICE = 'guard.device.v1';
const KEY_SEEN_DISCLAIMER = 'guard.disclaimer.v1';

/** Đọc cấu hình đã lưu, thiếu key nào lấy mặc định key đó. */
export async function loadConfig(): Promise<AppConfig> {
  try {
    const raw = await AsyncStorage.getItem(KEY_CONFIG);
    if (!raw) return { ...DEFAULT_APP_CONFIG };
    const parsed = JSON.parse(raw) as Partial<AppConfig>;
    return { ...DEFAULT_APP_CONFIG, ...parsed };
  } catch {
    return { ...DEFAULT_APP_CONFIG };
  }
}

export async function saveConfig(patch: Partial<AppConfig>): Promise<AppConfig> {
  const next = { ...(await loadConfig()), ...patch };
  try {
    await AsyncStorage.setItem(KEY_CONFIG, JSON.stringify(next));
  } catch {
    // hết dung lượng/chế độ máy bay: vẫn chạy được bằng giá trị trong RAM
  }
  return next;
}

export async function loadPrefs(): Promise<ServerPrefs> {
  try {
    const raw = await AsyncStorage.getItem(KEY_PREFS);
    if (!raw) return { ...DEFAULT_SERVER_PREFS };
    return { ...DEFAULT_SERVER_PREFS, ...(JSON.parse(raw) as Partial<ServerPrefs>) };
  } catch {
    return { ...DEFAULT_SERVER_PREFS };
  }
}

export async function savePrefs(patch: Partial<ServerPrefs>): Promise<ServerPrefs> {
  const next = { ...(await loadPrefs()), ...patch };
  try {
    await AsyncStorage.setItem(KEY_PREFS, JSON.stringify(next));
  } catch {
    /* ignore */
  }
  return next;
}

export async function loadSessionId(): Promise<string | null> {
  try {
    return await AsyncStorage.getItem(KEY_SESSION);
  } catch {
    return null;
  }
}

export async function saveSessionId(id: string | null): Promise<void> {
  try {
    if (id) await AsyncStorage.setItem(KEY_SESSION, id);
    else await AsyncStorage.removeItem(KEY_SESSION);
  } catch {
    /* ignore */
  }
}

/** ID ổn định để server tái dùng phiên khi app bị đá ra rồi mở lại. */
export async function loadDeviceId(): Promise<string> {
  try {
    const existing = await AsyncStorage.getItem(KEY_DEVICE);
    if (existing) return existing;
    const id = `dev-${Math.random().toString(36).slice(2, 8)}-${Date.now().toString(36)}`;
    await AsyncStorage.setItem(KEY_DEVICE, id);
    return id;
  } catch {
    return `dev-${Date.now().toString(36)}`;
  }
}

export async function hasSeenDisclaimer(): Promise<boolean> {
  try {
    return (await AsyncStorage.getItem(KEY_SEEN_DISCLAIMER)) === '1';
  } catch {
    return false;
  }
}

export async function markDisclaimerSeen(): Promise<void> {
  try {
    await AsyncStorage.setItem(KEY_SEEN_DISCLAIMER, '1');
  } catch {
    /* ignore */
  }
}

export async function wipeAll(): Promise<void> {
  try {
    await AsyncStorage.multiRemove([KEY_CONFIG, KEY_PREFS, KEY_SESSION, KEY_DEVICE, KEY_SEEN_DISCLAIMER]);
  } catch {
    /* ignore */
  }
}
