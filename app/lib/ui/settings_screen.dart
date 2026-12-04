/// Màn hình cài đặt phân nhóm khoa học: Âm thanh & Giọng nói, Thị giác & Cảnh phố, Phím cứng & Tiện ích.
///
/// Mọi thay đổi đều có xác nhận bằng LỜI và PHẢN HỒI THỊ GIÁC (SnackBar / Haptic),
/// giúp cả người khiếm thị dùng TalkBack lẫn người kiểm thử đều thấy rõ tác dụng
/// ngay lập tức khi ấn bất kỳ nút nào.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/guard_controller.dart';
import '../app/settings_store.dart';
import '../engine/class_spec.dart';
import '../engine/settings.dart';
import '../tts/hybrid_synthesizer.dart';
import '../vision/low_light.dart';
import 'copy.dart';
import 'kit.dart';

enum _SettingsTab { all, audio, vision, controls }

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.controller});

  final GuardController controller;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late double _speed = widget.controller.speech.speed.clamp(0.5, 1.4);
  bool _classesOpen = false;
  bool _isDraggingSlider = false;
  _SettingsTab _tab = _SettingsTab.all;

  GuardController get c => widget.controller;

  void _say(String text) {
    HapticFeedback.lightImpact();
    c.speech.announce(text);
  }

  void _notify(String message) {
    if (!mounted) return;
    final p = Tone.of(context);
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(Icons.check_circle_rounded, color: p.accent, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  color: p.fg,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        backgroundColor: p.surfaceRaised,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: p.accent, width: 1.5),
        ),
        duration: const Duration(milliseconds: 1800),
      ),
    );
  }

  /// Đổi một trường trong GuardSettings rồi báo lại bằng lời và SnackBar.
  Future<void> _update(
    GuardSettings Function(GuardSettings s) f,
    String spoken, {
    String? visual,
  }) async {
    await c.applySettings(f(c.settings));
    if (!mounted) return;
    _say(spoken);
    _notify(visual ?? spoken);
  }

  Future<void> _applySpeed(double next, {bool speakSample = true}) async {
    final clamped = (next * 20).round() / 20.0; // làm tròn bậc 0.05
    final safe = clamped.clamp(0.5, 1.4);
    if (!mounted) return;
    setState(() => _speed = safe);
    await c.setSpeechSpeed(safe);
    if (!mounted) return;
    _notify('Đã đổi tốc độ đọc: ${safe.toStringAsFixed(2)}x (${_speedTag(safe)})');
    if (speakSample) {
      _say('Cẩn thận. Người phía trước, cách hai bước.');
    }
  }

  static String _speedTag(double s) {
    if (s <= 0.60) return 'rất chậm';
    if (s <= 0.78) return 'chậm rõ chữ';
    if (s <= 0.92) return 'vừa phải';
    if (s <= 1.08) return 'chuẩn';
    return 'nhanh';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) {
      final p = Tone.of(context);
      if (!_isDraggingSlider) {
        _speed = c.speech.speed.clamp(0.5, 1.4);
      }
      final showAudio = _tab == _SettingsTab.all || _tab == _SettingsTab.audio;
      final showVision = _tab == _SettingsTab.all || _tab == _SettingsTab.vision;
      final showControls = _tab == _SettingsTab.all || _tab == _SettingsTab.controls;
      return Scaffold(
      appBar: const TopBar(title: 'Cài đặt'),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 32),
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final (tab, label, icon) in const [
                    (_SettingsTab.all, 'Tất cả', Icons.apps_rounded),
                    (_SettingsTab.audio, 'Âm thanh', Icons.volume_up_rounded),
                    (_SettingsTab.vision, 'Thị giác', Icons.visibility_rounded),
                    (_SettingsTab.controls, 'Tiện ích', Icons.tune_rounded),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: _FilterTabChip(
                        label: label,
                        icon: icon,
                        selected: _tab == tab,
                        onTap: () => setState(() => _tab = tab),
                      ),
                    ),
                ],
              ),
            ),
            if (showAudio) ...[
            // ==========================================
            // NHÓM 1: ÂM THANH & GIỌNG NÓI
            // ==========================================
            const SectionTitle('Âm thanh & Giọng nói', icon: Icons.record_voice_over_rounded),
            BigSwitchRow(
              label: c.speech.muted ? 'Đang tắt tiếng' : 'Đang bật tiếng',
              hint: 'Tắt tiếng thì app chỉ rung cảnh báo',
              value: !c.speech.muted,
              onChanged: (v) {
                if (v != !c.speech.muted) {
                  c.toggleMute();
                  _notify(v ? 'Đã bật tiếng cảnh báo.' : 'Đã tắt tiếng (chỉ rung).');
                }
              },
            ),
            const SizedBox(height: 6),
            _speedSlider(p),
            const SizedBox(height: 10),
            BigButton(
              label: 'Nghe thử giọng đọc',
              hint: 'Đọc câu cảnh báo mẫu ở tốc độ hiện tại',
              icon: Icons.volume_up_rounded,
              color: p.surface,
              filled: false,
              onTap: () {
                _say('Cẩn thận. Người phía trước, cách hai bước. Dừng lại. Xe máy đang tới rất nhanh.');
                _notify('Đang phát câu cảnh báo mẫu...');
              },
            ),
            const SizedBox(height: 8),
            BigSwitchRow(
              label: 'Radar Sonar 3D trước lời nói',
              hint: 'Định vị hướng Trái / Giữa / Phải bằng âm thanh vòm Binaural',
              value: c.speech.spatialAudio,
              onChanged: (v) async {
                await c.setSpatialAudio(v);
                _notify(v ? 'Đã bật Radar Sonar 3D.' : 'Đã tắt Radar Sonar 3D.');
                if (v) {
                  c.speech.announceSpatialPreview();
                } else {
                  _say('Đã tắt Radar Sonar 3D.');
                }
              },
            ),
            const SizedBox(height: 8),
            BigButton(
              label: 'Nghe thử Radar 3D (Trái - Giữa - Phải)',
              hint: 'Phát 3 cảnh báo mẫu từ tai trái, chính diện và tai phải',
              icon: Icons.headphones_rounded,
              color: p.surface,
              filled: false,
              onTap: () {
                c.speech.announceSpatialPreview();
                _notify('Đang phát 3 cảnh báo mẫu Trái - Giữa - Phải...');
              },
            ),
            const SizedBox(height: 12),
            const SectionTitle('Bộ máy giọng đọc (FE)', icon: Icons.graphic_eq_rounded),
            for (final mode in TtsEngineMode.values)
              ChoiceRow(
                label: ttsEngineModeLabel[mode.name] ?? mode.name,
                hint: _engineHint(mode),
                selected: c.speech.engineMode == mode,
                onTap: () async {
                  await c.setTtsEngine(mode);
                  _say(
                    'Cẩn thận. Người phía trước, cách hai bước. Dừng lại. Xe máy đang tới rất nhanh.',
                  );
                  _notify('Đã chọn: ${ttsEngineModeLabel[mode.name] ?? mode.name}');
                },
              ),
            const SectionTitle('Ngôn ngữ cảnh báo', icon: Icons.translate_rounded),
            for (final e in languageLabel.entries)
              ChoiceRow(
                label: e.value,
                selected: c.settings.language == e.key,
                onTap: () => _update(
                  (s) => s.copyWith(language: e.key),
                  'Cẩn thận. Người phía trước, cách hai bước.',
                  visual: 'Ngôn ngữ: ${e.value}',
                ),
              ),
            ],
            if (showVision) ...[
            // ==========================================
            // NHÓM 2: THỊ GIÁC & CẢNH PHỐ
            // ==========================================
            const SectionTitle('Thị giác & Cảnh phố', icon: Icons.traffic_rounded),
            ChoiceRow(
              label: 'YOLO26m — Chuẩn xác cao (80 lớp COCO - Khuyến nghị)',
              hint: 'Mô hình thế hệ mới độ chính xác vượt trội cho người, xe cộ, chướng ngại vật ngoài đường',
              selected: c.store.visionModel == 'coco',
              onTap: () async {
                await c.setVisionModel('coco');
                _say('Đã chọn mô hình chuẩn xác cao tám mươi lớp.');
                _notify('Đã chọn: YOLO26m (80 lớp COCO)');
              },
            ),
            ChoiceRow(
              label: 'YOLO26s — Mở rộng (365 lớp Objects365)',
              hint: 'Nhận diện thêm nhiều đồ dùng hằng ngày: điện thoại, laptop, bàn phím, cốc chén, chìa khoá...',
              selected: c.store.visionModel == 'o365',
              onTap: () async {
                await c.setVisionModel('o365');
                _say('Đã chọn mô hình mở rộng ba trăm sáu mươi lăm lớp.');
                _notify('Đã chọn: YOLO26s (365 lớp Objects365)');
              },
            ),
            ChoiceRow(
              label: 'YOLO26m-VN — Đường phố Việt Nam (86 lớp)',
              hint: c.vnModelAvailable
                  ? 'Bổ sung 6 vật cản VN: cầu thang, ổ gà, cột điện, cọc tiêu, rào chắn, cửa kính'
                  : 'Bổ sung cầu thang, ổ gà, cột điện, cọc tiêu, rào chắn, cửa kính (dùng tạm COCO 80 nếu chưa chép yolo26m_vn.onnx)',
              selected: c.store.visionModel == 'vn',
              onTap: () async {
                await c.setVisionModel('vn');
                _say('Đã chọn mô hình đường phố Việt Nam tám mươi sáu lớp.');
                _notify(
                  c.vnModelAvailable
                      ? 'Đã chọn: YOLO26m-VN (86 lớp)'
                      : 'Đã bật hồ sơ 86 lớp VN (chờ file yolo26m_vn.onnx)',
                );
              },
            ),
            BigSwitchRow(
              label: 'Ước lượng độ sâu (Depth Anything V2)',
              hint: 'Phát hiện tường, hố sâu, bậc xuống, cửa kính và đo khoảng cách chuẩn hơn',
              value: c.store.depthAssist,
              onChanged: (v) async {
                await c.setDepthAssist(v);
                final spoken = v
                    ? 'Đã bật ước lượng độ sâu Depth Anything V2.'
                    : 'Đã tắt ước lượng độ sâu.';
                _say(spoken);
                _notify(spoken);
              },
            ),
            BigSwitchRow(
              label: 'Báo đèn giao thông và vạch qua đường',
              hint: 'Chỉ là gợi ý, có thể nhầm. Luôn nghe xe trước khi qua đường',
              value: c.store.streetScene,
              onChanged: (v) async {
                await c.setStreetScene(v);
                _say(v ? 'Đã bật báo đèn giao thông.' : 'Đã tắt báo đèn giao thông.');
                _notify(v ? 'Đã bật báo đèn giao thông.' : 'Đã tắt báo đèn giao thông.');
              },
            ),
            const SectionTitle('Đèn Flash trợ sáng ban đêm', icon: Icons.flash_auto_rounded),
            for (final m in TorchMode.values)
              ChoiceRow(
                label: _torchModeLabel(m),
                hint: _torchModeHint(m),
                selected: c.store.torchMode == m,
                onTap: () async {
                  await c.setTorchMode(m, announce: false);
                  final spoken = switch (m) {
                    TorchMode.auto => 'Đã đặt đèn trợ sáng tự động ban đêm.',
                    TorchMode.on => 'Đã bật luôn mở đèn flash.',
                    TorchMode.off => 'Đã tắt đèn flash.',
                  };
                  _say(spoken);
                  _notify(spoken);
                },
              ),
            const SectionTitle('Độ chi tiết', icon: Icons.layers_rounded),
            for (final e in verbosityLabel.entries)
              ChoiceRow(
                label: e.value,
                selected: c.settings.verbosity == e.key,
                onTap: () => _update(
                  (s) => s.copyWith(verbosity: e.key),
                  'Cẩn thận. Người phía trước, cách hai bước.',
                  visual: 'Độ chi tiết: ${e.value}',
                ),
              ),
            const SectionTitle('Độ nhạy', icon: Icons.radar_rounded),
            for (final e in sensitivityLabel.entries)
              ChoiceRow(
                label: e.value,
                selected: c.settings.sensitivity == e.key,
                hint: e.key == 'medium' ? null : _sensitivityHint(e.key),
                onTap: () => _update(
                  (s) => s.copyWith(sensitivity: e.key),
                  'Cẩn thận. Người phía trước, cách hai bước.',
                  visual: 'Độ nhạy: ${e.value}',
                ),
              ),
            const SectionTitle('Vật thể cần cảnh báo', icon: Icons.category_rounded),
            BigSwitchRow(
              label: 'Thay đổi danh sách vật thể',
              hint: '${c.settings.enabledKeys.length} / ${_candidates().length} đang bật',
              value: _classesOpen,
              onChanged: (v) {
                setState(() => _classesOpen = v);
                _notify(v ? 'Đã mở danh sách vật thể.' : 'Đã thu gọn danh sách vật thể.');
              },
            ),
            if (_classesOpen) ...[
              for (final spec in _candidates())
                BigSwitchRow(
                  label: spec.vi,
                  hint: spec.group == MotionGroup.moving ? 'vật di động' : 'vật tĩnh',
                  value: c.settings.enabledKeys.contains(spec.key),
                  onChanged: (v) => _update(
                    (s) {
                      final keys = s.enabledKeys.toSet();
                      if (v) {
                        keys.add(spec.key);
                      } else {
                        keys.remove(spec.key);
                      }
                      return s.copyWith(enabledKeys: keys.toList()..sort());
                    },
                    v ? 'Đã bật cảnh báo ${spec.vi}.' : 'Đã tắt cảnh báo ${spec.vi}.',
                    visual: v ? 'Đã bật cảnh báo ${spec.vi}.' : 'Đã tắt cảnh báo ${spec.vi}.',
                  ),
                ),
              const SizedBox(height: 8),
              BigButton(
                label: 'Trở về mặc định khuyến nghị',
                icon: Icons.restore_rounded,
                color: p.surface,
                filled: false,
                onTap: () => _update(
                  (s) => s.copyWith(enabledKeys: defaultEnabledKeysSnapshot()),
                  'Đã đặt lại cài đặt mặc định.',
                  visual: 'Đã bật lại danh sách vật thể khuyến nghị.',
                ),
              ),
            ],
            const SectionTitle('Camera khi đang đi', icon: Icons.camera_alt_rounded),
            for (final m in SourceMode.values)
              ChoiceRow(
                label: _sourceLabel(m),
                hint: m == SourceMode.auto
                    ? 'Điện thoại dùng camera, máy tính dùng ảnh mẫu'
                    : 'Có hiệu lực từ ca trực kế tiếp',
                selected: c.store.sourceMode == m,
                onTap: () async {
                  await c.setSourceMode(m);
                  _say('Cẩn thận. Người phía trước, cách hai bước.');
                  _notify('Nguồn: ${_sourceLabel(m)} (có hiệu lực từ ca sau).');
                },
              ),
            ],
            if (showControls) ...[
            // ==========================================
            // NHÓM 3: PHÍM CỨNG & TIỆN ÍCH
            // ==========================================
            const SectionTitle('Giao diện Sáng / Tối', icon: Icons.contrast_rounded),
            for (final (mode, label, hint) in const [
              (
                ThemeMode.system,
                'Theo hệ thống (Tự động)',
                'Tự đổi Sáng / Tối theo cài đặt của điện thoại',
              ),
              (
                ThemeMode.light,
                'Chế độ sáng (Nền sáng chữ đậm)',
                'Tương phản cao dễ nhìn ngoài trời nắng',
              ),
              (
                ThemeMode.dark,
                'Chế độ tối (Bảo vệ mắt, tiết kiệm pin OLED)',
                'Nền tối dịu mắt vào ban đêm và tiết kiệm pin',
              ),
            ])
              ChoiceRow(
                label: label,
                hint: hint,
                selected: c.themeMode == mode,
                onTap: () async {
                  await c.setThemeMode(mode, announce: false);
                  final spoken = switch (mode) {
                    ThemeMode.light => 'Đã chuyển sang giao diện sáng.',
                    ThemeMode.dark => 'Đã chuyển sang giao diện tối.',
                    ThemeMode.system => 'Đã đặt giao diện theo hệ thống.',
                  };
                  _say(spoken);
                  _notify(spoken);
                },
              ),
            const SectionTitle('Phím cứng & Tiện ích', icon: Icons.touch_app_rounded),
            BigSwitchRow(
              label: 'Tự động vào thẳng Canh đường khi mở app',
              hint: 'Mở app là quét ngay, không cần bấm nút Bắt đầu',
              value: c.store.autoStart,
              onChanged: (v) async {
                await c.setAutoStart(v);
                _say(v ? 'Đã bật tự động vào canh đường.' : 'Đã tắt tự động vào canh đường.');
                _notify(v ? 'Đã bật tự động vào canh đường.' : 'Đã tắt tự động vào canh đường.');
              },
            ),
            BigSwitchRow(
              label: 'Bấm đúp phím cứng Âm lượng',
              hint: 'Tăng âm lượng x2: Quét / Mô tả • Giảm âm lượng x2: Ra lệnh giọng nói',
              value: c.store.volumeShortcuts,
              onChanged: (v) async {
                await c.setVolumeShortcuts(v);
                _say(v ? 'Đã bật phím tắt âm lượng.' : 'Đã tắt phím tắt âm lượng.');
                _notify(v ? 'Đã bật phím tắt âm lượng.' : 'Đã tắt phím tắt âm lượng.');
              },
            ),
            BigSwitchRow(
              label: 'Tự động tối màn hình tiết kiệm pin',
              hint: 'Tự phủ màn hình đen sau 20 giây khi đang quét để tiết kiệm pin OLED và tránh chạm nhầm',
              value: c.store.autoPocketMode,
              onChanged: (v) async {
                await c.setAutoPocketMode(v);
                _say(
                  v
                      ? 'Đã bật tự động tối màn hình tiết kiệm pin.'
                      : 'Đã tắt tự động tối màn hình tiết kiệm pin.',
                );
                _notify(
                  v ? 'Đã bật tự động tối màn hình sau 20 giây.' : 'Đã tắt tự động tối màn hình.',
                );
              },
            ),
            const SizedBox(height: 8),
            BigButton(
              label: c.isListeningVoice ? 'Đang nghe lệnh... (bấm để dừng)' : 'Thử ra lệnh giọng nói',
              hint: 'Nói: "Bắt đầu", "Dừng lại", "Trước mặt có gì", "Đọc chậm", "Đọc nhanh"',
              icon: c.isListeningVoice ? Icons.mic_rounded : Icons.mic_none_rounded,
              color: c.isListeningVoice ? p.accent : p.surface,
              filled: c.isListeningVoice,
              onTap: () {
                c.toggleVoiceCommand();
                _notify(c.isListeningVoice ? 'Đã dừng nghe lệnh' : 'Đang lắng nghe lệnh giọng nói...');
              },
            ),
            const SizedBox(height: 12),
            const SectionTitle('Tự mô tả định kỳ', icon: Icons.timer_rounded),
            for (final sec in const [0, 10, 20, 30])
              ChoiceRow(
                label: sec == 0 ? 'Không tự mô tả' : 'Mỗi $sec giây',
                hint: sec == 0 ? 'Bạn chạm màn hình để nghe' : 'App tự nói khi bạn đứng yên',
                selected: c.store.describeEverySec == sec,
                onTap: () async {
                  await c.setDescribeEverySec(sec);
                  _say('Cẩn thận. Người phía trước, cách hai bước.');
                  _notify(sec == 0 ? 'Đã tắt tự mô tả.' : 'App sẽ tự mô tả mỗi $sec giây.');
                },
              ),
            const SectionTitle('Lời giới hạn khi mở ca', icon: Icons.info_outline_rounded),
            BigSwitchRow(
              label: 'Đọc lại điều app không nhìn thấy được',
              hint: 'Nghe mỗi lần bắt đầu ca trực',
              value: c.settings.announceDisclaimer,
              onChanged: (v) => _update(
                (s) => s.copyWith(announceDisclaimer: v),
                v ? 'App sẽ nhắc lại giới hạn an toàn.' : 'App sẽ không nhắc lại giới hạn.',
                visual: v ? 'App sẽ nhắc lại giới hạn an toàn.' : 'App sẽ không nhắc lại giới hạn.',
              ),
            ),
            const SectionTitle('Gỡ sự cố & Đặt lại', icon: Icons.build_rounded),
            BodyText(
              'Nếu app không nói gì dù camera mở, kiểm tra nút Im lặng và âm lượng. '
              'Nếu mất giọng nói, tắt máy bật lại; app không tự tải giọng từ mạng.',
              color: p.dim,
            ),
            const SizedBox(height: 8),
            BigButton(
              label: 'Đặt lại mọi cài đặt',
              hint: 'Giữ phần đã đồng ý lời giới hạn',
              icon: Icons.delete_sweep_rounded,
              color: p.critical,
              onTap: _reset,
            ),
            const SizedBox(height: 16),
            const SectionTitle('Tác giả đề tài KHKT', icon: Icons.school_rounded),
            const AuthorsCard(compact: true),
            const SizedBox(height: 16),
            ],
          ],
        ),
      ),
    );
    },
  );

  Widget _speedSlider(TonePalette p) {
    final shown = _speed.toStringAsFixed(2);
    final tag = _speedTag(_speed);
    const presets = <(String, double)>[
      ('Rất chậm', 0.55),
      ('Chậm rõ', 0.70),
      ('Vừa phải', 0.85),
      ('Nhanh', 1.10),
    ];
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: p.border, width: 1.6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: p.accent.withValues(alpha: p.isDark ? 0.16 : 0.10),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Icons.speed_rounded, color: p.accent, size: 24),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Tốc độ đọc: ${shown}x ($tag)',
                  style: TextStyle(
                    fontSize: 19,
                    color: p.fg,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (label, val) in presets)
                _SpeedPresetButton(
                  label: '$label (${val.toStringAsFixed(2)}x)',
                  selected: (_speed - val).abs() < 0.04,
                  onTap: () => unawaited(_applySpeed(val)),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Slider(
            value: _speed.clamp(0.5, 1.4),
            min: 0.5,
            max: 1.4,
            divisions: 18,
            label: '${shown}x',
            semanticFormatterCallback: (double v) => 'Tốc độ đọc ${v.toStringAsFixed(2)} lần, mức $tag',
            activeColor: p.accent,
            onChangeStart: (_) {
              _isDraggingSlider = true;
            },
            onChanged: (v) {
              setState(() => _speed = v);
            },
            onChangeEnd: (v) async {
              _isDraggingSlider = false;
              await _applySpeed(v);
            },
          ),
        ],
      ),
    );
  }

  Future<void> _reset() async {
    final p = Tone.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => AlertDialog(
        backgroundColor: p.surfaceRaised,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(color: p.border, width: 2),
        ),
        title: Text(
          'Đặt lại mọi cài đặt?',
          style: TextStyle(color: p.fg, fontWeight: FontWeight.w800, fontSize: 22),
        ),
        content: Text(
          'Mọi tùy chọn về giọng nói, âm thanh 3D, độ nhạy và danh sách vật thể sẽ được khôi phục về mặc định.',
          style: TextStyle(color: p.dim, fontSize: 16, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Hủy bỏ', style: TextStyle(fontSize: 16, color: p.dim)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: p.critical),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('Đặt lại', style: TextStyle(fontSize: 16, color: p.onCritical, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    await c.store.resetKeepingConsent();
    await c.applySettings(c.store.loadGuardSettings());
    await c.setTtsEngine(c.store.ttsEngine);
    await c.setSpatialAudio(c.store.spatialAudio);
    await c.setVolumeShortcuts(c.store.volumeShortcuts);
    await c.setAutoStart(c.store.autoStart);
    await c.setAutoPocketMode(c.store.autoPocketMode);
    await c.setStreetScene(c.store.streetScene);
    await c.setTorchMode(c.store.torchMode, announce: false);
    await c.setThemeMode(c.store.themeMode, announce: false);
    final defSpeed = c.store.speechSpeed;
    await c.setSpeechSpeed(defSpeed);
    c.speech.setMuted(c.store.muted);
    if (mounted) {
      setState(() => _speed = defSpeed);
      _say('Đã đặt lại cài đặt mặc định.');
      _notify('Đã khôi phục toàn bộ cài đặt về mặc định.');
    }
  }

  /// Những lớp có thể bật/tắt: bỏ qua nhóm `ignored` (cảnh báo chúng là nhiễu)
  /// và các id đặc biệt không có tên tiếng Việt để đọc.
  List<ClassSpec> _candidates() => [
    for (final s in allSpecs())
      if (s.cocoId >= 0 && s.group != MotionGroup.ignored) s,
  ]..sort((a, b) => a.vi.compareTo(b.vi));

  static String _engineHint(TtsEngineMode m) => switch (m) {
    TtsEngineMode.auto => 'Giọng người thật Ngọc Huyền đóng gói sẵn tại FE (0ms trễ)',
    TtsEngineMode.system => 'Dùng giọng tiếng Việt của hệ điều hành Android',
    TtsEngineMode.piper => 'Tổng hợp bằng mô hình VITS nội bộ',
  };

  static String _sensitivityHint(String key) => switch (key) {
    'low' => 'Ít nói hơn, bỏ vật ở sát ranh giới',
    _ => 'Báo sớm hơn, chấp nhận nhiều cảnh báo nhầm',
  };

  static String _sourceLabel(SourceMode m) => switch (m) {
    SourceMode.auto => 'Tự động',
    SourceMode.camera => 'Ép dùng camera',
    SourceMode.replay => 'Ảnh mẫu (phát lại)',
  };

  static String _torchModeLabel(TorchMode m) => switch (m) {
    TorchMode.auto => 'Tự động bật khi trời tối (Khuyến nghị)',
    TorchMode.on => 'Luôn bật đèn Flash khi đang quét',
    TorchMode.off => 'Tắt hoàn toàn',
  };

  static String _torchModeHint(TorchMode m) => switch (m) {
    TorchMode.auto => 'Đo độ sáng khung hình + cảm biến máy để tự bật đèn và chống nhấp nháy',
    TorchMode.on => 'Duy trì đèn pin camera sau suốt ca đi ban đêm',
    TorchMode.off => 'Không tự bật đèn trợ sáng',
  };
}

class _FilterTabChip extends StatelessWidget {
  const _FilterTabChip({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Tone.of(context);
    return Semantics(
      button: true,
      selected: selected,
      label: 'Nhóm cài đặt $label',
      child: Material(
        color: selected ? p.accent : p.surface,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          borderRadius: BorderRadius.circular(14),
          child: ExcludeSemantics(
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: selected ? p.accent : p.border,
                  width: 1.2,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    icon,
                    size: 18,
                    color: selected ? p.onAccent : p.dim,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: selected ? p.onAccent : p.fg,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SpeedPresetButton extends StatelessWidget {
  const _SpeedPresetButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Tone.of(context);
    return Semantics(
      button: true,
      selected: selected,
      label: 'Mức tốc độ $label',
      child: Material(
        color: selected ? p.accent : p.surfaceRaised,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          borderRadius: BorderRadius.circular(14),
          child: ExcludeSemantics(
            child: Container(
              constraints: const BoxConstraints(minHeight: 64, minWidth: 64),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: selected ? p.accent : p.border,
                  width: selected ? 2.0 : 1.5,
                ),
                boxShadow: selected
                    ? [
                        BoxShadow(
                          color: p.accent.withValues(alpha: 0.25),
                          blurRadius: 10,
                          offset: const Offset(0, 2),
                        ),
                      ]
                    : null,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (selected) ...[
                    Icon(Icons.check_circle_rounded, size: 18, color: p.onAccent),
                    const SizedBox(width: 4),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: selected ? p.onAccent : p.fg,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
