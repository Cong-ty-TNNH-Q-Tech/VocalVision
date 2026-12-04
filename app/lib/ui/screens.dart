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
  bool _autoSpoke = false;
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
  ///  * Nhấn giữ màn hình: Xác nhận "Tôi đã hiểu" và vào thẳng ứng dụng (hoặc bấm nút "Tôi hiểu, cho tôi dùng").
  ///  * Chạm 1 lần: Đọc lại lưu ý an toàn.
  ///  * Vuốt ngang (trái/phải): Giảm / Tăng tốc độ đọc (tách biệt hoàn toàn với cuộn danh sách dọc).
  ///  * Phím Tăng âm lượng x2: Xác nhận "Tôi đã hiểu" và vào thẳng ứng dụng.
  void _handleBlindTap() {
    HapticFeedback.selectionClick();
    _read();
  }

  void _handleLongPress() {
    HapticFeedback.heavyImpact();
    _accept();
  }

  void _onPointerDown(PointerDownEvent event) {
    _pointerStart = event.position;
  }

  void _onPointerUp(PointerUpEvent event) {
    final dy = event.position.dy - _pointerStart.dy;
    final dx = event.position.dx - _pointerStart.dx;
    // Tách biệt cuộn danh sách (vuốt dọc) khỏi đổi tốc độ đọc (vuốt ngang)
    if (dx.abs() >= 40.0 && dx.abs() > dy.abs() * 1.2) {
      if (dx > 0) {
        unawaited(widget.controller.stepSpeechSpeed(0.15));
      } else {
        unawaited(widget.controller.stepSpeechSpeed(-0.15));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Tone.of(context);
    return Scaffold(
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
                  onLongPress: _handleLongPress,
                  child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                  children: [
                    Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: p.surface,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: p.warning.withValues(alpha: 0.45), width: 1.5),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(9),
                                decoration: BoxDecoration(
                                  color: p.warning.withValues(alpha: p.isDark ? 0.14 : 0.10),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  Icons.shield_outlined,
                                  color: p.warning,
                                  size: 24,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  'Lưu ý an toàn trước khi dùng',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                    color: p.warning,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Text(consentTitle, style: Theme.of(context).textTheme.headlineMedium),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                      decoration: BoxDecoration(
                        color: p.surface,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: p.border, width: 1.2),
                      ),
                      child: Column(
                        children: [
                          for (var i = 0; i < consentBody.length; i++) ...[
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  width: 26,
                                  height: 26,
                                  margin: const EdgeInsets.only(top: 2, right: 12),
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: p.surfaceRaised,
                                    shape: BoxShape.circle,
                                    border: Border.all(color: p.accent.withValues(alpha: 0.45)),
                                  ),
                                  child: Text(
                                    '${i + 1}',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w800,
                                      color: p.accent,
                                    ),
                                  ),
                                ),
                                Expanded(
                                  child: Text(
                                    consentBody[i],
                                    style: Theme.of(context).textTheme.bodyLarge,
                                  ),
                                ),
                              ],
                            ),
                            if (i < consentBody.length - 1)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                child: Divider(color: p.border, height: 1),
                              ),
                          ],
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
              decoration: BoxDecoration(
                color: p.bg,
                border: Border(top: BorderSide(color: p.border, width: 1)),
              ),
              child: Column(
                children: [
                  BigButton(
                    label: 'Nghe lại cảnh báo',
                    icon: Icons.volume_up_rounded,
                    iconAccent: p.cyan,
                    color: p.surface,
                    filled: false,
                    onTap: _read,
                  ),
                  const SizedBox(height: 10),
                  BigButton(
                    label: 'Tôi hiểu, cho tôi dùng',
                    hint: 'Hoặc nhấn giữ màn hình để xác nhận',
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
    final p = Tone.of(context);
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
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: p.fg),
            ),
            backgroundColor: p.surfaceRaised,
            duration: const Duration(seconds: 3),
          ),
        );
      }
    }
  }

  Widget _telemetryTile(
    TonePalette p, {
    required String text,
    required Color color,
    required IconData icon,
  }) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    decoration: BoxDecoration(
      color: p.isDark ? p.bg.withValues(alpha: 0.52) : p.surface,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: color.withValues(alpha: 0.28), width: 1),
    ),
    child: Row(
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color,
            boxShadow: [
              BoxShadow(
                color: color.withValues(alpha: 0.55),
                blurRadius: 6,
              ),
            ],
          ),
        ),
        const SizedBox(width: 7),
        Icon(icon, size: 15, color: color),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: p.fg,
            ),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final p = Tone.of(context);
    final speechReady = controller.speech.phase == SpeechPhase.ready;
    final yoloReady = controller.detector != null;
    final modelText = yoloReady ? 'Model YOLO: sẵn sàng' : 'Model: chưa nạp';
    final speechText = speechReady
        ? 'Giọng nói: sẵn sàng'
        : 'Giọng nói: ${(controller.speech.error ?? 'đang nạp')}';
    final sonarText = controller.speech.spatialAudio ? '3D Sonar: bật' : '3D Sonar: tắt';
    final sourceText = 'Nguồn: ${controller.source?.label ?? 'tự động'}';
    final scale = MediaQuery.textScalerOf(context).scale(100) / 100;
    final currentBrightness = Theme.of(context).brightness;
    final modeLabel = themeModeShortLabel(controller.themeMode);

    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 28),
          children: [
            // 1. Sleek Hero Header + Nút chuyển nhanh Sáng/Tối + 2x2 Telemetry Grid
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: p.heroGradient,
                ),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: p.accent.withValues(alpha: 0.28), width: 1.2),
                boxShadow: [
                  BoxShadow(
                    color: p.isDark ? p.accent.withValues(alpha: 0.08) : p.cardShadow,
                    blurRadius: 20,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              p.accent.withValues(alpha: p.isDark ? 0.24 : 0.14),
                              p.cyan.withValues(alpha: 0.08),
                            ],
                          ),
                          borderRadius: BorderRadius.circular(15),
                          border: Border.all(color: p.accent.withValues(alpha: 0.45)),
                        ),
                        child: Icon(
                          Icons.radar_rounded,
                          color: p.accent,
                          size: 26,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'VocalVision',
                              style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                                fontSize: 25,
                                color: p.fg,
                                letterSpacing: -0.4,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Trợ lý thị giác AI trên thiết bị',
                              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: p.accent,
                                fontWeight: FontWeight.w700,
                                fontSize: 14.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Semantics(
                        button: true,
                        label: 'Giao diện $modeLabel. Chạm để chuyển Sáng, Tối hoặc Tự động',
                        child: Material(
                          color: p.surfaceRaised,
                          borderRadius: BorderRadius.circular(999),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(999),
                            onTap: () {
                              HapticFeedback.selectionClick();
                              unawaited(
                                controller.cycleThemeMode(
                                  currentBrightness: currentBrightness,
                                ),
                              );
                            },
                            child: ExcludeSemantics(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 7,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: p.accent.withValues(alpha: 0.45),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      themeModeIcon(controller.themeMode),
                                      size: 16,
                                      color: p.accent,
                                    ),
                                    if (scale < 1.8) ...[
                                      const SizedBox(width: 5),
                                      Text(
                                        modeLabel,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w800,
                                          color: p.fg,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  if (scale < 1.6) ...[
                    Row(
                      children: [
                        Expanded(
                          child: _telemetryTile(
                            p,
                            text: modelText,
                            color: yoloReady ? p.info : p.critical,
                            icon: Icons.visibility_rounded,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _telemetryTile(
                            p,
                            text: speechText,
                            color: speechReady ? p.info : p.warning,
                            icon: Icons.record_voice_over_rounded,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: _telemetryTile(
                            p,
                            text: sonarText,
                            color: controller.speech.spatialAudio ? p.cyan : p.dim,
                            icon: Icons.surround_sound_rounded,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _telemetryTile(
                            p,
                            text: sourceText,
                            color: p.accent,
                            icon: Icons.camera_rounded,
                          ),
                        ),
                      ],
                    ),
                  ] else
                    Wrap(
                      children: [
                        StatusChip(
                          text: modelText,
                          color: yoloReady ? p.info : p.critical,
                          icon: Icons.visibility_rounded,
                        ),
                        StatusChip(
                          text: speechText,
                          color: speechReady ? p.info : p.warning,
                          icon: Icons.record_voice_over_rounded,
                        ),
                        StatusChip(
                          text: sonarText,
                          color: controller.speech.spatialAudio ? p.cyan : p.dim,
                          icon: Icons.surround_sound_rounded,
                        ),
                        StatusChip(
                          text: sourceText,
                          color: p.accent,
                          icon: Icons.camera_rounded,
                        ),
                      ],
                    ),
                  if (controller.statusMessage != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: p.isDark ? p.bg.withValues(alpha: 0.45) : p.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: p.border.withValues(alpha: 0.85)),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 16,
                            color: p.accent.withValues(alpha: 0.9),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              controller.statusMessage!,
                              style: TextStyle(
                                fontSize: 14.5,
                                color: p.dim,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),

            // 2. Primary Action Zone (ưu tiên vị trí ngón tay cái ngay đầu trang)
            BigButton(
              label: 'Bắt đầu canh đường',
              hint: 'Camera quét phía trước và đọc cảnh báo',
              icon: Icons.play_arrow_rounded,
              isGlowing: true,
              enabled: controller.phase != GuardPhase.booting,
              onTap: _openGuard,
            ),
            const SizedBox(height: 10),
            BigButton(
              label: controller.isListeningVoice
                  ? 'Đang nghe lệnh... (chạm để dừng)'
                  : 'Ra lệnh giọng nói',
              hint: 'Bấm đúp Giảm âm lượng hoặc nói: "Bắt đầu", "Trước mặt có gì"',
              icon: controller.isListeningVoice ? Icons.mic_rounded : Icons.mic_none_rounded,
              iconAccent: p.cyan,
              color: controller.isListeningVoice ? p.accent : p.surface,
              filled: controller.isListeningVoice,
              onTap: controller.toggleVoiceCommand,
            ),

            // 3. Tiện ích & Cài đặt
            const SectionTitle('Tiện ích & Cài đặt', icon: Icons.dashboard_customize_rounded),
            BigButton(
              label: 'Cài đặt',
              hint: 'Giao diện Sáng/Tối, Giọng nói, Âm thanh 3D, Tốc độ đọc',
              icon: Icons.tune_rounded,
              iconAccent: p.accent,
              color: p.surface,
              filled: false,
              onTap: () => pushScreen(context, SettingsScreen(controller: controller)),
            ),
            const SizedBox(height: 10),
            BigButton(
              label: 'Hướng dẫn sử dụng',
              hint: 'Cầm máy, nghe phản ứng, sự cố',
              icon: Icons.help_rounded,
              iconAccent: p.info,
              color: p.surface,
              filled: false,
              onTap: () => pushScreen(context, const HelpScreen()),
            ),
            const SizedBox(height: 10),
            BigButton(
              label: 'Kiểm tra máy',
              hint: 'Đọc thử giọng và báo nhịp khung hình',
              icon: Icons.build_circle_rounded,
              iconAccent: p.warning,
              color: p.surface,
              filled: false,
              onTap: _selfTest,
            ),
            const SizedBox(height: 16),

            // 4. Gợi ý phím cứng & Thông tin đề tài ở chân trang
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: p.border, width: 1.2),
              ),
              child: Row(
                children: [
                  Icon(Icons.touch_app_rounded, color: p.cyan, size: 22),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Mẹo phím cứng: Chạm đúp Tăng âm lượng để Quét • Chạm đúp Giảm âm lượng để Ra lệnh.',
                      style: TextStyle(
                        fontSize: 16,
                        color: p.dim,
                        fontWeight: FontWeight.w600,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            const AuthorsCard(compact: true),
          ],
        ),
      ),
    );
  }
}

class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final p = Tone.of(context);
    return Scaffold(
      appBar: const TopBar(title: 'Hướng dẫn'),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          children: [
            for (final section in helpSections)
              Container(
                margin: const EdgeInsets.only(bottom: 14),
                padding: const EdgeInsets.fromLTRB(18, 4, 18, 16),
                decoration: BoxDecoration(
                  color: p.surface,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: p.border, width: 1.2),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SectionTitle(section.title),
                    for (final point in section.points)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            margin: const EdgeInsets.only(top: 11, right: 10),
                            decoration: BoxDecoration(
                              color: p.accent,
                              shape: BoxShape.circle,
                            ),
                          ),
                          Expanded(child: BodyText(point)),
                        ],
                      ),
                    const SizedBox(height: 4),
                    BigButton(
                      label: 'Nghe mục này',
                      icon: Icons.volume_up_rounded,
                      color: p.surface,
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
  }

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
