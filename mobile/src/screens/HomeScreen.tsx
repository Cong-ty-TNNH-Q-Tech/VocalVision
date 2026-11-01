/** Màn hình chính: một nút to để bắt đầu, phần còn lại là trạng thái để người
 *  hỗ trợ/người sáng đọc giúp. Mọi trạng thái đều được nói ra khi bấm.
 */
import { useCallback, useState } from 'react';
import { ScrollView, StyleSheet, Text, View } from 'react-native';

import { GuardApi } from '../services/api';
import { voice } from '../services/speech';
import { AppConfig, GuardSnapshot, HealthResponse, ServerPrefs } from '../types';
import { BigButton, SegmentedRow } from '../ui/controls';
import { LinkBadge, StatsLine } from '../ui/panels';
import { colors, radius, space, text } from '../ui/theme';

interface Props {
  snapshot: GuardSnapshot;
  config: AppConfig;
  prefs: ServerPrefs;
  deviceId: string;
  onStart: () => void;
  onSettings: () => void;
  onHelp: () => void;
  onPrefs: (patch: Partial<ServerPrefs>) => void;
}

export function HomeScreen({ snapshot, config, prefs, deviceId,
  onStart, onSettings, onHelp, onPrefs }: Props) {
  const [health, setHealth] = useState<HealthResponse | null>(null);
  const [checking, setChecking] = useState(false);

  const check = useCallback(async () => {
    setChecking(true);
    const api = new GuardApi(GuardApi.normalizeBase(config.serverUrl));
    try {
      const h = await api.health();
      setHealth(h);
      voice.speakNow(`Máy chủ sẵn sàng. ${h.detector}, ${Math.round(h.avg_infer_ms)} mili giây mỗi khung hình.`, 'info');
    } catch (err) {
      setHealth(null);
      const e = err as Error;
      voice.speakNow(`Không gọi được máy chủ: ${e.message}`, 'warning');
    } finally {
      setChecking(false);
    }
  }, [config.serverUrl]);

  return (
    <View style={styles.root}>
      <ScrollView contentContainerStyle={styles.body}>
        <View style={styles.header}>
          <Text style={styles.logo} accessibilityRole="header">🛡️ ObjectGuard</Text>
          <Text style={styles.tagline}>Cảnh báo vật cản bằng giọng nói cho người khiếm thị</Text>
        </View>

        <LinkBadge snapshot={snapshot} />
        {health ? (
          <View style={styles.card}>
            <Text style={styles.cardTitle}>MÁY CHỦ</Text>
            <Text style={styles.row2}>{`detector: ${health.detector} · ${health.device}`}</Text>
            <Text style={styles.row2}>{`trung bình ${Math.round(health.avg_infer_ms)} ms/khung · ${health.sessions} phiên đang mở`}</Text>
          </View>
        ) : null}

        <BigButton
          hero kind="primary" glyph="▶" label="BẮT ĐẦU BẢO VỆ"
          hint="Bật camera, kết nối máy chủ và bắt đầu đọc cảnh báo"
          onPress={() => { voice.speakNow('Đang khởi động.', 'info'); onStart(); }}
        />

        <View style={styles.quickPick}>
          <SegmentedRow
            label="Lượng thông tin đọc" selected={prefs.verbosity}
            hint="Tối thiểu chỉ đọc nguy cấp; chi tiết đọc cả thông tin phụ"
            options={[{ value: 'minimal', label: 'Tối thiểu' }, { value: 'standard', label: 'Vừa' }, { value: 'detailed', label: 'Chi tiết' }]}
            onSelect={v => onPrefs({ verbosity: v as ServerPrefs['verbosity'] })}
          />
          <SegmentedRow
            label="Độ nhạy cảnh báo" selected={prefs.sensitivity}
            hint="Cao cảnh báo sớm hơn nhưng nhiều hơn; Thấp ít phiền hơn"
            options={[{ value: 'low', label: 'Thấp' }, { value: 'medium', label: 'Vừa' }, { value: 'high', label: 'Cao' }]}
            onSelect={v => onPrefs({ sensitivity: v as ServerPrefs['sensitivity'] })}
          />
        </View>

        <View style={styles.grid}>
          <BigButton kind="ghost" glyph="🔌" label={checking ? 'Đang kiểm tra…' : 'Kiểm tra máy chủ'}
            hint={`Địa chỉ đang dùng: ${config.serverUrl}`} onPress={() => void check()} disabled={checking} />
          <BigButton kind="ghost" glyph="⚙️" label="Cài đặt"
            hint="Đổi địa chỉ máy chủ, âm thanh, độ nhạy, danh mục vật" onPress={onSettings} />
          <BigButton kind="ghost" glyph="❓" label="Hướng dẫn"
            hint="Cách cầm máy, ý nghĩa các âm báo, giới hạn của app" onPress={onHelp} />
        </View>

        <StatsLine snapshot={snapshot} />
        <Text style={styles.meta}>{`Máy chủ: ${config.serverUrl}\nThiết bị: ${deviceId}\nNhịp gửi ảnh: ${config.capturePeriodMs} ms`}</Text>
      </ScrollView>
    </View>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1, backgroundColor: colors.bg },
  body: { padding: space.l, gap: space.m, paddingBottom: 60, flexGrow: 1 },
  header: { marginBottom: space.s },
  logo: { color: colors.fg, fontSize: 38, fontWeight: '900' },
  tagline: { color: colors.fgMuted, fontSize: text.body, marginTop: 4 },

  card: { backgroundColor: colors.bgElevated, borderRadius: radius, borderWidth: 1, borderColor: colors.border, padding: space.m },
  cardTitle: { color: colors.fgMuted, fontSize: text.small, fontWeight: '800', letterSpacing: 1, marginBottom: space.xs },
  row2: { color: colors.fg, fontSize: text.label, marginTop: 2 },

  quickPick: { gap: space.s },
  grid: { flexDirection: 'row', flexWrap: 'wrap', gap: space.s },
  meta: { color: colors.fgMuted, fontSize: text.small, marginTop: space.m, lineHeight: text.body + 4 },
});
