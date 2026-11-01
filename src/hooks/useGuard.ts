/** state + hook cho cấu hình app (AsyncStorage) và controller_guard.
 *
 *  Tách riêng để App.tsx chỉ lo điều hướng màn hình.
 */
import { useCallback, useEffect, useRef, useState } from 'react';

import { GuardController } from '../engine/guardController';
import { DEFAULT_APP_CONFIG, DEFAULT_SERVER_PREFS, GuardSnapshot, AppConfig, ServerPrefs } from '../types';
import { loadConfig, loadPrefs, saveConfig, savePrefs } from '../services/storage';

export function useAppConfig(): {
  config: AppConfig;
  ready: boolean;
  update: (patch: Partial<AppConfig>) => Promise<AppConfig>;
} {
  const [config, setConfig] = useState<AppConfig>({ ...DEFAULT_APP_CONFIG });
  const [ready, setReady] = useState(false);

  useEffect(() => {
    loadConfig().then(c => {
      setConfig(c);
      setReady(true);
    });
  }, []);

  const update = useCallback(async (patch: Partial<AppConfig>) => {
    const next = await saveConfig(patch);
    setConfig(next);
    return next;
  }, []);

  return { config, ready, update };
}

/** Giữ một controller duy nhất sống suốt vòng đời app (không mất phiên khi đổi màn hình). */
export function useGuard(config: AppConfig): { controller: GuardController; snapshot: GuardSnapshot } {
  const ref = useRef<GuardController | null>(null);
  if (ref.current === null) ref.current = new GuardController(config);
  const controller = ref.current;

  const [snapshot, setSnapshot] = useState<GuardSnapshot>(controller.snapshot);

  useEffect(() => controller.subscribe(setSnapshot), [controller]);
  useEffect(() => { controller.setConfig(config); }, [controller, config]);

  return { controller, snapshot };
}

/** Cấu hình nghiệp vụ (ngôn ngữ/độ dài câu/độ nhạy/danh mục lớp) - lưu máy + đẩy server. */
export function useServerPrefs(controller: GuardController): {
  prefs: ServerPrefs;
  ready: boolean;
  update: (patch: Partial<ServerPrefs>) => Promise<ServerPrefs>;
} {
  const [prefs, setPrefs] = useState<ServerPrefs>({ ...DEFAULT_SERVER_PREFS });
  const [ready, setReady] = useState(false);

  useEffect(() => {
    loadPrefs().then(p => {
      setPrefs(p);
      setReady(true);
    });
  }, []);

  useEffect(() => {
    if (!ready) return;
    controller.setServerSettings({
      language: prefs.language, verbosity: prefs.verbosity,
      sensitivity: prefs.sensitivity, enabledKeys: prefs.enabledKeys,
    });
  }, [controller, prefs, ready]);

  const update = useCallback(async (patch: Partial<ServerPrefs>) => {
    const next = await savePrefs(patch);
    setPrefs(next);
    return next;
  }, []);

  return { prefs, ready, update };
}
