/** Điều hướng của app: 5 màn hình, chuyển bằng state - không cần react-navigation.
 *
 *  Lý do bỏ qua router: người dùng chính là người khiếm thị, luồng thao tác chỉ có
 *  "chính -> bảo vệ -> chính" và "chính -> cài đặt/hướng dẫn -> chính". Một router
 *  sẽ thêm focus management dễ gây lỗi TalkBack mà không thêm giá trị nào.
 */
import { StatusBar } from 'expo-status-bar';
import { useCallback, useEffect, useState } from 'react';
import { ActivityIndicator, StyleSheet, View } from 'react-native';

import { useAppConfig, useGuard, useServerPrefs } from './src/hooks/useGuard';
import { hasSeenDisclaimer, loadDeviceId, markDisclaimerSeen } from './src/services/storage';
import { ConsentScreen } from './src/screens/ConsentScreen';
import { GuardScreen } from './src/screens/GuardScreen';
import { HelpScreen } from './src/screens/HelpScreen';
import { HomeScreen } from './src/screens/HomeScreen';
import { SettingsScreen } from './src/screens/SettingsScreen';
import { DEFAULT_APP_CONFIG, DEFAULT_SERVER_PREFS } from './src/types';

type Route = 'splash' | 'consent' | 'home' | 'guard' | 'settings' | 'help';

export default function App() {
  const { config, ready: configReady, update: updateConfig } = useAppConfig();
  const { controller, snapshot } = useGuard(config);
  const { prefs, ready: prefsReady, update: updatePrefs } = useServerPrefs(controller);

  const [route, setRoute] = useState<Route>('splash');
  const [deviceId, setDeviceId] = useState('unknown');

  useEffect(() => {
    loadDeviceId().then(setDeviceId);
  }, []);

  useEffect(() => {
    if (!configReady || !prefsReady || route !== 'splash') return;
    hasSeenDisclaimer().then(seen => setRoute(seen ? 'home' : 'consent'));
  }, [configReady, prefsReady, route]);

  const startGuard = useCallback(async () => {
    setRoute('guard');
    await controller.start(deviceId);
  }, [controller, deviceId]);

  const stopGuard = useCallback(() => {
    setRoute('home');
    controller.pause();
  }, [controller]);

  if (route === 'splash') {
    return (
      <View style={styles.center}>
        <StatusBar style="light" />
        <ActivityIndicator size="large" color="#4DC3FF" />
      </View>
    );
  }

  if (route === 'consent') {
    return (
      <ConsentScreen onAccept={async () => {
        await markDisclaimerSeen();
        setRoute('home');
      }} />
    );
  }

  if (route === 'guard') {
    return <GuardScreen controller={controller} snapshot={snapshot} config={config} onExit={stopGuard} />;
  }

  if (route === 'settings') {
    return (
      <SettingsScreen
        config={config} prefs={prefs}
        onConfig={patch => void updateConfig(patch)}
        onPrefs={patch => void updatePrefs(patch)}
        onBack={() => setRoute('home')}
        onWiped={async () => {
          await updateConfig(DEFAULT_APP_CONFIG);
          await updatePrefs(DEFAULT_SERVER_PREFS);
          setRoute('home');
        }}
      />
    );
  }

  if (route === 'help') {
    return <HelpScreen onBack={() => setRoute('home')} />;
  }

  return (
    <View style={styles.root}>
      <StatusBar style="light" />
      <HomeScreen
        snapshot={snapshot} config={config} prefs={prefs} deviceId={deviceId}
        onStart={() => void startGuard()}
        onSettings={() => setRoute('settings')}
        onHelp={() => setRoute('help')}
        onPrefs={patch => void updatePrefs(patch)}
      />
    </View>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1, backgroundColor: '#0B1220' },
  center: { flex: 1, alignItems: 'center', justifyContent: 'center', backgroundColor: '#0B1220' },
});
