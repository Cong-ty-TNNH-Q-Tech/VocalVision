/** Màn hình miễn trừ trách nhiệm - hiện MỘT lần, bắt buộc xác nhận.
 *
 *  Lý do tồn tại: đây là thiết bị hỗ trợ an toàn. Nếu người dùng hiểu nhầm rằng
 *  app thay được gậy trắng thì app trở nên nguy hiểm. Vì vậy:
 *   - nội dung được đọc to tự động (người khiếm thị không cần đọc chữ),
 *   - nút xác nhận to, có label rõ, không có nút "bỏ qua".
 */
import { useEffect } from 'react';
import { ScrollView, StyleSheet, Text, View } from 'react-native';

import { voice } from '../services/speech';
import { BigButton } from '../ui/controls';
import { colors, space, text } from '../ui/theme';

const LINES = [
  'ObjectGuard là ứng dụng HỖ TRỢ nhận biết, không phải thiết bị đảm bảo an toàn.',
  'Ứng dụng có thể KHÔNG thấy: vật trong bóng tối, mặt kính, vật nhỏ hơn 20 cm, vật ở quá xa.',
  'Ứng dụng có thể BÁO SAI: một cái cột bị đọc thành người, một tấm biển bị đọc thành xe.',
  'Gậy trắng và chó dẫn đường vẫn là công cụ chính. Đừng bỏ chúng vì app này.',
  'Khi app im lặng, điều đó KHÔNG có nghĩa là đường an toàn.',
];

export function ConsentScreen({ onAccept }: { onAccept: () => void }) {
  useEffect(() => {
    // đọc chậm từng dòng, gộp thành một câu để TalkBack không nói chồng
    const t = setTimeout(() => {
      voice.configure({ language: 'vi', rate: 0.95, enabled: true });
      voice.speakNow('Chú ý. Ứng dụng này chỉ hỗ trợ nhận biết, không đảm bảo an toàn.'
        + ' Gậy trắng vẫn là công cụ chính của bạn. Hãy luôn cầm gậy khi đi.', 'warning');
    }, 350);
    return () => clearTimeout(t);
  }, []);

  return (
    <View style={styles.root}>
      <ScrollView contentContainerStyle={styles.body}>
        <Text style={styles.title} accessibilityRole="header">
          ⚠️ ĐỌC NGHE TRƯỚC KHI DÙNG
        </Text>
        {LINES.map((l, i) => (
          <View key={i} style={styles.item}>
            <Text style={styles.bullet}>{i + 1}</Text>
            <Text style={styles.line} accessibilityLabel={l}>{l}</Text>
          </View>
        ))}
        <View style={styles.spacer} />
        <BigButton
          hero kind="ok" glyph="✅" label="Tôi hiểu và đồng ý"
          hint="Mở màn hình chính của ứng dụng"
          onPress={onAccept}
        />
        <Text style={styles.note}>
          Bạn có thể nghe lại nội dung này bất cứ lúc nào ở màn Hướng dẫn.
        </Text>
      </ScrollView>
    </View>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1, backgroundColor: colors.bg },
  body: { padding: space.l, gap: space.m, paddingBottom: 60 },
  title: { color: colors.warning, fontSize: text.title, fontWeight: '900', marginBottom: space.s },
  item: { flexDirection: 'row', alignItems: 'flex-start', gap: space.s },
  bullet: {
    color: colors.fg, fontSize: text.body, fontWeight: '900', minWidth: 34, height: 34,
    textAlign: 'center', borderRadius: 17, backgroundColor: colors.bgElevated,
    paddingTop: 4, borderWidth: 1, borderColor: colors.border,
  },
  line: { flex: 1, color: colors.fg, fontSize: text.body, lineHeight: text.body + 10 },
  spacer: { height: space.m },
  note: { color: colors.fgMuted, fontSize: text.small, marginTop: space.m },
});
