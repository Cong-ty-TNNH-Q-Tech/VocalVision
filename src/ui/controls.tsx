/** Các control chạm cỡ lớn - nền tảng cho mọi màn hình.
 *
 *  Mọi thứ ở đây đều phải: (a) cao >= 64 dp, (b) có accessibilityLabel ngắn gọn,
 *  (c) có accessibilityHint giải thích hậu quả khi bấm.
 */
import { Pressable, StyleSheet, Text, View } from 'react-native';

import { colors, radius, space, text, touch } from './theme';

export interface BigButtonProps {
  label: string;
  onPress: () => void;
  hint?: string;
  kind?: 'primary' | 'danger' | 'ghost' | 'ok';
  glyph?: string;
  disabled?: boolean;
  /** cao hơn bình thường cho nút quan trọng nhất màn hình */
  hero?: boolean;
}

const BG: Record<string, string> = {
  primary: colors.touchPrimary,
  danger: colors.touchDanger,
  ghost: colors.bgElevated,
  ok: '#12401F',
};

export function BigButton({ label, onPress, hint, kind = 'ghost', glyph, disabled, hero }: BigButtonProps) {
  return (
    <Pressable
      accessibilityRole="button"
      accessibilityLabel={glyph ? `${glyph}. ${label}` : label}
      accessibilityHint={hint}
      accessibilityState={{ disabled: !!disabled }}
      disabled={disabled}
      onPress={onPress}
      style={({ pressed }) => [
        styles.btn,
        { backgroundColor: BG[kind], minHeight: hero ? touch.big : touch.min },
        pressed && styles.pressed,
        disabled && styles.disabled,
      ]}
    >
      {glyph ? <Text style={styles.glyph}>{glyph}</Text> : null}
      <Text style={[styles.btnLabel, hero && styles.heroLabel]} numberOfLines={2}>{label}</Text>
    </Pressable>
  );
}

export interface RowProps {
  label: string;
  value?: string;
  hint?: string;
}

export function ToggleRow({ label, value, hint, on, onChange }: RowProps & { on: boolean; onChange: (v: boolean) => void }) {
  return (
    <Pressable
      accessibilityRole="switch"
      accessibilityLabel={label}
      accessibilityHint={hint}
      accessibilityValue={{ text: on ? 'bật' : 'tắt' }}
      accessibilityState={{ checked: on }}
      onPress={() => onChange(!on)}
      style={({ pressed }) => [styles.row, pressed && styles.pressed]}
    >
      <View style={styles.rowText}>
        <Text style={styles.rowLabel}>{label}</Text>
        {value ? <Text style={styles.rowValue}>{value}</Text> : null}
      </View>
      <View style={[styles.switch, on && styles.switchOn]}>
        <Text style={styles.switchText}>{on ? 'BẬT' : 'TẮT'}</Text>
      </View>
    </Pressable>
  );
}

export interface SegmentedProps extends RowProps {
  options: { value: string; label: string }[];
  selected: string;
  onSelect: (v: string) => void;
}

/** Chọn 1 trong vài phương án - dùng nút to thay vì slider vì dễ chạm nhầm. */
export function SegmentedRow({ label, hint, options, selected, onSelect }: SegmentedProps) {
  return (
    <View style={styles.segmentWrap} accessibilityLabel={label} accessibilityRole="summary">
      <Text style={styles.rowLabel}>{label}</Text>
      <View style={styles.segmentRow}>
        {options.map(o => {
          const on = o.value === selected;
          return (
            <Pressable
              key={o.value}
              accessibilityRole="radio"
              accessibilityLabel={`${label}: ${o.label}`}
              accessibilityHint={hint}
              accessibilityState={{ selected: on }}
              onPress={() => onSelect(o.value)}
              style={({ pressed }) => [styles.segment, on && styles.segmentOn, pressed && styles.pressed]}
            >
              <Text style={[styles.segmentText, on && styles.segmentTextOn]}>{on ? `● ${o.label}` : o.label}</Text>
            </Pressable>
          );
        })}
      </View>
    </View>
  );
}

/** Tăng giảm một giá trị số (tốc độ nói, nhịp chụp, khoảng cách hiệu chuẩn...). */
export function StepperRow({ label, hint, value, display, onStep, min, max, step }:
  { label: string; hint?: string; value: number; display: string;
    onStep: (delta: number) => void; min: number; max: number; step: number }) {
  const atMin = value <= min + 1e-9;
  const atMax = value >= max - 1e-9;
  return (
    <View style={styles.row}>
      <View style={styles.rowText}>
        <Text style={styles.rowLabel}>{label}</Text>
        <Text style={styles.rowValue} accessibilityLabel={`${label}: ${display}`}>{display}</Text>
      </View>
      <View style={styles.stepperGroup}>
        <Pressable
          accessibilityRole="button" accessibilityLabel={`Giảm ${label}`} accessibilityHint={hint}
          disabled={atMin} onPress={() => onStep(-step)}
          style={({ pressed }) => [styles.stepper, pressed && styles.pressed, atMin && styles.disabled]}
        ><Text style={styles.stepperText}>−</Text></Pressable>
        <Pressable
          accessibilityRole="button" accessibilityLabel={`Tăng ${label}`} accessibilityHint={hint}
          disabled={atMax} onPress={() => onStep(step)}
          style={({ pressed }) => [styles.stepper, pressed && styles.pressed, atMax && styles.disabled]}
        ><Text style={styles.stepperText}>+</Text></Pressable>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  btn: {
    borderRadius: radius, borderWidth: 2, borderColor: colors.border,
    alignItems: 'center', justifyContent: 'center', paddingHorizontal: space.m,
    flexDirection: 'row', flexWrap: 'wrap',
  },
  pressed: { opacity: 0.75, transform: [{ scale: 0.99 }] },
  disabled: { opacity: 0.4 },
  glyph: { fontSize: text.title, marginRight: space.s, color: colors.fg },
  btnLabel: { color: colors.fg, fontSize: text.body, fontWeight: '700', textAlign: 'center' },
  heroLabel: { fontSize: text.hero },

  row: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    minHeight: touch.min, paddingHorizontal: space.m, paddingVertical: space.s,
    borderRadius: radius, backgroundColor: colors.bgElevated, borderColor: colors.border, borderWidth: 1,
  },
  rowText: { flex: 1, paddingRight: space.s },
  rowLabel: { color: colors.fg, fontSize: text.label, fontWeight: '700' },
  rowValue: { color: colors.fgMuted, fontSize: text.small, marginTop: 2 },
  switch: {
    minWidth: 76, paddingVertical: space.s, paddingHorizontal: space.s, borderRadius: radius,
    backgroundColor: colors.bgInput, alignItems: 'center', borderWidth: 1, borderColor: colors.border,
  },
  switchOn: { backgroundColor: colors.touchPrimary, borderColor: colors.info },
  switchText: { color: colors.fg, fontWeight: '800', fontSize: text.small },

  segmentWrap: { paddingVertical: space.s },
  segmentRow: { flexDirection: 'row', flexWrap: 'wrap', marginTop: space.xs, gap: space.s },
  segment: {
    minHeight: touch.min, minWidth: 96, paddingHorizontal: space.m, borderRadius: radius,
    alignItems: 'center', justifyContent: 'center', backgroundColor: colors.bgElevated,
    borderWidth: 1, borderColor: colors.border,
  },
  segmentOn: { backgroundColor: colors.touchPrimary, borderColor: colors.info, borderWidth: 2 },
  segmentText: { color: colors.fgMuted, fontSize: text.label },
  segmentTextOn: { color: colors.fg, fontWeight: '800' },

  stepperGroup: { flexDirection: 'row', gap: space.s },
  stepper: {
    width: touch.min, height: touch.min, borderRadius: radius, alignItems: 'center', justifyContent: 'center',
    backgroundColor: colors.bgInput, borderWidth: 1, borderColor: colors.border,
  },
  stepperText: { color: colors.fg, fontSize: text.hero, fontWeight: '800', lineHeight: text.hero + 6 },
});
