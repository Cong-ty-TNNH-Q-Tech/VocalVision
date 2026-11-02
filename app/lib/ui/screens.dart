/// Màn hình mở đầu: consent (giới hạn của app), trang chủ, hướng dẫn.
///
/// Consent không phải thủ tục pháp lý cho vui: người khiếm thị mà tin nhầm rằng
/// app thấy được bậc xuống thì bước sai là ngã. Vì vậy trang này BẮT BUỘC đọc
/// hoặc nghe hết, và mặc định cất tiếng khi mở lần đầu.
library;

import 'package:flutter/material.dart';

import '../app/guard_controller.dart';
import '../tts/speech_service.dart';
import 'copy.dart';
import 'guard_screen.dart';
import 'kit.dart';
import 'settings_screen.dart';

/// Điều hướng: mọi màn hình phụ đều push từ trang chủ.
Future<void> pushScreen(BuildContext context, Widget screen) => Navigator.of(context).push(
  MaterialPageRoute<void>(builder: (_) => screen),
);

class ConsentScreen extends StatefulWidget {
  const ConsentScreen({super.key, required this.controller, required this.onAccepted});

  final GuardController controller;
  final VoidCallback onAccepted;

  @override
  State<ConsentScreen> createState() => _ConsentScreenState();
}

class _ConsentScreenState extends State<ConsentScreen> {
  bool _autoSpoke = false;

  @override
  void initState() {
    super.initState();
    // đọc lời cảnh báo bằng giọng nói chứ không chỉ chữ: người không nhìn được
    // phải biết giới hạn trước khi bước ra đường. Giọng nói nạp chậm hơn trang
    // này hiện ra, nên nghe theo listener chứ không kiểm tra một lần rồi thôi.
    widget.controller.addListener(_maybeAutoRead);
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeAutoRead());
  }

  void _maybeAutoRead() {
    if (_autoSpoke || widget.controller.speech.phase != SpeechPhase.ready) return;
    _autoSpoke = true;
    _read();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_maybeAutoRead);
    super.dispose();
  }

  void _read() {
    // `backlog`: lời giới hạn dài hơn maxQueue của cảnh báo. Không mở hàng đợi
    // thì 2 câu cuối ("app không gửi dữ liệu đi đâu" + "bấm nút để bắt đầu") bị
    // bỏ im lặng, mà đây chính là phần người mù cần nghe nhất trước khi ra đường.
    for (final line in consentSpoken) {
      widget.controller.speech.enqueue(Utterance(line, tag: 'consent'), backlog: true);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Trước khi dùng')),
    body: SafeArea(
      child: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
              children: [
                Text(consentTitle, style: Theme.of(context).textTheme.displaySmall),
                const SizedBox(height: 16),
                for (final p in consentBody) BodyText(p),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              children: [
                BigButton(
                  label: 'Nghe lại cảnh báo',
                  icon: Icons.volume_up_rounded,
                  color: Tone.surface,
                  filled: false,
                  onTap: _read,
                ),
                const SizedBox(height: 12),
                BigButton(
                  label: 'Tôi hiểu, cho tôi dùng',
                  icon: Icons.check_circle_rounded,
                  onTap: () {
                    widget.controller.store.setConsented(true);
                    widget.controller.speech.announce('Được. Hãy cầm máy ngang tầm ngực, camera hướng về phía trước.');
                    widget.onAccepted();
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.controller});

  final GuardController controller;

  void _selfTest() {
    final s = controller.speech;
    s.announce('Kiểm tra. Đây là giọng nói của ứng dụng.');
    controller.speech.enqueue(Utterance(controller.healthLine(), tag: 'test'));
  }

  @override
  Widget build(BuildContext context) {
    final speechReady = controller.speech.phase == SpeechPhase.ready;
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
          children: [
            Text('VocalVision', style: Theme.of(context).textTheme.displaySmall?.copyWith(color: Tone.accent)),
            Text('Cảnh báo vật cản bằng lời, chạy hoàn toàn trong máy',
                style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: 18),
            Wrap(
              children: [
                StatusChip(
                  text: controller.detector != null ? 'Model YOLO: sẵn sàng' : 'Model: chưa nạp',
                  color: controller.detector != null ? Tone.info : Tone.critical,
                  icon: Icons.visibility_rounded,
                ),
                StatusChip(
                  text: speechReady ? 'Giọng nói: sẵn sàng' : 'Giọng nói: ${(controller.speech.error ?? 'đang nạp')}',
                  color: speechReady ? Tone.info : Tone.warning,
                  icon: Icons.record_voice_over_rounded,
                ),
                StatusChip(
                  text: 'Nguồn: ${controller.source?.label ?? 'tự động'}',
                  color: Tone.dim,
                  icon: Icons.camera_rounded,
                ),
              ],
            ),
            if (controller.statusMessage != null) ...[
              const SizedBox(height: 8),
              BodyText(controller.statusMessage!, color: Tone.dim),
            ],
            const SizedBox(height: 18),
            BigButton(
              label: 'Bắt đầu canh đường',
              hint: 'Camera quét phía trước và đọc cảnh báo',
              icon: Icons.play_arrow_rounded,
              enabled: controller.phase != GuardPhase.booting,
              onTap: () => pushScreen(context, GuardScreen(controller: controller)),
            ),
            const SizedBox(height: 12),
            BigButton(
              label: 'Cài đặt',
              hint: 'Ngôn ngữ, độ nhạy, lớp vật thể, tốc độ đọc',
              icon: Icons.tune_rounded,
              color: Tone.surface,
              filled: false,
              onTap: () => pushScreen(context, SettingsScreen(controller: controller)),
            ),
            const SizedBox(height: 12),
            BigButton(
              label: 'Hướng dẫn sử dụng',
              hint: 'Cầm máy, nghe phản ứng, sự cố',
              icon: Icons.help_rounded,
              color: Tone.surface,
              filled: false,
              onTap: () => pushScreen(context, const HelpScreen()),
            ),
            const SizedBox(height: 12),
            BigButton(
              label: 'Kiểm tra máy',
              hint: 'Đọc thử giọng và báo nhịp khung hình',
              icon: Icons.build_circle_rounded,
              color: Tone.surface,
              filled: false,
              onTap: _selfTest,
            ),
          ],
        ),
      ),
    );
  }
}

class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Hướng dẫn')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        children: [
          for (final section in helpSections) ...[
            SectionTitle(section.title),
            for (final p in section.points) BodyText(p),
            Align(
              alignment: Alignment.centerLeft,
              child: BigButton(
                label: 'Nghe mục này',
                icon: Icons.volume_up_rounded,
                color: Tone.surface,
                filled: false,
                onTap: () {
                  // nói theo thứ tự, hàng đợi tự xếp lượt
                  for (final line in section.spoken) {
                    _speak(context, line);
                  }
                },
              ),
            ),
            const SizedBox(height: 18),
          ],
        ],
      ),
    ),
  );

  /// HelpScreen không tự giữ controller; GuardScope đặt quanh Navigator trong
  /// main.dart nên mọi màn hình push từ trang chủ đều tìm thấy controller.
  ///
  /// `backlog: true` giống consent: đây là lời hướng dẫn dài, không phải cảnh báo
  /// vật cản. Để chung `maxQueue = 4` thì một mục 6 dòng sẽ bị cắt mất 2 dòng cuối
  /// IM LẶNG - đúng phần người dùng đang cần nghe nhất.
  void _speak(BuildContext context, String line) {
    GuardScope.of(context)?.speech.enqueue(Utterance(line, tag: 'help'), backlog: true);
  }
}

/// Cho phép màn hình con lấy `GuardController` mà không phải truyền tay từng cấp.
class GuardScope extends InheritedWidget {
  const GuardScope({super.key, required this.controller, required super.child});

  final GuardController controller;

  static GuardController? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GuardScope>()?.controller;

  @override
  bool updateShouldNotify(GuardScope oldWidget) => controller != oldWidget.controller;
}
