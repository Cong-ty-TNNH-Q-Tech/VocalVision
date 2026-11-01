/// Màn hình cài đặt.
///
/// Mọi thay đổi đều có xác nhận bằng LỜI, vì người dùng bấm theo TalkBack và
/// không nhìn thấy nút radio. Các khoá được đổi lúc đang chạy ca trực thì engine
/// nhận ngay (`AlertEngine.s` trỏ thẳng tới `GuardSettings`), riêng nguồn khung
/// hình và nhịp tự mô tả phải chờ ca sau - app nói rõ điều đó thay vì để người
/// dùng đoán.
library;

import 'package:flutter/material.dart';

import '../app/guard_controller.dart';
import '../app/settings_store.dart';
import '../engine/class_spec.dart';
import '../engine/settings.dart';
import 'copy.dart';
import 'kit.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.controller});

  final GuardController controller;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late double _speed = widget.controller.speech.speed;
  bool _classesOpen = false;

  GuardController get c => widget.controller;

  void _say(String text) => c.speech.announce(text);

  /// Đổi một trường trong GuardSettings rồi báo lại bằng lời.
  Future<void> _update(GuardSettings Function(GuardSettings s) f, String spoken) async {
    await c.applySettings(f(c.settings));
    _say(spoken);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: const Text('Cài đặt')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
          children: [
            SectionTitle('Ngôn ngữ cảnh báo'),
            for (final e in languageLabel.entries)
              ChoiceRow(
                label: e.value,
                selected: c.settings.language == e.key,
                onTap: () => _update((s) => s.copyWith(language: e.key), 'Ngôn ngữ: ${e.value}'),
              ),
            SectionTitle('Độ chi tiết'),
            for (final e in verbosityLabel.entries)
              ChoiceRow(
                label: e.value,
                selected: c.settings.verbosity == e.key,
                onTap: () => _update((s) => s.copyWith(verbosity: e.key), 'Độ chi tiết: ${e.value}'),
              ),
            SectionTitle('Độ nhạy'),
            for (final e in sensitivityLabel.entries)
              ChoiceRow(
                label: e.value,
                selected: c.settings.sensitivity == e.key,
                hint: e.key == 'medium' ? null : _sensitivityHint(e.key),
                onTap: () => _update((s) => s.copyWith(sensitivity: e.key), 'Độ nhạy: ${e.value}'),
              ),
            SectionTitle('Giọng đọc'),
            BigSwitchRow(
              label: c.speech.muted ? 'Đang tắt tiếng' : 'Đang bật tiếng',
              hint: 'Tắt tiếng thì app chỉ rung',
              value: !c.speech.muted,
              // công tắc này đảo ngược tình trạng mute, nên chỉ toggle khi người
              // dùng thực sự đổi giá trị so với hiện tại
              onChanged: (v) {
                if (v != !c.speech.muted) c.toggleMute();
              },
            ),
            const SizedBox(height: 10),
            _speedSlider(),
            const SizedBox(height: 4),
            BigButton(
              label: 'Nghe thử giọng đọc',
              icon: Icons.record_voice_over_rounded,
              color: Tone.surface,
              filled: false,
              onTap: () => _say('Đây là tốc độ đọc hiện tại của ứng dụng.'),
            ),
            SectionTitle('Tự mô tả định kỳ'),
            for (final sec in const [0, 10, 20, 30])
              ChoiceRow(
                label: sec == 0 ? 'Không tự mô tả' : 'Mỗi $sec giây',
                hint: sec == 0 ? 'Bạn chạm màn hình để nghe' : 'App tự nói khi bạn đứng yên',
                selected: c.store.describeEverySec == sec,
                onTap: () async {
                  await c.setDescribeEverySec(sec);
                  _say(sec == 0 ? 'Tắt tự mô tả.' : 'App sẽ tự mô tả mỗi $sec giây.');
                },
              ),
            SectionTitle('Camera khi đang đi'),
            for (final m in SourceMode.values)
              ChoiceRow(
                label: _sourceLabel(m),
                hint: m == SourceMode.auto
                    ? 'Điện thoại dùng camera, máy tính dùng ảnh mẫu'
                    : 'Có hiệu lực từ ca trực kế tiếp',
                selected: c.store.sourceMode == m,
                onTap: () async {
                  await c.setSourceMode(m);
                  _say('Nguồn khung hình: ${_sourceLabel(m)}. '
                      '${c.isRunning ? 'Có hiệu lực từ ca trực kế tiếp.' : ''}');
                },
              ),
            SectionTitle('Lời giới hạn khi mở ca'),
            BigSwitchRow(
              label: 'Đọc lại điều app không nhìn thấy được',
              hint: 'Nghe mỗi lần bắt đầu ca trực',
              value: c.settings.announceDisclaimer,
              onChanged: (v) =>
                  _update((s) => s.copyWith(announceDisclaimer: v), v ? 'Có, app sẽ nhắc lại giới hạn.' : 'App sẽ không nhắc nữa.'),
            ),
            SectionTitle('Vật thể cần cảnh báo'),
            BigSwitchRow(
              label: 'Thay đổi danh sách vật thể',
              hint: '${c.settings.enabledKeys.length} / ${_candidates().length} đang bật',
              value: _classesOpen,
              onChanged: (v) => setState(() => _classesOpen = v),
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
                    v ? 'Bật cảnh báo ${spec.vi}.' : 'Tắt cảnh báo ${spec.vi}.',
                  ),
                ),
              const SizedBox(height: 8),
              BigButton(
                label: 'Trở về mặc định khuyến nghị',
                icon: Icons.restore_rounded,
                color: Tone.surface,
                filled: false,
                onTap: () => _update(
                  (s) => s.copyWith(enabledKeys: defaultEnabledKeysSnapshot()),
                  'Đã bật lại danh sách vật thể khuyến nghị.',
                ),
              ),
            ],
            SectionTitle('Gỡ sự cố'),
            BodyText(
              'Nếu app không nói gì dù camera mở, kiểm tra nút Im lặng và âm lượng. '
              'Nếu mất giọng nói, tắt máy bật lại; app không tự tải giọng từ mạng.',
              color: Tone.dim,
            ),
            BigButton(
              label: 'Đặt lại mọi cài đặt',
              hint: 'Giữ phần đã đồng ý lời giới hạn',
              icon: Icons.delete_sweep_rounded,
              color: Tone.critical,
              onTap: _reset,
            ),
          ],
        ),
      ),
    ),
  );

  Widget _speedSlider() {
    final shown = _speed.toStringAsFixed(2);
    return Semantics(
      label: 'Tốc độ đọc, hiện là $shown lần',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.speed_rounded, color: Tone.dim, size: 22),
              const SizedBox(width: 10),
              Text('Tốc độ đọc: ${shown}x',
                  style: const TextStyle(fontSize: 19, color: Tone.fg, fontWeight: FontWeight.w600)),
            ],
          ),
          Slider(
            value: _speed,
            min: 0.8,
            max: 1.4,
            divisions: 12,
            label: '${shown}x',
            activeColor: Tone.accent,
            onChanged: (v) => setState(() => _speed = v),
            onChangeEnd: (v) async {
              await c.setSpeechSpeed(v);
              _say('Đã đổi tốc độ đọc.');
            },
          ),
        ],
      ),
    );
  }

  Future<void> _reset() async {
    await c.store.resetKeepingConsent();
    await c.applySettings(c.store.loadGuardSettings());
    setState(() => _speed = c.store.speechSpeed);
    c.speech.speed = _speed;
    c.speech.setMuted(c.store.muted);
    _say('Đã đặt lại cài đặt về mặc định.');
  }

  /// Những lớp có thể bật/tắt: bỏ qua nhóm `ignored` (cảnh báo chúng là nhiễu)
  /// và các id đặc biệt không có tên tiếng Việt để đọc.
  List<ClassSpec> _candidates() => [
    for (final s in allSpecs())
      if (s.cocoId >= 0 && s.group != MotionGroup.ignored) s,
  ]..sort((a, b) => a.vi.compareTo(b.vi));

  static String _sensitivityHint(String key) => switch (key) {
    'low' => 'Ít nói hơn, bỏ vật ở sát ranh giới',
    _ => 'Báo sớm hơn, chấp nhận nhiều cảnh báo nhầm',
  };

  static String _sourceLabel(SourceMode m) => switch (m) {
    SourceMode.auto => 'Tự động',
    SourceMode.camera => 'Ép dùng camera',
    SourceMode.replay => 'Ảnh mẫu (phát lại)',
  };
}
