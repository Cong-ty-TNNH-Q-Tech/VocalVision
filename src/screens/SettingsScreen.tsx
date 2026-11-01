/** Màn hình Cài đặt - mọi thứ đều là nút to, không slider, không menu ẩn.
 *
 *  Chia khối để người dùng dùng mũi tên TalkBack đi từng mục:
 *   Máy chủ → Âm thanh → Quét hình → Nghiệp vụ → Hiệu chuẩn → Danh mục vật.
 */
import { CameraView } from 'expo-camera';
import { useCallback, useEffect, useRef, useState } from 'react';
import { ScrollView, StyleSheet, Text, TextInput, View } from 'react-native';

import { GuardApi } from '../services/api';
import { CameraHandle } from '../engine/frameSource';
import { earcons } from '../services/earcon';
import { voice } from '../services/speech';
import { wipeAll } from '../services/storage';
import { AppConfig, CatalogClass, ServerPrefs, Sensitivity, Verbosity, Language } from '../types';
import { BigButton, SegmentedRow, StepperRow, ToggleRow } from '../ui/controls';
import { colors, radius, space, text, touch } from '../ui/theme';

interface Props {
  config: AppConfig;
  prefs: ServerPrefs;
  onConfig: (patch: Partial<AppConfig>) => void;
  onPrefs: (patch: Partial<ServerPrefs>) => void;
  onBack: () => void;
  onWiped: () => void;
}

export function SettingsScreen({ config, prefs, onConfig, onPrefs, onBack, onWiped }: Props) {
  const api = new GuardApi(GuardApi.normalizeBase(config.serverUrl));
  const [urlDraft, setUrlDraft] = useState(config.serverUrl);
  const [catalog, setCatalog] = useState<CatalogClass[] | null>(null);
  const [catalogError, setCatalogError] = useState('');
  const [selected, setSelected] = useState<Set<string>>(new Set(prefs.enabledKeys));
  const [calibDistance, setCalibDistance] = useState(3.0);
  const [calibMsg, setCalibMsg] = useState('Chưa hiệu chuẩn. Đứng cách một người thật đúng khoảng cách này rồi bấm nút.');
  const [netMsg, setNetMsg] = useState('');
  const [checking, setChecking] = useState(false);
  const cameraRef = useRef<CameraView | null>(null);

  useEffect(() => {
    let alive = true;
    api.catalog()
      .then(c => {
        if (!alive) return;
        setCatalog(c.classes);
        setSelected(prev => (prev.size ? prev : new Set(c.default_enabled)));
        setCatalogError('');
      })
      .catch(e => alive && setCatalogError(`Không lấy được danh mục: ${(e as Error).message}`));
    return () => { alive = false; };
  }, [api]);

  const saveUrl = useCallback(() => {
    const next = GuardApi.normalizeBase(urlDraft);
    onConfig({ serverUrl: next });
    voice.speakNow(`Đã lưu địa chỉ máy chủ ${next}`, 'info');
  }, [onConfig, urlDraft]);

  /** Kiểm tra ngay địa chỉ đang gõ (chưa lưu) để người dùng không phải đoán sai ở đâu. */
  const testUrl = useCallback(async () => {
    setChecking(true);
    setNetMsg('Đang gọi máy chủ…');
    const target = new GuardApi(GuardApi.normalizeBase(urlDraft));
    try {
      const h = await target.health();
      setNetMsg(`Sẵn sàng · ${h.detector} · ${Math.round(h.avg_infer_ms)} ms/khung · ${h.device}`);
      voice.speakNow(`Máy chủ sẵn sàng. ${h.detector}, ${Math.round(h.avg_infer_ms)} mili giây mỗi khung hình.`, 'info');
    } catch (err) {
      setNetMsg(`Không gọi được: ${(err as Error).message}`);
      voice.speakNow(`Không gọi được máy chủ: ${(err as Error).message}`, 'warning');
    } finally {
      setChecking(false);
    }
  }, [urlDraft]);

  const toggleClass = (key: string) => {
    const next = new Set(selected);
    if (next.has(key)) next.delete(key); else next.add(key);
    setSelected(next);
    onPrefs({ enabledKeys: [...next] });
  };

  const calibrate = useCallback(async () => {
    const camera = cameraRef.current as unknown as CameraHandle | null;
    if (!camera) { setCalibMsg('Camera chưa sẵn sàng, hãy quay lại thử sau'); return; }
    setCalibMsg('Đang phân tích…');
    try {
      const shot = await camera.takePictureAsync({ quality: 0.5, base64: true });
      const frame = typeof shot === 'string' ? null : shot?.base64 ? { base64: shot.base64 } : null;
      if (!frame) { setCalibMsg('Không chụp được ảnh'); return; }
      const res = await api.calibrate({ distanceM: calibDistance, frame });
      setCalibMsg(res.message);
      voice.speakNow(res.ok ? `Hiệu chuẩn xong. ${res.message}` : `Hiệu chuẩn thất bại. ${res.message}`, res.ok ? 'info' : 'warning');
    } catch (err) {
      setCalibMsg(`Lỗi: ${(err as Error).message}`);
    }
  }, [api, calibDistance]);

  return (
    <View style={styles.root}>
      <ScrollView contentContainerStyle={styles.body} keyboardShouldPersistTaps="handled">
        <Text style={styles.h1} accessibilityRole="header">⚙️ Cài đặt</Text>

        {/* ---------------------------------------------------------------- máy chủ */}
        <View style={styles.section}>
          <Text style={styles.sectionTitle}>MÁY CHỦ</Text>
          <TextInput
            value={urlDraft} onChangeText={setUrlDraft}
            placeholder="http://192.168.1.10:8000"
            placeholderTextColor={colors.fgMuted}
            autoCapitalize="none" autoCorrect={false} keyboardType="url"
            style={styles.input} accessibilityLabel="Địa chỉ máy chủ"
          />
          <Text style={styles.help}>
            Chạy 'python run.py' ở máy tính rồi nhập IP LAN hiện trên màn hình console.
          </Text>
          <BigButton kind="primary" glyph="💾" label="Lưu địa chỉ" hint="Áp dụng ngay cho phiên tới" onPress={saveUrl} />
          <BigButton kind="ghost" glyph="🔌" label={checking ? 'Đang kiểm tra…' : 'Kiểm tra máy chủ'}
            hint="Gọi thử /health bằng địa chỉ đang gõ, đọc to kết quả" disabled={checking}
            onPress={() => void testUrl()} />
          {netMsg ? <Text style={styles.help} accessibilityLiveRegion="polite">{netMsg}</Text> : null}
        </View>

        {/* ---------------------------------------------------------------- âm thanh */}
        <View style={styles.section}>
          <Text style={styles.sectionTitle}>ÂM THANH</Text>
          <SegmentedRow label="Ngôn ngữ đọc" selected={prefs.language}
            options={[{ value: 'vi', label: 'Tiếng Việt' }, { value: 'en', label: 'English' }]}
            onSelect={v => { onPrefs({ language: v as Language }); voice.configure({ language: v as Language }); }} />
          <StepperRow label="Tốc độ đọc" value={config.speechRate} display={`${config.speechRate.toFixed(2)}×`}
            min={0.6} max={1.6} step={0.1} hint="Tăng nếu muốn nghe nhanh, giảm nếu nghe không kịp"
            onStep={d => onConfig({ speechRate: +(config.speechRate + d).toFixed(2) })} />
          <StepperRow label="Cao độ giọng" value={config.speechPitch} display={config.speechPitch.toFixed(2)}
            min={0.5} max={1.8} step={0.1} onStep={d => onConfig({ speechPitch: +(config.speechPitch + d).toFixed(2) })} />
          <ToggleRow label="Âm báo trước khi đọc" on={config.useEarcon}
            hint="Bíp một tiếng ngắn cho biết mức nguy hiểm rồi mới đọc câu"
            onChange={v => { onConfig({ useEarcon: v }); earcons.configure(v); }} />
          <ToggleRow label="Rung theo cảnh báo" on={config.useHaptics}
            hint="Rung 3 nhịp khi nguy cấp" onChange={v => onConfig({ useHaptics: v })} />
          <ToggleRow label="Cắt ngang khi nguy cấp" on={config.interruptOnCritical}
            hint="Dừng câu đang đọc để đọc ngay cảnh báo dừng lại" onChange={v => onConfig({ interruptOnCritical: v })} />
          <BigButton kind="ghost" glyph="🔊" label="Thử giọng đọc"
            hint="Đọc một câu mẫu"
            onPress={() => voice.speakNow(prefs.language === 'vi'
              ? 'Thử. Cẩn thận. Người phía trước, cách hai bước.'
              : 'Test. Caution. Person ahead, two steps away.', 'warning')} />
        </View>

        {/* ---------------------------------------------------------------- quét hình */}
        <View style={styles.section}>
          <Text style={styles.sectionTitle}>QUÉT HÌNH</Text>
          <SegmentedRow label="Nhịp gửi ảnh" selected={String(config.capturePeriodMs)}
            hint="Ngắn hơn thì nhạy hơn nhưng tốn pin và mạng"
            options={[{ value: '300', label: '0.3s' }, { value: '500', label: '0.5s' }, { value: '800', label: '0.8s' }, { value: '1200', label: '1.2s' }]}
            onSelect={v => onConfig({ capturePeriodMs: Number(v) })} />
          <StepperRow label="Chất lượng ảnh" value={config.jpegQuality} display={`${Math.round(config.jpegQuality * 100)}%`}
            min={0.2} max={0.9} step={0.05} hint="Ảnh nhỏ hơn gửi nhanh hơn nhưng nhận diện kém hơn"
            onStep={d => onConfig({ jpegQuality: +Math.min(0.9, Math.max(0.2, config.jpegQuality + d)).toFixed(2) })} />
        </View>

        {/* ---------------------------------------------------------------- nghiệp vụ */}
        <View style={styles.section}>
          <Text style={styles.sectionTitle}>MỨC CẢNH BÁO</Text>
          <SegmentedRow label="Lượng thông tin đọc" selected={prefs.verbosity}
            options={[{ value: 'minimal', label: 'Tối thiểu' }, { value: 'standard', label: 'Vừa' }, { value: 'detailed', label: 'Chi tiết' }]}
            onSelect={v => onPrefs({ verbosity: v as Verbosity })} />
          <SegmentedRow label="Độ nhạy" selected={prefs.sensitivity}
            options={[{ value: 'low', label: 'Thấp' }, { value: 'medium', label: 'Vừa' }, { value: 'high', label: 'Cao' }]}
            onSelect={v => onPrefs({ sensitivity: v as Sensitivity })} />
        </View>

        {/* ---------------------------------------------------------------- hiệu chuẩn */}
        <View style={styles.section}>
          <Text style={styles.sectionTitle}>HIỆU CHUẨN KHOẢNG CÁCH</Text>
          <View style={styles.calibBox}>
            <CameraView ref={cameraRef} style={StyleSheet.absoluteFill} />
          </View>
          <StepperRow label="Khoảng cách tới người mẫu" value={calibDistance} display={`${calibDistance.toFixed(1)} m`}
            min={1} max={6} step={0.5} hint="Dùng thước dây hoặc bước chân đã biết"
            onStep={d => setCalibDistance(v => Math.min(6, Math.max(1, +(v + d).toFixed(1))))} />
          <BigButton kind="ghost" glyph="📐" label="Chụp và hiệu chuẩn"
            hint="Máy chủ giải tiêu cự từ chiều cao người trong ảnh" onPress={() => void calibrate()} />
          <Text style={styles.help} accessibilityLabel={`Kết quả hiệu chuẩn: ${calibMsg}`}>{calibMsg}</Text>
        </View>

        {/* ---------------------------------------------------------------- danh mục */}
        <View style={styles.section}>
          <Text style={styles.sectionTitle}>VẬT CẦN CẢNH BÁO</Text>
          {catalogError ? <Text style={styles.warn}>{catalogError}</Text> : null}
          {!catalog && !catalogError ? <Text style={styles.help}>Đang tải danh mục từ máy chủ…</Text> : null}
          {catalog?.map(c => (
            <ToggleRow key={c.key} label={c.name} value={`${Math.round(c.danger * 100)}% nguy hiểm`}
              on={selected.has(c.key)} onChange={() => toggleClass(c.key)}
              hint={`Nhóm ${c.group}${c.overhead ? ', vật trên cao' : ''}${c.low ? ', vật thấp' : ''}`} />
          ))}
          <Text style={styles.help}>
            Tắt bớt vật ít nguy hiểm (ghế, chậu cây) giúp app đỡ nói lộn xộn ngoài đường đông.
          </Text>
        </View>

        <View style={styles.footer}>
          <BigButton hero kind="ok" glyph="✅" label="XONG" hint="Quay lại màn hình chính" onPress={onBack} />
          <BigButton kind="danger" glyph="🧹" label="Xoá toàn bộ cài đặt"
            hint="Đưa mọi tuỳ chọn về mặc định"
            onPress={async () => { await wipeAll(); onWiped(); }} />
        </View>
      </ScrollView>
    </View>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1, backgroundColor: colors.bg },
  body: { padding: space.l, gap: space.m, paddingBottom: 70 },
  h1: { color: colors.fg, fontSize: text.title, fontWeight: '900' },
  section: { gap: space.s, paddingVertical: space.s, borderTopWidth: 1, borderColor: colors.border },
  sectionTitle: { color: colors.info, fontSize: text.small, fontWeight: '900', letterSpacing: 1, marginTop: space.s },
  input: {
    minHeight: touch.min, borderRadius: radius, backgroundColor: colors.bgInput, color: colors.fg,
    fontSize: text.label, paddingHorizontal: space.m, borderWidth: 1, borderColor: colors.border,
  },
  help: { color: colors.fgMuted, fontSize: text.small, lineHeight: text.small + 8 },
  warn: { color: colors.critical, fontSize: text.small },
  calibBox: {
    height: 150, borderRadius: radius, overflow: 'hidden', backgroundColor: colors.bgElevated,
    borderWidth: 1, borderColor: colors.border,
  },
  footer: { gap: space.s, marginTop: space.l },
});
