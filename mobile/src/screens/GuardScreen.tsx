/** Màn hình bảo vệ - nơi duy nhất người dùng cần khi đang đi.
 *
 *  Bố cục theo thứ tự TalkBack đọc (trên xuống dưới):
 *   1. trạng thái kết nối      2. banner cảnh báo hiện tại
 *   3. bản đồ 3 hướng          4. các nút thao tác (DỪNG là to nhất, đặt cuối
 *      để ngón tay cái luôn tìm thấy)      5. lịch sử + thống kê
 *
 *  Camera preview chỉ chiếm 22% chiều cao: người khiếm thị không nhìn nó, nhưng
 *  nó cần cho người sáng hỗ trợ chỉnh hướng và cho demo/báo cáo.
 */
import { CameraView } from 'expo-camera';
import { StatusBar } from 'expo-status-bar';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { ScrollView, StyleSheet, Text, View } from 'react-native';

import { GuardController } from '../engine/guardController';
import { CameraHandle, makeFrameGetter } from '../engine/frameSource';
import { ensureCameraPermission } from '../services/permissions';
import { AppConfig, GuardSnapshot } from '../types';
import { BigButton } from '../ui/controls';
import { AlertBanner, DirectionPad, HistoryList, LinkBadge, StatsLine } from '../ui/panels';
import { colors, radius, space, text } from '../ui/theme';

interface Props {
  controller: GuardController;
  snapshot: GuardSnapshot;
  config: AppConfig;
  onExit: () => void;
}

export function GuardScreen({ controller, snapshot, config, onExit }: Props) {
  const cameraRef = useRef<CameraView | null>(null);
  const [permission, setPermission] = useState<boolean | null>(null);
  const [permissionMsg, setPermissionMsg] = useState('');
  const [ready, setReady] = useState(false);

  useEffect(() => {
    ensureCameraPermission().then(r => {
      setPermission(r.granted);
      setPermissionMsg(r.message);
    });
  }, []);

  const getCamera = useCallback(
    () => (ready ? (cameraRef.current as unknown as CameraHandle | null) : null),
    [ready],
  );

  const frameGetter = useMemo(
    () => makeFrameGetter(getCamera, { width: config.captureWidth, quality: config.jpegQuality }),
    [getCamera, config.captureWidth, config.jpegQuality],
  );

  // gắn nguồn khung hình vào controller ngay khi màn hình sẵn sàng
  useEffect(() => {
    controller.attach(frameGetter);
    return () => controller.attach(async () => null);
  }, [controller, frameGetter]);

  const mutedNow = snapshot.mutedUntilMs > Date.now();

  return (
    <View style={styles.root}>
      <StatusBar style="light" />

      <View style={styles.cameraRow}>
        <View style={styles.cameraBox}>
          {permission === false ? (
            <View style={styles.cameraFallback}>
              <Text style={styles.cameraWarn}>{permissionMsg || 'Chưa có quyền camera'}</Text>
            </View>
          ) : (
            <CameraView ref={cameraRef} style={StyleSheet.absoluteFill} onCameraReady={() => setReady(true)} />
          )}
        </View>
        <View style={styles.cameraSide}>
          <LinkBadge snapshot={snapshot} />
        </View>
      </View>

      <ScrollView contentContainerStyle={styles.body} keyboardShouldPersistTaps="handled">
        <AlertBanner alert={snapshot.lastAlert} muted={mutedNow} />
        <DirectionPad objects={snapshot.objects} />

        <View style={styles.grid}>
          <BigButton
            hero kind={snapshot.state === 'running' ? 'primary' : 'ok'}
            glyph={snapshot.state === 'running' ? '⏸' : '▶'}
            label={snapshot.state === 'running' ? 'Tạm dừng' : 'Tiếp tục'}
            hint="Ngừng hoặc chạy lại việc quét camera"
            onPress={() => (snapshot.state === 'running' ? controller.pause() : controller.resume())}
          />
          <BigButton
            hero kind="danger" glyph="⏹" label="DỪNG BẢO VỆ"
            hint="Tắt hoàn toàn, thoát về màn hình chính"
            onPress={async () => { await controller.stop('Đã tắt chế độ bảo vệ.'); onExit(); }}
          />
          <BigButton
            kind="ghost" glyph="🔇" label={mutedNow ? 'Đang tắt tiếng' : 'Tắt tiếng 30s'}
            hint="Im lặng 30 giây, camera vẫn quét"
            onPress={() => controller.mute(30)}
          />
          <BigButton
            kind="ghost" glyph="🗣" label="Quanh tôi có gì?"
            hint="Chụp một ảnh và đọc mô tả môi trường"
            onPress={() => void controller.describeNow()}
          />
          <BigButton
            kind="ghost" glyph="♻️" label="Khu vực mới"
            hint="Quên các vật đang theo dõi để không đọc lại cảnh báo cũ"
            onPress={() => void controller.resetView()}
          />
          <BigButton
            kind="ghost" glyph="⏮" label="Quay lại màn hình chính"
            hint="Vẫn giữ phiên kết nối"
            onPress={onExit}
          />
        </View>

        <HistoryList history={snapshot.history} />
        <StatsLine snapshot={snapshot} />
        <Text style={styles.disclaimer}>
          ObjectGuard chỉ hỗ trợ nhận biết, không thay thế gậy trắng. Hãy luôn giữ gậy ở tay.
        </Text>
      </ScrollView>
    </View>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1, backgroundColor: colors.bg },
  cameraRow: { flexDirection: 'row', gap: space.s, padding: space.m, paddingBottom: space.s },
  cameraBox: {
    flex: 1.1, height: 128, borderRadius: radius, overflow: 'hidden',
    backgroundColor: colors.bgElevated, borderWidth: 1, borderColor: colors.border,
  },
  cameraFallback: { flex: 1, alignItems: 'center', justifyContent: 'center', padding: space.m },
  cameraWarn: { color: colors.warning, fontSize: text.small, textAlign: 'center' },
  cameraSide: { flex: 1 },

  body: { padding: space.m, gap: space.m, paddingBottom: 44 },
  grid: { flexDirection: 'row', flexWrap: 'wrap', gap: space.s },
  disclaimer: { color: colors.fgMuted, fontSize: text.small, marginTop: space.m, lineHeight: text.body + 6 },
});
