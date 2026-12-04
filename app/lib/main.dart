/// Điểm vào của app: mở cài đặt, nạp model + giọng nói, rồi chọn màn hình đầu.
///
/// Hai quyết định kiến trúc nằm trong file này:
///  * `GuardScope` đặt ở `MaterialApp.builder`, tức BÊN TRÊN Navigator. Route được
///    push không phải con của `home`, nên nếu bọc controller trong `home` thì
///    `HelpScreen`/`SettingsScreen` không bao giờ tìm thấy nó.
///  * `home` là một widget có identity cố định (`_shell`). Đổi `home` của
///    MaterialApp khiến Navigator dựng lại cấu hình route và đá người dùng từ màn
///    hình canh đường về trang chủ, nên mọi rebuild trạng thái nằm bên trong
///    `_AppShell` chứ không nằm ở `home`.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'app/guard_controller.dart';
import 'app/self_check.dart';
import 'app/self_trace.dart';
import 'app/settings_store.dart';
import 'tts/speech_service.dart';
import 'ui/kit.dart';
import 'ui/screens.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const VocalVisionApp());
}

class VocalVisionApp extends StatefulWidget {
  const VocalVisionApp({super.key});

  @override
  State<VocalVisionApp> createState() => _VocalVisionAppState();
}

class _VocalVisionAppState extends State<VocalVisionApp> {
  GuardController? _controller;
  final ValueNotifier<ThemeMode> _themeMode = ValueNotifier<ThemeMode>(ThemeMode.system);

  /// Instance cố định để `home` của MaterialApp không đổi identity khi rebuild.
  late final Widget _shell = _AppShell(onReady: _onControllerReady);

  void _syncThemeMode() {
    final c = _controller;
    if (c != null && _themeMode.value != c.themeMode) {
      _themeMode.value = c.themeMode;
    }
  }

  void _onControllerReady(GuardController controller) {
    if (!mounted) return;
    _controller?.removeListener(_syncThemeMode);
    _controller = controller;
    _themeMode.value = controller.themeMode;
    controller.addListener(_syncThemeMode);
    setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _lockPortrait();
  }

  /// Engine giả định khung đứng (chia vùng trái/giữa/phải theo chiều ngang, đo
  /// khoảng cách bằng chiều cao vật). Windows không hỗ trợ khoá hướng nên chỉ gọi
  /// trên mobile.
  void _lockPortrait() {
    if (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ]);
    }
  }

  @override
  void dispose() {
    _controller?.removeListener(_syncThemeMode);
    _controller?.dispose();
    _controller = null;
    _themeMode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<ThemeMode>(
    valueListenable: _themeMode,
    builder: (context, themeMode, _) => MaterialApp(
      title: 'VocalVision',
      debugShowCheckedModeBanner: false,
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [
        Locale('vi', 'VN'),
        Locale('vi'),
        Locale('en'),
      ],
      locale: const Locale('vi', 'VN'),
      builder: (context, child) {
        final controller = _controller;
        if (child == null) return const SizedBox.shrink();
        final p = Tone.of(context);
        final overlayStyle =
            (p.isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
                .copyWith(
                  statusBarColor: Colors.transparent,
                  systemNavigationBarColor: p.bg,
                  systemNavigationBarIconBrightness:
                      p.isDark ? Brightness.light : Brightness.dark,
                );
        final wrapped = AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlayStyle,
          child: controller == null
              ? child
              : GuardScope(controller: controller, child: child),
        );
        if (!kIsWeb) return wrapped;
        return _WebMobilePreviewFrame(child: wrapped);
      },
      home: _shell,
    ),
  );
}

/// Khung mô phỏng điện thoại cho bản Flutter Web trên màn hình máy tính rộng,
/// giữ đúng tỉ lệ 412px mobile nhưng vẫn cho phép chuyển sang toàn màn hình.
class _WebMobilePreviewFrame extends StatefulWidget {
  const _WebMobilePreviewFrame({required this.child});

  final Widget child;

  @override
  State<_WebMobilePreviewFrame> createState() => _WebMobilePreviewFrameState();
}

class _WebMobilePreviewFrameState extends State<_WebMobilePreviewFrame> {
  bool _fullWidth = false;

  Widget _toggleChip(TonePalette p) => Positioned(
    top: 14,
    right: 16,
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: () => setState(() => _fullWidth = !_fullWidth),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: p.surfaceRaised.withValues(alpha: 0.94),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: p.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _fullWidth ? Icons.smartphone_rounded : Icons.fullscreen_rounded,
                size: 16,
                color: p.accent,
              ),
              const SizedBox(width: 6),
              Text(
                _fullWidth ? 'Khung điện thoại' : 'Toàn màn hình',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: p.fg,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final p = Tone.of(context);
      if (constraints.maxWidth <= 500) {
        return widget.child;
      }
      if (_fullWidth) {
        return Stack(
          children: [
            Positioned.fill(child: widget.child),
            _toggleChip(p),
          ],
        );
      }
      const double frameWidth = 412;
      final double frameHeight = (constraints.maxHeight - 44).clamp(620.0, 860.0);
      final baseMedia = MediaQuery.of(context);
      return ColoredBox(
        color: p.isDark ? const Color(0xFF03060C) : const Color(0xFFDCE4F0),
        child: Stack(
          children: [
            Center(
              child: Container(
                width: frameWidth,
                height: frameHeight,
                decoration: BoxDecoration(
                  color: p.bg,
                  borderRadius: BorderRadius.circular(36),
                  border: Border.all(
                    color: p.isDark ? const Color(0xFF1E2E4A) : const Color(0xFF94A3B8),
                    width: 3,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: p.accent.withValues(alpha: p.isDark ? 0.10 : 0.08),
                      blurRadius: 40,
                      spreadRadius: 2,
                    ),
                    BoxShadow(
                      color: Colors.black.withValues(alpha: p.isDark ? 0.72 : 0.18),
                      blurRadius: 36,
                      spreadRadius: 4,
                      offset: const Offset(0, 14),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(32),
                  child: MediaQuery(
                    data: baseMedia.copyWith(size: Size(frameWidth, frameHeight)),
                    child: widget.child,
                  ),
                ),
              ),
            ),
            _toggleChip(p),
          ],
        ),
      );
    },
  );
}

/// Nạp cài đặt + model + giọng nói, rồi chọn consent hay trang chủ.
class _AppShell extends StatefulWidget {
  const _AppShell({required this.onReady});

  /// Báo cho `main` biết controller đã sẵn sàng, để bọc GuardScope và dispose.
  final void Function(GuardController controller) onReady;

  @override
  State<_AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<_AppShell> {
  GuardController? _controller;
  bool _consented = false;
  String? _error;

  /// Self-test im lặng: vẫn chạy đủ chuỗi YOLO -> engine -> Piper, chỉ thay loa
  /// thật bằng loa câm để không bật tiếng trên máy đang chạy test.
  final SilentAudioOut? _silentOut = (kSelfTest && kQuietSelfTest) ? SilentAudioOut() : null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _setUp());
  }

  @override
  void dispose() {
    _controller?.dispose();
    _controller = null;
    super.dispose();
  }

  Future<void> _setUp() async {
    GuardController? createdController;
    try {
      selfTrace('setUp: mo cai dat');
      final store = await SettingsStore.open();
      if (!mounted) return;
      final speech = SpeechService(out: _silentOut);
      final controller = GuardController(speech: speech, store: store);
      createdController = controller;
      if (!mounted) {
        controller.dispose();
        return;
      }
      selfTrace('setUp: controller xong, boot bat dau');
      setState(() {
        _controller = controller;
        _consented = store.consented;
        _error = null;
      });
      widget.onReady(controller);
      if (kSelfTest) setState(() => _consented = true);
      // boot() tự bắt lỗi và ghi vào statusMessage; ở đây chỉ bắt lỗi của phần
      // mở cài đặt để còn hiện màn hình sự cố
      await controller.boot();
      selfTrace('setUp: boot xong, phase=${controller.phase.name}');
      if (kSelfTest) {
        final check = SelfCheck(controller, silentOut: _silentOut);
        await check.run();
        selfTrace('setUp: selfcheck chay xong, ok=${check.ok}');
        check.finish();
      }
    } catch (e, st) {
      selfTrace('setUp THAT BAI: $e');
      debugPrint('startup failed: $e\n$st');
      createdController?.dispose();
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _controller = null;
      });
    }
  }

  void _retry() {
    // Controller cũ giữ isolate sherpa (~63 MB) + OrtSession + AudioPlayer. Thay
    // mà không đóng thì mỗi lần bấm "Thử lại" để lại nguyên một bộ máy chạy nền.
    _controller?.dispose();
    _controller = null;
    setState(() {
      _error = null;
    });
    _setUp();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) return _FatalScreen(_error!, onRetry: _retry);
    final controller = _controller;
    if (controller == null) return const _SplashScreen(text: 'Đang mở ứng dụng...');
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (!_consented) {
          return ConsentScreen(
            controller: controller,
            onAccepted: () => setState(() => _consented = true),
          );
        }
        if (controller.store.autoStart && controller.phase == GuardPhase.booting) {
          return const _SplashScreen(text: 'Đang chuẩn bị trợ lý thị giác AI...');
        }
        return HomeScreen(controller: controller);
      },
    );
  }
}

class _SplashScreen extends StatelessWidget {
  const _SplashScreen({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final p = Tone.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
            child: Semantics(
              liveRegion: true,
              label: 'Đang tải: $text',
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 34),
                decoration: BoxDecoration(
                  color: p.surface,
                  borderRadius: BorderRadius.circular(26),
                  border: Border.all(color: p.border, width: 1.8),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 76,
                      height: 76,
                      decoration: BoxDecoration(
                        color: p.accent.withValues(alpha: p.isDark ? 0.16 : 0.10),
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(color: p.accent.withValues(alpha: 0.5), width: 1.5),
                      ),
                      child: Icon(Icons.radar_rounded, size: 44, color: p.accent),
                    ),
                    const SizedBox(height: 18),
                    Text('VocalVision', style: Theme.of(context).textTheme.displaySmall),
                    const SizedBox(height: 22),
                    SizedBox(
                      width: 32,
                      height: 32,
                      child: CircularProgressIndicator(strokeWidth: 4, color: p.accent),
                    ),
                    const SizedBox(height: 16),
                    BodyText(text, color: p.dim),
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      decoration: BoxDecoration(
                        color: p.surfaceRaised,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: p.cyan.withValues(alpha: 0.35)),
                      ),
                      child: Column(
                        children: [
                          Text(
                            'Tác giả: Nguyễn Cảnh Thắng • Nguyễn Duy Quang',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: p.accent,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Lớp 12A1 • THPT Chu Văn An - Thái Nguyên',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              color: p.dim,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Màn hình lỗi khởi động. Im lặng ở đây là nguy hiểm nhất: người dùng không nhìn
/// thấy lỗi, chỉ thấy app không nói gì, rồi hiểu nhầm là "đường thoáng".
class _FatalScreen extends StatefulWidget {
  const _FatalScreen(this.message, {required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  State<_FatalScreen> createState() => _FatalScreenState();
}

class _FatalScreenState extends State<_FatalScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        HapticFeedback.heavyImpact();
      } catch (_) {}
      try {
        if (!mounted) return;
        SemanticsService.sendAnnouncement(
          View.of(context),
          'Lỗi khởi động: Ứng dụng chưa chạy được. ${widget.message}. Vui lòng bấm Thử lại hoặc Đọc hướng dẫn.',
          TextDirection.ltr,
        );
      } catch (_) {}
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = Tone.of(context);
    return Scaffold(
      body: SafeArea(
        child: Semantics(
          liveRegion: true,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
            children: [
              Text('Ứng dụng chưa chạy được', style: Theme.of(context).textTheme.displaySmall),
              const SizedBox(height: 16),
              BodyText(
                'App không mở được cài đặt, mô hình hoặc giọng nói. '
                'Khi app không nói gì thì chưa chắc đường đã thoáng.',
                color: p.dim,
              ),
              const SizedBox(height: 12),
              BodyText(widget.message, color: p.critical),
              const SizedBox(height: 32),
              BigButton(label: 'Thử lại', icon: Icons.refresh_rounded, onTap: widget.onRetry),
              const SizedBox(height: 12),
              BigButton(
                label: 'Đọc hướng dẫn',
                icon: Icons.help_rounded,
                color: p.surface,
                filled: false,
                onTap: () => pushScreen(context, const HelpScreen()),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
