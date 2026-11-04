/// Màn hình mở đầu: consent (giới hạn của app), trang chủ, hướng dẫn.
///
/// Consent không phải thủ tục pháp lý cho vui: người khiếm thị mà tin nhầm rằng
/// app thấy được bậc xuống thì bước sai là ngã. Vì vậy trang này BẮT BUỘC đọc
/// hoặc nghe hết, và mặc định cất tiếng khi mở lần đầu.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import '../app/guard_controller.dart';
import '../app/self_trace.dart';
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
  static const int _doubleTapWindowMs = 320;
  bool _autoSpoke = false;
  int _lastTapMs = 0;
  Offset _pointerStart = Offset.zero;

  @override
  void initState() {
    super.initState();
    // đọc lời cảnh báo bằng giọng nói chứ không chỉ chữ: người không nhìn được
    // phải biết giới hạn trước khi bước ra đường. Giọng nói nạp chậm hơn trang
    // này hiện ra, nên nghe theo listener chứ không kiểm tra một lần rồi thôi.
    widget.controller.addListener(_maybeAutoRead);
    widget.controller.onNavigateToGuard = _accept;
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeAutoRead());
  }

  void _maybeAutoRead() {
    if (_autoSpoke || widget.controller.speech.phase != SpeechPhase.ready) return;
    _autoSpoke = true;
    _read();
  }

  @override
  void dispose() {
    _singleTapTimer?.cancel();
    widget.controller.removeListener(_maybeAutoRead);
    if (widget.controller.onNavigateToGuard == _accept) {
      widget.controller.onNavigateToGuard = null;
    }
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

  void _accept() {
    widget.controller.store.setConsented(true);
    widget.controller.speech.announce(
      'Được. Hãy cầm máy ngang tầm ngực, camera hướng về phía trước.',
    );
    widget.onAccepted();
  }

  /// Bàn cảm ứng Mù (Blind Touchpad) trên ConsentScreen:
  ///  * Chạm đúp (2 lần bất kỳ đâu): Xác nhận "Tôi đã hiểu" và vào thẳng ứng dụng!
  ///  * Chạm 1 lần (sau 320 ms): Đọc lại lưu ý an toàn.
  ///  * Nhấn giữ: Mở Micro ra lệnh giọng nói ("Tôi hiểu", "Đồng ý", "Bắt đầu"...).
  ///  * Vuốt lên / xuống: Tăng / Giảm tốc độ đọc kèm đọc thử ngay.
  ///  * Phím Tăng âm lượng x2: Xác nhận "Tôi đã hiểu" và vào thẳng ứng dụng.
  Timer? _singleTapTimer;

  void _handleBlindTap() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastTapMs <= _doubleTapWindowMs) {
      _lastTapMs = 0;
      _singleTapTimer?.cancel();
      _singleTapTimer = null;
      HapticFeedback.heavyImpact();
      _accept();
      return;
    }
    _lastTapMs = now;
    HapticFeedback.selectionClick();
    _singleTapTimer?.cancel();
    _singleTapTimer = Timer(const Duration(milliseconds: _doubleTapWindowMs + 20), () {
      if (mounted) _read();
    });
  }

  void _onPointerDown(PointerDownEvent event) {
    _pointerStart = event.position;
  }

  void _onPointerUp(PointerUpEvent event) {
    final dy = event.position.dy - _pointerStart.dy;
    final dx = event.position.dx - _pointerStart.dx;
    if (dy.abs() >= 40.0 && dy.abs() > dx.abs() * 1.2) {
      if (dy < 0) {
        unawaited(widget.controller.stepSpeechSpeed(0.15));
      } else {
        unawaited(widget.controller.stepSpeechSpeed(-0.15));
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: const TopBar(title: 'Trước khi dùng'),
    body: SafeArea(
      child: Column(
        children: [
          Expanded(
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: _onPointerDown,
              onPointerUp: _onPointerUp,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTap: _handleBlindTap,
                onLongPress: widget.controller.toggleVoiceCommand,
                child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                children: [
                  Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: Tone.surface,
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(color: Tone.warning.withValues(alpha: 0.6), width: 2),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Tone.warning.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: const Icon(
                                Icons.warning_amber_rounded,
                                color: Tone.warning,
                                size: 30,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                'LƯU Ý AN TOÀN BẮT BUỘC',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: Tone.warning,
                                  letterSpacing: 0.6,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Text(consentTitle, style: Theme.of(context).textTheme.displaySmall),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  for (var i = 0; i < consentBody.length; i++)
                    Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                      decoration: BoxDecoration(
                        color: Tone.surface,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: Tone.border, width: 1.5),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 28,
                            height: 28,
                            margin: const EdgeInsets.only(top: 2, right: 12),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: Tone.surfaceRaised,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: Tone.accent.withValues(alpha: 0.5)),
                            ),
                            child: Text(
                              '${i + 1}',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: Tone.accent,
                              ),
                            ),
                          ),
                          Expanded(child: BodyText(consentBody[i])),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
            decoration: const BoxDecoration(
              color: Tone.bg,
              border: Border(top: BorderSide(color: Tone.border, width: 1)),
            ),
            child: Column(
              children: [
                BigButton(
                  label: 'Nghe lại cảnh báo',
                  icon: Icons.volume_up_rounded,
                  color: Tone.surface,
                  filled: false,
                  onTap: _read,
                ),
                const SizedBox(height: 10),
                BigButton(
                  label: 'Tôi hiểu, cho tôi dùng',
                  hint: 'Hoặc chạm đúp 2 lần bất kỳ đâu trên màn hình',
                  icon: Icons.check_circle_rounded,
                  isGlowing: true,
                  onTap: _accept,
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.controller});

  final GuardController controller;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  GuardController get controller => widget.controller;
  bool _autoStarted = false;

  @override
  void initState() {
    super.initState();
    controller.onNavigateToGuard = _openGuard;
    controller.addListener(_maybeAutoStart);
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeAutoStart());
  }

  @override
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != controller) {
      oldWidget.controller.removeListener(_maybeAutoStart);
      oldWidget.controller.onNavigateToGuard = null;
      controller.onNavigateToGuard = _openGuard;
      controller.addListener(_maybeAutoStart);
    }
  }

  @override
  void dispose() {
    controller.removeListener(_maybeAutoStart);
    if (controller.onNavigateToGuard == _openGuard) {
      controller.onNavigateToGuard = null;
    }
    super.dispose();
  }

  /// Tự động vào thẳng màn hình Canh đường (`GuardScreen`) ngay khi mô hình &
  /// giọng nói đã khởi tạo xong (`phase == stopped` và `detector != null`) nếu
  /// `store.autoStart == true`. Chỉ tự mở 1 lần lúc khởi động để người dùng vẫn
  /// có thể bấm "Dừng" quay về Trang chủ khi muốn vào Cài đặt.
  void _maybeAutoStart() {
    if (_autoStarted || !mounted || kSelfTest) return;
    if (!controller.store.autoStart) return;
    if (controller.phase == GuardPhase.stopped && controller.detector != null) {
      _autoStarted = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && controller.store.autoStart) {
          _openGuard();
        }
      });
    }
  }

  void _openGuard() {
    if (!mounted) return;
    if (controller.phase == GuardPhase.booting) return;
    pushScreen(context, GuardScreen(controller: controller));
  }

  void _selfTest() {
    final s = controller.speech;
    HapticFeedback.mediumImpact();
    final health = controller.healthLine();
    controller.statusMessage = health;

    final spoken = s.announce('Kiểm tra. Đây là giọng nói của ứng dụng.');
    s.enqueue(Utterance(health, tag: 'test'));

    if (!spoken || s.phase == SpeechPhase.broken || s.muted) {
      HapticFeedback.heavyImpact();
      SemanticsService.sendAnnouncement(
        View.of(context),
        'Kiểm tra máy: Giọng nói chưa sẵn sàng. $health',
        TextDirection.ltr,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              s.muted
                  ? 'Đang tắt tiếng. Hãy bật tiếng trong Cài đặt.'
                  : 'Giọng nói chưa sẵn sàng (${s.error ?? 'chưa nạp'}).\n$health',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            backgroundColor: Tone.surfaceRaised,
            duration: const Duration(seconds: 3),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final speechReady = controller.speech.phase == SpeechPhase.ready;
    final yoloReady = controller.detector != null;
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
          children: [
            // Khối Hero Dashboard: gom thương hiệu + trạng thái hệ thống AI vào một thẻ
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Tone.surfaceRaised, Tone.surface],
                ),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: Tone.border, width: 1.8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 54,
                        height: 54,
                        decoration: BoxDecoration(
                          color: Tone.accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: Tone.accent.withValues(alpha: 0.5), width: 1.5),
                        ),
                        child: const Icon(
                          Icons.radar_rounded,
                          color: Tone.accent,
                          size: 32,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'VocalVision',
                              style: Theme.of(context).textTheme.displaySmall?.copyWith(
                                color: Tone.accent,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Trợ lý thị giác AI trên thiết bị',
                              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: Tone.dim,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Cảnh báo vật cản bằng lời, chạy hoàn toàn trong máy',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    children: [
                      StatusChip(
                        text: yoloReady ? 'Model YOLO: sẵn sàng' : 'Model: chưa nạp',
                        color: yoloReady ? Tone.info : Tone.critical,
                        icon: Icons.visibility_rounded,
                      ),
                      StatusChip(
                        text: speechReady
                            ? 'Giọng nói: sẵn sàng'
                            : 'Giọng nói: ${(controller.speech.error ?? 'đang nạp')}',
                        color: speechReady ? Tone.info : Tone.warning,
                        icon: Icons.record_voice_over_rounded,
                      ),
                      StatusChip(
                        text: controller.speech.spatialAudio ? '3D Sonar: bật' : '3D Sonar: tắt',
                        color: controller.speech.spatialAudio ? Tone.info : Tone.dim,
                        icon: Icons.surround_sound_rounded,
                      ),
                      StatusChip(
                        text: 'Nguồn: ${controller.source?.label ?? 'tự động'}',
                        color: Tone.dim,
                        icon: Icons.camera_rounded,
                      ),
                    ],
                  ),
                  if (controller.statusMessage != null) ...[
                    const SizedBox(height: 6),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: Tone.bg.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        controller.statusMessage!,
                        style: const TextStyle(
                          fontSize: 16,
                          color: Tone.dim,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
            const AuthorsCard(),
            // Card chỉ dẫn thao tác nhanh bằng phím cứng
            Container(
              margin: const EdgeInsets.only(top: 14),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: Tone.surface,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: Tone.border, width: 1.5),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Tone.cyan.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.touch_app_rounded, color: Tone.cyan, size: 22),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'CHỈ DẪN THAO TÁC NHANH',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: Tone.cyan,
                            letterSpacing: 0.5,
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'Chạm đúp Tăng âm lượng để Quét • Chạm đúp Giảm âm lượng để Ra lệnh giọng nói.',
                          style: TextStyle(
                            fontSize: 16,
                            color: Tone.dim,
                            fontWeight: FontWeight.w600,
                            height: 1.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            BigButton(
              label: 'Bắt đầu canh đường',
              hint: 'Camera quét phía trước và đọc cảnh báo',
              icon: Icons.play_arrow_rounded,
              isGlowing: true,
              enabled: controller.phase != GuardPhase.booting,
              onTap: _openGuard,
            ),
            const SizedBox(height: 12),
            BigButton(
              label: controller.isListeningVoice
                  ? 'Đang nghe lệnh... (chạm để dừng)'
                  : 'Ra lệnh giọng nói',
              hint: 'Bấm đúp Giảm âm lượng hoặc nói: "Bắt đầu", "Trước mặt có gì"',
              icon: controller.isListeningVoice ? Icons.mic_rounded : Icons.mic_none_rounded,
              color: controller.isListeningVoice ? Tone.accent : Tone.surface,
              filled: controller.isListeningVoice,
              onTap: controller.toggleVoiceCommand,
            ),
            const SizedBox(height: 12),
            BigButton(
              label: 'Cài đặt',
              hint: 'Giọng nói, Âm thanh 3D Sonar, Phím cứng, Tốc độ đọc',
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
    appBar: const TopBar(title: 'Hướng dẫn'),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        children: [
          for (final section in helpSections)
            Container(
              margin: const EdgeInsets.only(bottom: 16),
              padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
              decoration: BoxDecoration(
                color: Tone.surface,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: Tone.border, width: 1.5),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SectionTitle(section.title),
                  for (final p in section.points)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          margin: const EdgeInsets.only(top: 11, right: 10),
                          decoration: const BoxDecoration(
                            color: Tone.accent,
                            shape: BoxShape.circle,
                          ),
                        ),
                        Expanded(child: BodyText(p)),
                      ],
                    ),
                  const SizedBox(height: 4),
                  BigButton(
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
                ],
              ),
            ),
          const SizedBox(height: 8),
          const AuthorsCard(),
        ],
      ),
    ),
  );

  /// HelpScreen không tự giữ controller; GuardScope đặt quanh Navigator trong
  /// main.dart nên mọi màn hình push từ trang chủ đều tìm thấy controller.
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
