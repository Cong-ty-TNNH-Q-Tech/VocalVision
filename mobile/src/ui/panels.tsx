/** Khối hiển thị trạng thái: banner cảnh báo, bàn 3 hướng, dòng kết nối, lịch sử.
 *
 *  Banner dùng ``accessibilityLiveRegion="polite"`` để TalkBack tự đọc khi nội dung
 *  đổi mà không cướp focus. Nội dung đọc *ngắn hơn* câu TTS của server để không nói
 *  trùng hai lần một thông tin.
 */
import { StyleSheet, Text, View } from 'react-native';

import { Alert, GuardSnapshot, LinkState, TrackedObject } from '../types';
import {
  bandLabelVi, colors, formatMeters, radius, space, text, tierColor, tierGlyph, tierLabelVi,
  zoneGlyph, zoneLabelVi,
} from './theme';

const LINK_TEXT: Record<LinkState, { label: string; color: string }> = {
  idle: { label: 'Chưa bật', color: colors.fgMuted },
  connecting: { label: 'Đang kết nối', color: colors.info },
  online: { label: 'Trực tuyến', color: colors.ok },
  offline: { label: 'MẤT KẾT NỐI', color: colors.offline },
  error: { label: 'Lỗi kết nối', color: colors.warning },
};

export function LinkBadge({ snapshot }: { snapshot: GuardSnapshot }) {
  const l = LINK_TEXT[snapshot.link];
  return (
    <View style={[styles.badge, { borderColor: l.color }]}>
      <Text style={[styles.badgeText, { color: l.color }]}
        accessibilityLabel={`Kết nối: ${l.label}. ${snapshot.linkMessage}`}>
        {l.label.toUpperCase()}
      </Text>
      <Text style={styles.sub} numberOfLines={2}>{snapshot.linkMessage}</Text>
    </View>
  );
}

export function AlertBanner({ alert, muted }: { alert: Alert | null; muted: boolean }) {
  const color = alert ? tierColor(alert.tier) : colors.border;
  const title = alert ? `${tierGlyph(alert.tier)} ${alert.text || tierLabelVi(alert.tier)}`
    : muted ? '🔕 Đang tắt tiếng' : '✓ Không có cảnh báo mới';
  return (
    <View
      accessibilityLiveRegion="polite"
      accessibilityLabel={alert ? `${tierLabelVi(alert.tier)}. ${alert.text}` : (muted ? 'Đang tắt tiếng' : 'An toàn, không có cảnh báo')}
      style={[styles.banner, { borderColor: color, backgroundColor: `${color}1A` }]}
    >
      <Text style={[styles.bannerText, { color: colors.fg }]} numberOfLines={3}>{title}</Text>
      {alert ? (
        <Text style={[styles.bannerSub, { color }]}>
          {`${zoneGlyph(alert.zone)} ${zoneLabelVi(alert.zone)} · ${bandLabelVi(alert.band)} · ${tierLabelVi(alert.tier)}`}
        </Text>
      ) : null}
    </View>
  );
}

/** Bàn 3 ô trái/giữa/phải - mỗi ô là vật *gần nhất* ở hướng đó. */
export function DirectionPad({ objects }: { objects: TrackedObject[] }) {
  const zones: Array<'left' | 'center' | 'right'> = ['left', 'center', 'right'];
  return (
    <View style={styles.pad} accessibilityRole="summary"
      accessibilityLabel={describePad(objects)}>
      {zones.map(z => {
        const inZone = objects.filter(o => o.zone === z).sort((a, b) => a.meters - b.meters);
        const nearest = inZone[0];
        const color = nearest ? tierColor(nearest.tier) : colors.border;
        return (
          <View key={z} style={[styles.padCell, { borderColor: color }]}>
            <Text style={[styles.padGlyph, { color }]}>{zoneGlyph(z)}</Text>
            <Text style={styles.padName} numberOfLines={2}>
              {nearest ? nearest.name : 'trống'}
            </Text>
            <Text style={[styles.padMeta, { color: nearest ? color : colors.fgMuted }]}>
              {nearest ? `${formatMeters(nearest.meters)}${inZone.length > 1 ? ` +${inZone.length - 1}` : ''}` : ''}
            </Text>
          </View>
        );
      })}
    </View>
  );
}

function describePad(objects: TrackedObject[]): string {
  if (!objects.length) return 'Bản đồ nhanh: phía trước trống';
  return objects
    .sort((a, b) => a.meters - b.meters)
    .slice(0, 4)
    .map(o => `${zoneLabelVi(o.zone as 'left' | 'center' | 'right')}: ${o.name}, ${bandLabelVi(o.band)}`)
    .join('; ');
}

export function HistoryList({ history }: { history: Alert[] }) {
  if (!history.length) return null;
  return (
    <View style={styles.history} accessibilityRole="summary" accessibilityLabel="Cảnh báo gần đây">
      <Text style={styles.historyTitle}>CẢNH BÁO GẦN ĐÂY</Text>
      {history.slice(0, 4).map((a, i) => (
        <View key={`${a.key}-${i}`} style={styles.historyRow}>
          <View style={[styles.dot, { backgroundColor: tierColor(a.tier) }]} />
          <Text style={[styles.historyText, i === 0 ? {} : styles.dimmed]} numberOfLines={2}>
            {a.text}
          </Text>
        </View>
      ))}
    </View>
  );
}

export function StatsLine({ snapshot }: { snapshot: GuardSnapshot }) {
  const s = snapshot.stats;
  if (!s) return null;
  return (
    <Text style={styles.stats} accessibilityLabel={`Thống kê: ${s.frames} khung hình, ${s.alerts} cảnh báo, độ trễ ${snapshot.rttMs} mili giây`}>
      {`${s.frames} khung · ${s.alerts} cảnh báo · ${snapshot.rttMs} ms`}
      {s.dropped_frames ? ` · bỏ ${s.dropped_frames}` : ''}
    </Text>
  );
}

const styles = StyleSheet.create({
  badge: { borderWidth: 2, borderRadius: radius, paddingHorizontal: space.m, paddingVertical: space.s, backgroundColor: colors.bgElevated },
  badgeText: { fontSize: text.label, fontWeight: '900', letterSpacing: 1 },
  sub: { color: colors.fgMuted, fontSize: text.small, marginTop: 2 },

  banner: { borderWidth: 3, borderRadius: radius, padding: space.m, minHeight: 120, justifyContent: 'center' },
  bannerText: { fontSize: text.hero, fontWeight: '900', lineHeight: text.hero + 8 },
  bannerSub: { fontSize: text.label, marginTop: space.xs, fontWeight: '700' },

  pad: { flexDirection: 'row', gap: space.s, marginTop: space.s },
  padCell: {
    flex: 1, minHeight: 96, borderRadius: radius, borderWidth: 2, borderColor: colors.border,
    backgroundColor: colors.bgElevated, alignItems: 'center', justifyContent: 'center', padding: space.s,
  },
  padGlyph: { fontSize: 28, fontWeight: '900' },
  padName: { color: colors.fg, fontSize: text.small, textAlign: 'center', marginTop: 2 },
  padMeta: { fontSize: text.small, fontWeight: '800', marginTop: 2 },

  history: { marginTop: space.m },
  historyTitle: { color: colors.fgMuted, fontSize: text.small, fontWeight: '800', letterSpacing: 1 },
  historyRow: { flexDirection: 'row', alignItems: 'center', paddingVertical: space.xs },
  dot: { width: 12, height: 12, borderRadius: 6, marginRight: space.s },
  historyText: { color: colors.fg, fontSize: text.body, flex: 1 },
  dimmed: { color: colors.fgMuted },

  stats: { color: colors.fgMuted, fontSize: text.small, marginTop: space.xs },
});
