/** Màn hình Hướng dẫn - đọc to được, ai sáng mắt đọc giúp cũng được.
 *
 *  Nội dung ngắn gọn theo đúng những gì người dùng cần biết trong 3 phút đầu:
 *  cách cầm máy, nghe gì ra gì, và khi nào KHÔNG được tin app.
 */
import { ScrollView, StyleSheet, Text, View } from 'react-native';

import { voice } from '../services/speech';
import { BigButton } from '../ui/controls';
import { colors, radius, space, text } from '../ui/theme';

const HOLD = [
  'Cầm điện thoại ngang tầm ngực, camera hướng thẳng về phía trước.',
  'Không che camera. Túi áo, khăn quàng che ống kính = app im lặng.',
  'Gậy trắng vẫn ở tay kia và vẫn dùng như bình thường.',
  'Đi trong nhà, ngoài đường, hay cầu thang đều chạy được; app chỉ cần WiFi tới máy chủ.',
];

const SOUNDS: Array<[string, string]> = [
  ['🔊 một tiếng cao', 'Có thêm thông tin, không nguy hiểm'],
  ['🔊🔊 hai tiếng vừa', 'Cẩn thận - có vật cản phía trước'],
  ['🔊🔊🔊 ba tiếng chói', 'Dừng lại ngay - nguy cấp'],
  ['🔊 trượt xuống', 'Đường đã thoáng, đi tiếp được'],
  ['📳 rung 3 nhịp', 'Cũng là nguy cấp, dùng khi ồn'],
];

const PHRASES = [
  '“Cẩn thận. Người phía trước, cách hai bước.” = có người ở giữa hướng đi, khoảng 1,5-3 m.',
  '“Rất gần” = dưới 1,5 m, đang chạm vùng với tới.',
  '“Bên trái / bên phải” = lệch hướng đi, có thể né được.',
  '“Phía xa” = 3-6 m, biết trước để chuẩn bị, chưa cần phản ứng.',
];

const LIMITS = [
  'Ban đêm hoặc ngược sáng: camera kém, có thể không thấy gì.',
  'Kính, mặt gương, cửa kính trong: YOLO không nhận diện được.',
  'Vật thấp dưới 20 cm (dây điện, bậc xuống) nằm ngoài phạm vi MVP.',
  'App chỉ quét được những gì camera nhìn thấy - sau lưng bạn là vùng mù.',
];

export function HelpScreen({ onBack }: { onBack: () => void }) {
  return (
    <View style={styles.root}>
      <ScrollView contentContainerStyle={styles.body}>
        <Text style={styles.h1} accessibilityRole="header">❓ Hướng dẫn</Text>

        <Section title="CÁCH CẦM MÁY" lines={HOLD} />
        <Section title="NGHE ÂM GÌ - HIỂU GÌ" pairs={SOUNDS} />
        <Section title="CÂU ĐỌC MẪU" lines={PHRASES} />
        <Section title="KHI NÀO KHÔNG ĐƯỢC TIN APP" lines={LIMITS} warn />

        <BigButton kind="ghost" glyph="🔁" label="Nghe lại lời miễn trừ"
          hint="Đọc lại cảnh báo ứng dụng không thay thế gậy"
          onPress={() => voice.speakNow('Ứng dụng chỉ hỗ trợ nhận biết, không đảm bảo an toàn. Gậy vẫn là công cụ chính.', 'warning')} />
        <BigButton hero kind="ok" glyph="✅" label="Về màn hình chính" onPress={onBack} />
      </ScrollView>
    </View>
  );
}

function Section({ title, lines, pairs, warn }:
  { title: string; lines?: string[]; pairs?: Array<[string, string]>; warn?: boolean }) {
  return (
    <View style={styles.section}>
      <Text style={[styles.sectionTitle, warn && { color: colors.critical }]} accessibilityRole="header">
        {title}
      </Text>
      {(lines ?? []).map((l, i) => (
        <Text key={i} style={styles.line} accessibilityLabel={l}>{warn ? '✕ ' : '• '}{l}</Text>
      ))}
      {(pairs ?? []).map(([k, v], i) => (
        <View key={i} style={styles.pairRow}>
          <Text style={styles.pairKey}>{k}</Text>
          <Text style={styles.line}>{v}</Text>
        </View>
      ))}
    </View>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1, backgroundColor: colors.bg },
  body: { padding: space.l, gap: space.m, paddingBottom: 70 },
  h1: { color: colors.fg, fontSize: text.title, fontWeight: '900' },
  section: { gap: space.xs, paddingVertical: space.s, borderTopWidth: 1, borderColor: colors.border },
  sectionTitle: { color: colors.info, fontSize: text.small, fontWeight: '900', letterSpacing: 1, marginTop: space.s },
  line: { color: colors.fg, fontSize: text.body, lineHeight: text.body + 8 },
  pairRow: { flexDirection: 'row', alignItems: 'flex-start', gap: space.s, paddingVertical: space.xs,
    backgroundColor: colors.bgElevated, borderRadius: radius, padding: space.s },
  pairKey: { color: colors.warning, fontSize: text.body, fontWeight: '800', minWidth: 120 },
});
