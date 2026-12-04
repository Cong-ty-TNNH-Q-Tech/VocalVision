/// Màn hình canh đường: khung nhìn + hộp vật thể + bảng cảnh báo + hai nút.
///
/// Màn hình này phục vụ người KHÔNG nhìn được là chính, nên toàn bộ vùng màn hình
/// phía trên hoạt động như một **Bàn cảm ứng Mù (Blind Touchpad)**:
///  * **Chạm 1 lần bất kỳ đâu**: "Nói cho tôi biết trước mặt có gì" (`requestDescribe`).
///  * **Chạm đúp bất kỳ đâu**: Bật / Tắt tiếng nhanh (`toggleMute`).
///  * **Nhấn giữ bất kỳ đâu**: Mở Micro ra lệnh bằng giọng nói (`toggleVoiceCommand`).
///  * **Vuốt lên / Vuốt xuống bất kỳ đâu**: Tăng / Giảm tốc độ đọc (`stepSpeechSpeed`)
///    kèm đọc thử ngay.
///  * Bảng cảnh báo là `liveRegion`: TalkBack đọc lại khi nội dung đổi, không cần
///    tìm lại tiêu điểm.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/guard_controller.dart';
import '../engine/alert_engine.dart';
import '../engine/geometry.dart';
import '../engine/risk.dart';
import '../vision/depth_estimator.dart';
import '../vision/low_light.dart';
import 'copy.dart';
import 'kit.dart';

/// Số hộp vật thể tối đa hiển thị cùng lúc trên khung camera để tránh rối mắt.
const int kMaxOverlayBoxes = 4;

/// Lọc bỏ vật thể ở quá xa / không đáng chú ý (`Tier.none`, `Band.ignore`) và giữ
/// tối đa [maxCount] vật thể quan trọng nhất theo thứ tự đã xếp từ AlertEngine.
@visibleForTesting
List<TrackedObject> selectOverlayObjects(
  List<TrackedObject> objects, {
  int maxCount = kMaxOverlayBoxes,
}) {
  if (objects.isEmpty || maxCount <= 0) return const [];
  final out = <TrackedObject>[];
  for (final o in objects) {
    if (o.tier == Tier.none || o.band == Band.ignore) continue;
    out.add(o);
    if (out.length >= maxCount) break;
  }
  return out;
}

class GuardScreen extends StatefulWidget {
  const GuardScreen({super.key, required this.controller});

  final GuardController controller;

  @override
  State<GuardScreen> createState() => _GuardScreenState();
}

class _GuardScreenState extends State<GuardScreen> {
  static const int _doubleTapWindowMs = 320;
  int _lastTapMs = 0;
  double _dragDy = 0.0;
  bool _showCamera = true;

  @override
  void initState() {
    super.initState();
    // mở ca trực SAU khi khung hình đã có chỗ hiển thị trạng thái, để người dùng
    // thấy "Đang mở camera..." thay vì một màn hình đen không giải thích gì
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(widget.controller.startGuard());
    });
  }

  bool _stopping = false;

  @override
  void dispose() {
    // rời màn hình là hết ca. Chỉ gọi nếu chưa stopping và đang chạy
    if (!_stopping && widget.controller.phase == GuardPhase.running) {
      unawaited(widget.controller.stopGuard());
    }
    super.dispose();
  }

  Future<void> _stop() async {
    if (_stopping) return;
    _stopping = true;
    HapticFeedback.heavyImpact();
    await widget.controller.stopGuard();
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _showStopConfirmation() async {
    if (_stopping) return;
    final p = Tone.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: p.surfaceRaised,
        title: Text('Dừng canh đường?', style: TextStyle(color: p.fg, fontWeight: FontWeight.w800)),
        content: Text(
          'Ứng dụng sẽ ngừng phát hiện vật cản và tắt camera.',
          style: TextStyle(color: p.dim),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Tiếp tục canh', style: TextStyle(color: p.accent)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: p.critical),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('Dừng ngay', style: TextStyle(color: p.onCritical)),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _stop();
    }
  }

  /// Xử lý Chạm 1 lần (Hỏi trước mặt có gì) & Chạm đúp (Bật/Tắt tiếng nhanh)
  /// mà không gây trễ 300ms cho cú chạm đơn.
  void _handleBlindTap() {
    final c = widget.controller;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastTapMs <= _doubleTapWindowMs) {
      _lastTapMs = 0;
      c.cancelPendingDescribe();
      HapticFeedback.mediumImpact();
      unawaited(c.toggleMute());
      return;
    }
    _lastTapMs = now;
    HapticFeedback.selectionClick();
    c.requestDescribe();
  }

  void _onVerticalDragStart(DragStartDetails details) {
    _dragDy = 0.0;
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    _dragDy += details.delta.dy;
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    final c = widget.controller;
    final vy = details.velocity.pixelsPerSecond.dy;
    if (_dragDy <= -36.0 || vy <= -180.0) {
      // Vuốt lên -> Tăng tốc độ đọc (+0.15x) kèm đọc thử ngay
      _dragDy = 0.0;
      HapticFeedback.selectionClick();
      unawaited(c.stepSpeechSpeed(0.15));
    } else if (_dragDy >= 36.0 || vy >= 180.0) {
      // Vuốt xuống -> Giảm tốc độ đọc (-0.15x) kèm đọc thử ngay
      _dragDy = 0.0;
      HapticFeedback.selectionClick();
      unawaited(c.stepSpeechSpeed(-0.15));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final c = widget.controller;
      final p = Tone.of(context);
      final textScale = MediaQuery.textScalerOf(context).scale(100) / 100;
      final gap = textScale >= 2.5 ? 4.0 : 6.0;
      return PopScope(
        // nút back vật lý / Esc: nếu đang bật Màn hình đen thì mở sáng lại;
        // ngược lại mới dừng camera để không chạy ngầm.
        canPop: false,
        onPopInvokedWithResult: (didPop, result) {
          if (didPop) return;
          if (c.isPocketMode) {
            unawaited(c.setPocketMode(false));
          } else {
            unawaited(_stop());
          }
        },
        child: Scaffold(
          backgroundColor: c.isPocketMode ? Colors.black : p.bg,
          body: Stack(
            fit: StackFit.expand,
            children: [
              SafeArea(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    10,
                    textScale >= 2.5 ? 4 : 6,
                    10,
                    textScale >= 2.5 ? 6 : 10,
                  ),
                  child: Column(
                    children: [
                      _statusRow(context, c, p),
                      SizedBox(height: gap),
                      Expanded(child: _frameView(context, c)),
                      SizedBox(height: gap),
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        excludeFromSemantics: true,
                        onTap: _handleBlindTap,
                        onLongPress: () {
                          HapticFeedback.heavyImpact();
                          c.toggleVoiceCommand();
                        },
                        onVerticalDragStart: _onVerticalDragStart,
                        onVerticalDragUpdate: _onVerticalDragUpdate,
                        onVerticalDragEnd: _onVerticalDragEnd,
                        child: _alertPanel(context, c, p),
                      ),
                      SizedBox(height: gap),
                      _controls(context, c, p),
                    ],
                  ),
                ),
              ),
              if (c.isPocketMode)
                Positioned.fill(
                  child: _PocketBlackOverlay(
                    controller: c,
                    onUnlock: () => unawaited(c.setPocketMode(false)),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );

  static String _torchHudLabel(GuardController c) => switch (c.torchMode) {
    TorchMode.auto => c.isTorchOn ? 'Đèn: Tự động (BẬT)' : 'Đèn: Tự động',
    TorchMode.on => 'Đèn: BẬT',
    TorchMode.off => 'Đèn: TẮT',
  };

  static String _depthHudLabel(GuardController c) {
    if (!c.store.depthAssist) return 'Độ sâu: TẮT';
    final centerM = c.lastDepthAnalysis?.corridorMeters[Zone.center];
    if (centerM != null && centerM > 0 && centerM < 9.5) {
      return 'Độ sâu: ${centerM.toStringAsFixed(1)}m';
    }
    return 'Độ sâu: BẬT';
  }

  Widget _hudPill(
    TonePalette p, {
    required String text,
    required Color color,
    required IconData icon,
  }) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    decoration: BoxDecoration(
      color: p.isDark ? color.withValues(alpha: 0.11) : p.surface,
      borderRadius: BorderRadius.circular(999),
      border: Border.all(
        color: color.withValues(alpha: p.isDark ? 0.32 : 0.45),
        width: 1.0,
      ),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: color),
        const SizedBox(width: 5),
        Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ],
    ),
  );

  Widget _statusRow(BuildContext context, GuardController c, TonePalette p) {
    final source =
        c.source?.label ??
        switch (c.phase) {
          GuardPhase.booting => 'đang chuẩn bị',
          GuardPhase.starting => 'đang mở',
          GuardPhase.running => 'chưa rõ',
          GuardPhase.failed => 'lỗi',
          GuardPhase.stopped => 'đã dừng',
          GuardPhase.idle => '...',
        };
    final currentBrightness = Theme.of(context).brightness;
    final themeText = 'Giao diện: ${themeModeShortLabel(c.themeMode)}';
    return SizedBox(
      width: double.infinity,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            Semantics(
              button: c.source?.canSwitchCamera == true,
              label: c.source?.canSwitchCamera == true
                  ? 'Nguồn: $source. Bấm để đổi camera trước hoặc sau'
                  : 'Nguồn: $source',
              onTap: c.source?.canSwitchCamera == true ? c.switchCamera : null,
              child: GestureDetector(
                onTap: c.source?.canSwitchCamera == true ? c.switchCamera : null,
                excludeFromSemantics: true,
                child: _hudPill(
                  p,
                  text: c.phase == GuardPhase.failed
                      ? 'Nguồn: $source (Lỗi)'
                      : (c.phase == GuardPhase.running ? '$source • Quét' : source),
                  color: c.phase == GuardPhase.failed
                      ? p.critical
                      : (c.phase == GuardPhase.running ? p.info : p.warning),
                  icon: c.phase == GuardPhase.failed
                      ? Icons.error_outline_rounded
                      : (c.source?.canSwitchCamera == true
                          ? Icons.cameraswitch_rounded
                          : Icons.sensors_rounded),
                ),
              ),
            ),
            const SizedBox(width: 6),
            _hudPill(
              p,
              text: '${c.fps.toStringAsFixed(1)} fps',
              color: c.fps >= 3 ? p.info : p.accent,
              icon: Icons.speed_rounded,
            ),
            const SizedBox(width: 6),
            _hudPill(
              p,
              text: c.isListeningVoice
                  ? 'Đang nghe lệnh'
                  : (c.speech.muted ? 'Đang im lặng' : '3D Sonar: Bật'),
              color: c.isListeningVoice
                  ? p.accent
                  : (c.speech.muted ? p.critical : p.info),
              icon: c.isListeningVoice
                  ? Icons.mic_rounded
                  : (c.speech.muted ? Icons.volume_off_rounded : Icons.surround_sound_rounded),
            ),
            const SizedBox(width: 6),
            Semantics(
              button: true,
              label: 'Bật chế độ màn hình đen tiết kiệm pin',
              onTap: () => unawaited(c.setPocketMode(true)),
              child: GestureDetector(
                onTap: () => unawaited(c.setPocketMode(true)),
                excludeFromSemantics: true,
                child: _hudPill(
                  p,
                  text: 'Tắt màn hình',
                  color: p.cyan,
                  icon: Icons.dark_mode_rounded,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Semantics(
              button: true,
              label: '$themeText. Bấm để đổi giao diện Sáng, Tối hoặc Tự động.',
              onTap: () => unawaited(
                c.cycleThemeMode(currentBrightness: currentBrightness),
              ),
              child: GestureDetector(
                onTap: () => unawaited(
                  c.cycleThemeMode(currentBrightness: currentBrightness),
                ),
                excludeFromSemantics: true,
                child: _hudPill(
                  p,
                  text: themeText,
                  color: p.accent,
                  icon: themeModeIcon(c.themeMode),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Semantics(
              button: true,
              label: 'Đèn Flash trợ sáng ban đêm: ${_torchHudLabel(c)}. Bấm để chuyển chế độ.',
              onTap: () => unawaited(c.cycleTorchMode()),
              child: GestureDetector(
                onTap: () => unawaited(c.cycleTorchMode()),
                excludeFromSemantics: true,
                child: _hudPill(
                  p,
                  text: _torchHudLabel(c),
                  color: c.isTorchOn
                      ? p.warning
                      : (c.torchMode == TorchMode.auto ? p.accent : p.dim),
                  icon: c.isTorchOn
                      ? Icons.flashlight_on_rounded
                      : (c.torchMode == TorchMode.auto
                          ? Icons.flash_auto_rounded
                          : Icons.flashlight_off_rounded),
                ),
              ),
            ),
            const SizedBox(width: 6),
            _hudPill(
              p,
              text: _depthHudLabel(c),
              color: c.store.depthAssist ? p.cyan : p.dim,
              icon: Icons.layers_rounded,
            ),
            if (kDebugMode || c.isReplayMode) ...[
              const SizedBox(width: 6),
              Semantics(
                button: true,
                label: c.isSimulating
                    ? 'Thoát chế độ giả lập về camera thật'
                    : 'Demo giả lập tình huống vật cản cho máy ảo',
                onTap: c.isSimulating ? c.exitSimulation : c.triggerEmulatorSimulation,
                child: GestureDetector(
                  onTap: c.isSimulating ? c.exitSimulation : c.triggerEmulatorSimulation,
                  excludeFromSemantics: true,
                  child: _hudPill(
                    p,
                    text: c.isSimulating ? 'Thoát giả lập' : 'Demo giả lập',
                    color: c.isSimulating ? p.critical : p.warning,
                    icon: c.isSimulating ? Icons.close_rounded : Icons.smart_toy_rounded,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  static double _previewAspect(GuardController c) {
    final cam = c.source?.cameraController;
    if (cam != null && cam.value.isInitialized) {
      final raw = cam.value.aspectRatio;
      if (raw.isFinite && raw > 0) {
        return raw > 1.0 ? (1.0 / raw) : raw;
      }
    }
    return c.lastAspect > 0 ? c.lastAspect : (3 / 4);
  }

  Widget _frameView(BuildContext context, GuardController c) {
    final hint = c.isListeningVoice
        ? 'Đang nghe lệnh giọng nói...'
        : switch (c.phase) {
            GuardPhase.starting => 'Đang mở camera...',
            GuardPhase.booting => 'Đang chuẩn bị mô hình...',
            GuardPhase.failed => c.statusMessage ?? 'Không mở được camera',
            _ => guardTapHint,
          };
    final visibleObjects = selectOverlayObjects(c.lastObjects);
    final topTier = visibleObjects.isEmpty ? Tier.none : visibleObjects.first.tier;
    final borderColor = c.phase == GuardPhase.failed
        ? Tone.critical
        : (c.isListeningVoice
              ? Tone.accent
              : (topTier.rank >= 2 ? Tone.forTier(topTier) : Tone.borderLight));
    final hasLivePreview = _showCamera &&
        c.source?.cameraController != null &&
        c.source!.cameraController!.value.isInitialized;
    final textScale = MediaQuery.textScalerOf(context).scale(100) / 100;

    // Phát hiện trạng thái cảnh phố (Street Scene) từ cảnh báo gần đây
    final recentLogs = c.log.take(4).toList();
    bool hasRedLight = false;
    bool hasYellowLight = false;
    bool hasGreenLight = false;
    bool hasCrosswalk = false;

    for (final l in recentLogs) {
      final t = l.text.toLowerCase();
      if (t.contains('đèn đỏ') || t.contains('red light')) hasRedLight = true;
      if (t.contains('đèn vàng') || t.contains('yellow light')) hasYellowLight = true;
      if (t.contains('đèn xanh') || t.contains('green light')) hasGreenLight = true;
      if (t.contains('vạch qua đường') || t.contains('crosswalk')) hasCrosswalk = true;
    }

    return Semantics(
      button: true,
      label:
          'Nghe mô tả phía trước. Chạm 1 lần để hỏi có gì, chạm đúp để tắt bật tiếng, nhấn giữ để ra lệnh giọng nói, vuốt lên xuống để chỉnh tốc độ đọc.',
      onTap: _handleBlindTap,
      onLongPress: c.toggleVoiceCommand,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _handleBlindTap,
        onLongPress: () {
          HapticFeedback.heavyImpact();
          c.toggleVoiceCommand();
        },
        onVerticalDragStart: _onVerticalDragStart,
        onVerticalDragUpdate: _onVerticalDragUpdate,
        onVerticalDragEnd: _onVerticalDragEnd,
        excludeFromSemantics: true,
        child: Container(
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF0A1426), Color(0xFF050912)],
            ),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: borderColor,
              width: topTier.rank >= 3 || c.isListeningVoice ? 2.4 : 1.4,
            ),
            boxShadow: [
              BoxShadow(
                color: (topTier.rank >= 2 ? Tone.forTier(topTier) : Tone.accent)
                    .withValues(alpha: topTier.rank >= 2 ? 0.14 : 0.06),
                blurRadius: 20,
                spreadRadius: 1,
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 1 & 2. Camera Preview thật (khóa đúng tỉ lệ dọc) + HUD Radar / hộp AI đồng trục
              if (hasLivePreview)
                Center(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(23),
                    child: AspectRatio(
                      aspectRatio: _previewAspect(c),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          CameraPreview(c.source!.cameraController!),
                          ColoredBox(color: Colors.black.withValues(alpha: 0.14)),
                          RepaintBoundary(
                            child: CustomPaint(
                              painter: _BoxOverlay(
                                c.lastObjects,
                                depthHazards: c.lastDepthAnalysis?.hazards ?? const [],
                                isLiveCamera: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              else
                Positioned.fill(
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: _BoxOverlay(
                        c.lastObjects,
                        depthHazards: c.lastDepthAnalysis?.hazards ?? const [],
                        isLiveCamera: false,
                      ),
                    ),
                  ),
                ),

              // 3. Banner cảnh báo rõ ràng + nút chuyển cảnh nhanh khi đang chạy giả lập
              if (c.isSimulating)
                Positioned(
                  top: 10,
                  left: 10,
                  right: 10,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                    decoration: BoxDecoration(
                      color: Tone.bg.withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Tone.critical, width: 1.5),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.45),
                          blurRadius: 10,
                        ),
                      ],
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.smart_toy_rounded, color: Tone.critical, size: 18),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'GIẢ LẬP ${c.simStep}/${GuardController.kSimTotalSteps}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              color: Tone.fg,
                              letterSpacing: 0.2,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Semantics(
                          button: true,
                          label: 'Chuyển sang cảnh giả lập tiếp theo',
                          child: GestureDetector(
                            onTap: c.triggerEmulatorSimulation,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: Tone.accent,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Text(
                                'CẢNH TIẾP ▸',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.black,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Semantics(
                          button: true,
                          label: 'Thoát chế độ giả lập',
                          child: GestureDetector(
                            onTap: c.exitSimulation,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: Tone.critical,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Text(
                                'THOÁT',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.black,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              // 4. Các nút điều khiển camera: gọn nhẹ phía trên thanh gợi ý đáy
              if (c.source?.cameraController != null &&
                  c.source!.cameraController!.value.isInitialized)
                Positioned(
                  bottom: 46,
                  right: 10,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Nút xoay / đổi camera (sau <-> trước)
                      if (c.source?.canSwitchCamera == true) ...[
                        Semantics(
                          button: true,
                          label: 'Xoay camera. Đang là ${c.sourceLabel}. Bấm để chuyển giữa camera sau và camera trước',
                          child: Material(
                            color: Tone.surfaceRaised.withValues(alpha: 0.90),
                            borderRadius: BorderRadius.circular(14),
                            child: InkWell(
                              onTap: c.switchCamera,
                              borderRadius: BorderRadius.circular(14),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: Tone.accent,
                                    width: 1.2,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.flip_camera_android_rounded,
                                      size: 15,
                                      color: Tone.accent,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      c.sourceLabel.contains('trước') ? 'Cam trước' : 'Cam sau',
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w800,
                                        color: Tone.accent,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],

                      // Nút chuyển đổi nhanh Camera thật / Radar tối OLED
                      Semantics(
                        button: true,
                        label: _showCamera ? 'Chuyển sang chế độ Radar nền tối OLED' : 'Bật xem hình ảnh camera',
                        child: Material(
                          color: Tone.surfaceRaised.withValues(alpha: 0.88),
                          borderRadius: BorderRadius.circular(14),
                          child: InkWell(
                            onTap: () {
                              HapticFeedback.selectionClick();
                              setState(() => _showCamera = !_showCamera);
                            },
                            borderRadius: BorderRadius.circular(14),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: _showCamera ? Tone.accent : Tone.border,
                                  width: 1.2,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _showCamera ? Icons.videocam_rounded : Icons.radar_rounded,
                                    size: 15,
                                    color: _showCamera ? Tone.accent : Tone.dim,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    _showCamera ? 'Camera: BẬT' : 'Radar OLED',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w800,
                                      color: _showCamera ? Tone.accent : Tone.dim,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

              // Street Scene HUD: Chỉ hiện khi thực sự thấy Đèn giao thông hoặc Vạch qua đường
              if (!c.isSimulating &&
                  (hasRedLight || hasYellowLight || hasGreenLight || hasCrosswalk))
                Positioned(
                  top: 10,
                  left: 12,
                  right: 12,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      if (hasRedLight || hasYellowLight || hasGreenLight)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: Tone.bg.withValues(alpha: 0.82),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: Tone.borderLight, width: 1.2),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _trafficDot(Tone.critical, active: hasRedLight),
                              const SizedBox(width: 5),
                              _trafficDot(Tone.warning, active: hasYellowLight),
                              const SizedBox(width: 5),
                              _trafficDot(Tone.info, active: hasGreenLight),
                              const SizedBox(width: 6),
                              Text(
                                hasRedLight ? 'ĐÈN ĐỎ' : (hasYellowLight ? 'ĐÈN VÀNG' : 'ĐÈN XANH'),
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w800,
                                  color: hasRedLight
                                      ? Tone.critical
                                      : (hasYellowLight ? Tone.warning : Tone.info),
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        const SizedBox.shrink(),

                      // Crosswalk HUD Badge nếu nhận diện có vạch qua đường
                      if (hasCrosswalk)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: Tone.cyan.withValues(alpha: 0.20),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Tone.cyan.withValues(alpha: 0.7), width: 1.2),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.view_week_rounded, color: Tone.cyan, size: 14),
                              SizedBox(width: 5),
                              Text(
                                'VẠCH QUA ĐƯỜNG',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w800,
                                  color: Tone.cyan,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),

              if (c.phase == GuardPhase.running &&
                  visibleObjects.isEmpty &&
                  (c.lastDepthAnalysis?.hazards.isEmpty ?? true))
                Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (textScale < 2.0) ...[
                          Container(
                            width: 58,
                            height: 58,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: Tone.accent.withValues(alpha: 0.08),
                              border: Border.all(
                                color: Tone.accent.withValues(alpha: 0.35),
                                width: 1.5,
                              ),
                            ),
                            child: const Icon(
                              Icons.radar_rounded,
                              color: Tone.accent,
                              size: 28,
                            ),
                          ),
                          const SizedBox(height: 10),
                        ],
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          decoration: BoxDecoration(
                            color: Tone.surface.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: Tone.borderLight.withValues(alpha: 0.65)),
                          ),
                          child: Text(
                            'Không thấy vật nào trong tầm',
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: textScale >= 2.0 ? 15 : 14.5,
                              color: Tone.dim,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              // Chỉ dẫn Blind Touchpad gọn nhẹ ở mép dưới khung
              Positioned(
                left: 10,
                right: 10,
                bottom: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                  decoration: BoxDecoration(
                    color: Tone.bg.withValues(alpha: 0.76),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Tone.border.withValues(alpha: 0.85)),
                  ),
                  child: Text(
                    hint,
                    textAlign: TextAlign.center,
                    maxLines: textScale >= 1.8 ? 1 : 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: c.phase == GuardPhase.failed ? Tone.critical : Tone.dim,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _trafficDot(Color color, {required bool active}) {
    return Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: active ? color : color.withValues(alpha: 0.25),
        boxShadow: active
            ? [
                BoxShadow(
                  color: color.withValues(alpha: 0.9),
                  blurRadius: 6,
                  spreadRadius: 1,
                ),
              ]
            : null,
      ),
    );
  }

  /// Dynamic Alert Banner tự động co giãn, chữ to đậm, gọn tối đa để nhường diện tích cho khung nhận diện.
  Widget _alertPanel(BuildContext context, GuardController c, TonePalette p) {
    final scale = MediaQuery.textScalerOf(context).scale(100) / 100;
    final lines = c.log.take(2).toList();
    final latestTier = lines.isEmpty ? Tier.none : lines.first.tier;
    final tierColor = latestTier.rank >= 2 ? p.forTier(latestTier) : p.border;

    return Semantics(
      liveRegion: true,
      label: lines.isEmpty
          ? 'Chưa có cảnh báo nào'
          : [for (final l in lines) l.text].join('. '),
      child: ExcludeSemantics(
        child: Container(
          constraints: BoxConstraints(
            minHeight: lines.isEmpty ? (46 / scale).clamp(36.0, 46.0) : (52 / scale).clamp(40.0, 52.0),
            maxHeight: lines.isEmpty ? (58 / scale).clamp(44.0, 58.0) : (106 / scale).clamp(56.0, 106.0),
          ),
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: lines.isEmpty
                ? p.surface.withValues(alpha: p.isDark ? 0.72 : 0.92)
                : p.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: latestTier.rank >= 2
                  ? tierColor.withValues(alpha: 0.75)
                  : p.border,
              width: latestTier.rank >= 3 ? 2.0 : 1.2,
            ),
          ),
          child: lines.isEmpty
              ? Center(
                  child: Text(
                    'App đang im = chưa thấy gì cần nói.',
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontSize: 14.5,
                      color: p.dim,
                    ),
                  ),
                )
              : SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var idx = 0; idx < lines.length; idx++)
                        Padding(
                          padding: EdgeInsets.only(bottom: idx == lines.length - 1 ? 0 : 4),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(top: 2, right: 8),
                                child: Icon(
                                  switch (lines[idx].tier) {
                                    Tier.critical => Icons.warning_rounded,
                                    Tier.warning => Icons.error_outline_rounded,
                                    Tier.info => Icons.info_outline_rounded,
                                    _ => Icons.circle,
                                  },
                                  color: p.forTier(lines[idx].tier).withValues(
                                    alpha: idx == 0 ? 1.0 : 0.85,
                                  ),
                                  size: lines[idx].tier.rank >= 3 ? 20 : 17,
                                ),
                              ),
                              Flexible(
                                child: Text(
                                  lines[idx].text,
                                  style: TextStyle(
                                    fontSize: idx == 0
                                        ? (lines[idx].tier.rank >= 3 ? 19 : 17)
                                        : 14.5,
                                    fontWeight: idx == 0 && lines[idx].tier.rank >= 3
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                    color: p.forTier(lines[idx].tier).withValues(
                                      alpha: idx == 0 ? 1.0 : 0.85,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }

  Widget _dockAction(
    TonePalette p, {
    required String label,
    String? subLabel,
    String? semanticHint,
    required IconData icon,
    required Color color,
    required bool filled,
    required VoidCallback onTap,
    VoidCallback? onLongPress,
    bool compactHeight = false,
  }) {
    final resolved = p.adapt(color);
    final isSurface = resolved.toARGB32() == p.surface.toARGB32();
    final isCritical = resolved.toARGB32() == p.critical.toARGB32();
    final useFilled = filled && !isSurface;
    final fg = useFilled ? (isCritical ? p.onCritical : p.onAccent) : p.fg;
    final edge = useFilled ? resolved.withValues(alpha: 0.9) : p.borderLight;
    final gradient = useFilled && isCritical
        ? p.criticalGradient
        : (useFilled && resolved.toARGB32() == p.accent.toARGB32()
              ? p.accentGradient
              : null);

    return Semantics(
      button: true,
      label: semanticHint == null ? label : '$label. $semanticHint',
      child: Material(
        color: useFilled && gradient == null
            ? resolved
            : (useFilled ? Colors.transparent : p.surface),
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          onTap: () {
            HapticFeedback.lightImpact();
            onTap();
          },
          onLongPress: onLongPress == null
              ? null
              : () {
                  HapticFeedback.heavyImpact();
                  onLongPress();
                },
          borderRadius: BorderRadius.circular(18),
          child: ExcludeSemantics(
            child: Container(
              constraints: BoxConstraints(minHeight: compactHeight ? 54 : 68),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                gradient: gradient != null
                    ? LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: gradient,
                      )
                    : null,
                border: Border.all(color: edge, width: 1.3),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 22, color: fg),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: subLabel != null
                          ? CrossAxisAlignment.start
                          : CrossAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: fg,
                          ),
                        ),
                        if (subLabel != null)
                          Text(
                            subLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: fg.withValues(alpha: p.isDark ? 0.78 : 0.88),
                            ),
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
    );
  }

  Widget _controls(BuildContext context, GuardController c, TonePalette p) {
    final scale = MediaQuery.textScalerOf(context).scale(100) / 100;
    final width = MediaQuery.sizeOf(context).width;
    final muteLabel = c.speech.muted ? 'Bật tiếng' : 'Im lặng';
    final muteIcon = c.speech.muted ? Icons.volume_off_rounded : Icons.volume_up_rounded;

    if (scale < 1.5 && width >= 340) {
      return Row(
        children: [
          Expanded(
            flex: 4,
            child: _dockAction(
              p,
              label: muteLabel,
              icon: muteIcon,
              color: c.speech.muted ? p.accent : p.surface,
              filled: c.speech.muted,
              onTap: c.toggleMute,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 6,
            child: _dockAction(
              p,
              label: 'Dừng',
              subLabel: (width >= 360 && scale < 1.2) ? 'Giữ để dừng ngay' : null,
              semanticHint: 'Nhấn giữ để dừng ngay hoặc chạm để xác nhận',
              icon: Icons.stop_rounded,
              color: p.critical,
              filled: true,
              onTap: _showStopConfirmation,
              onLongPress: _stop,
            ),
          ),
        ],
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _dockAction(
          p,
          label: muteLabel,
          icon: muteIcon,
          color: c.speech.muted ? p.accent : p.surface,
          filled: c.speech.muted,
          compactHeight: true,
          onTap: c.toggleMute,
        ),
        const SizedBox(height: 6),
        _dockAction(
          p,
          label: 'Dừng',
          semanticHint: 'Nhấn giữ để dừng ngay hoặc chạm để xác nhận',
          icon: Icons.stop_rounded,
          color: p.critical,
          filled: true,
          compactHeight: true,
          onTap: _showStopConfirmation,
          onLongPress: _stop,
        ),
      ],
    );
  }
}

/// Vẽ HUD radar 3 luồng không gian (Trái - Chính diện - Phải) + hộp phát hiện lên khung nhìn.
class _BoxOverlay extends CustomPainter {
  _BoxOverlay(
    this.objects, {
    this.depthHazards = const [],
    this.isLiveCamera = false,
  });

  final List<TrackedObject> objects;
  final List<DepthHazard> depthHazards;
  final bool isLiveCamera;

  static String _capFirst(String s) =>
      s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

  Rect _placeLabelRect(
    Rect boxRect,
    double pillWidth,
    double pillHeight,
    Size canvasSize,
    List<Rect> placed,
  ) {
    final minTop = isLiveCamera ? 34.0 : 52.0;
    final maxTop = math.max(minTop, canvasSize.height - pillHeight - 52.0);
    final left = boxRect.left
        .clamp(8.0, math.max(8.0, canvasSize.width - pillWidth - 8.0))
        .toDouble();

    bool collides(Rect candidate) {
      final padded = candidate.inflate(2.0);
      for (final p in placed) {
        if (padded.overlaps(p)) return true;
      }
      return false;
    }

    var top = boxRect.top - pillHeight - 4.0;
    if (top < minTop) {
      top = (boxRect.top + 6.0).clamp(minTop, maxTop).toDouble();
    } else {
      top = top.clamp(minTop, maxTop).toDouble();
    }
    var candidate = Rect.fromLTWH(left, top, pillWidth, pillHeight);

    if (collides(candidate)) {
      final insideTop = (boxRect.top + 6.0).clamp(minTop, maxTop).toDouble();
      final alt = Rect.fromLTWH(left, insideTop, pillWidth, pillHeight);
      if (!collides(alt)) {
        candidate = alt;
      } else {
        for (var attempt = 0; attempt < 4 && collides(candidate); attempt++) {
          final hit = placed.firstWhere(
            (p) => candidate.inflate(2.0).overlaps(p),
            orElse: () => candidate,
          );
          final nextTop = (hit.bottom + 4.0).clamp(minTop, maxTop).toDouble();
          if ((nextTop - candidate.top).abs() < 0.5) break;
          candidate = Rect.fromLTWH(left, nextTop, pillWidth, pillHeight);
        }
      }
    }

    placed.add(candidate);
    return candidate;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    final visible = selectOverlayObjects(objects);

    // Phân tích mức rủi ro tối đa của từng luồng không gian (Trái - Chính diện - Phải)
    Tier maxLeftTier = Tier.none;
    Tier maxCenterTier = Tier.none;
    Tier maxRightTier = Tier.none;

    for (final o in visible) {
      switch (o.zone) {
        case Zone.left:
          if (o.tier.rank > maxLeftTier.rank) maxLeftTier = o.tier;
        case Zone.center:
          if (o.tier.rank > maxCenterTier.rank) maxCenterTier = o.tier;
        case Zone.right:
          if (o.tier.rank > maxRightTier.rank) maxRightTier = o.tier;
      }
    }
    for (final h in depthHazards) {
      switch (h.zone) {
        case Zone.left:
          if (h.tier.rank > maxLeftTier.rank) maxLeftTier = h.tier;
        case Zone.center:
          if (h.tier.rank > maxCenterTier.rank) maxCenterTier = h.tier;
        case Zone.right:
          if (h.tier.rank > maxRightTier.rank) maxRightTier = h.tier;
      }
    }

    final laneWidth = size.width / 3.0;

    // Tô nhẹ từng hành lang theo mức rủi ro phản hồi (camera thật làm siêu nhẹ để khỏi rối mắt)
    final warnAlpha = isLiveCamera ? 0.04 : 0.07;
    final critAlpha = isLiveCamera ? 0.08 : 0.13;
    if (maxLeftTier.rank >= 2) {
      canvas.drawRect(
        Rect.fromLTWH(0, 0, laneWidth, size.height),
        Paint()..color = Tone.forTier(maxLeftTier).withValues(alpha: maxLeftTier.rank >= 3 ? critAlpha : warnAlpha),
      );
    }
    if (maxCenterTier.rank >= 2) {
      canvas.drawRect(
        Rect.fromLTWH(laneWidth, 0, laneWidth, size.height),
        Paint()..color = Tone.forTier(maxCenterTier).withValues(alpha: maxCenterTier.rank >= 3 ? critAlpha : warnAlpha),
      );
    } else if (!isLiveCamera) {
      canvas.drawRect(
        Rect.fromLTWH(laneWidth, 0, laneWidth, size.height),
        Paint()..color = Tone.accent.withValues(alpha: 0.04),
      );
    }
    if (maxRightTier.rank >= 2) {
      canvas.drawRect(
        Rect.fromLTWH(laneWidth * 2, 0, laneWidth, size.height),
        Paint()..color = Tone.forTier(maxRightTier).withValues(alpha: maxRightTier.rank >= 3 ? critAlpha : warnAlpha),
      );
    }

    // Vạch chia 3 luồng Trái / Chính diện / Phải
    final guide = Paint()
      ..color = Colors.white.withValues(alpha: isLiveCamera ? 0.10 : 0.14)
      ..strokeWidth = isLiveCamera ? 0.9 : 1.0;
    final guideTop = isLiveCamera ? 28.0 : 38.0;
    for (final fx in const [1 / 3, 2 / 3]) {
      final x = size.width * fx;
      canvas.drawLine(Offset(x, guideTop), Offset(x, size.height - 46), guide);
    }

    // Nhãn 3 luồng đặt gọn ở mép trên Radar
    final laneLabelY = isLiveCamera ? 12.0 : 48.0;
    _drawLaneLabel(canvas, 'TRÁI', Offset(laneWidth * 0.5, laneLabelY), maxLeftTier, compact: isLiveCamera);
    _drawLaneLabel(canvas, 'CHÍNH DIỆN', Offset(laneWidth * 1.5, laneLabelY), maxCenterTier, compact: isLiveCamera);
    _drawLaneLabel(canvas, 'PHẢI', Offset(laneWidth * 2.5, laneLabelY), maxRightTier, compact: isLiveCamera);

    // Lưới radar khoảng cách + 4 góc ngắm chỉ vẽ ở chế độ Radar OLED để giữ camera thật thoáng
    if (!isLiveCamera) {
      final horizonPaint = Paint()
        ..color = Colors.white.withValues(alpha: 0.09)
        ..strokeWidth = 1;
      for (final (fy, distText) in const [(0.34, '5m'), (0.56, '3m'), (0.76, '1.5m')]) {
        final y = size.height * fy;
        canvas.drawLine(Offset(18, y), Offset(size.width - 52, y), horizonPaint);
        _drawDistanceTag(canvas, distText, size.width - 12, y);
      }

      final bracketPaint = Paint()
        ..color = Tone.accent.withValues(alpha: 0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round;
      const m = 12.0;
      const len = 20.0;
      canvas.drawLine(const Offset(m, m), const Offset(m + len, m), bracketPaint);
      canvas.drawLine(const Offset(m, m), const Offset(m, m + len), bracketPaint);
      canvas.drawLine(Offset(size.width - m, m), Offset(size.width - m - len, m), bracketPaint);
      canvas.drawLine(Offset(size.width - m, m), Offset(size.width - m, m + len), bracketPaint);
      canvas.drawLine(Offset(m, size.height - m), Offset(m + len, size.height - m), bracketPaint);
      canvas.drawLine(Offset(m, size.height - m), Offset(m, size.height - m - len), bracketPaint);
      canvas.drawLine(
        Offset(size.width - m, size.height - m),
        Offset(size.width - m - len, size.height - m),
        bracketPaint,
      );
      canvas.drawLine(
        Offset(size.width - m, size.height - m),
        Offset(size.width - m, size.height - m - len),
        bracketPaint,
      );
    }

    final placedLabels = <Rect>[];

    // Vẽ tối đa 4 hộp vật thể quan trọng nhất theo phân cấp: vật #1 nổi bật, vật phụ thanh mảnh
    for (var i = 0; i < visible.length; i++) {
      final o = visible[i];
      if (o.boxNorm.length != 4 || o.boxNorm[2] <= 0 || o.boxNorm[3] <= 0) {
        continue;
      }
      final rect = Rect.fromLTWH(
        o.boxNorm[0] * size.width,
        o.boxNorm[1] * size.height,
        o.boxNorm[2] * size.width,
        o.boxNorm[3] * size.height,
      );
      final color = Tone.forTier(o.tier);
      final isPrimary = i == 0 && o.tier.rank >= Tier.warning.rank;
      final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(8));

      canvas.drawRRect(
        rrect,
        Paint()..color = color.withValues(alpha: isPrimary ? 0.10 : 0.05),
      );

      final stroke = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = isPrimary ? (o.tier.rank >= 3 ? 2.8 : 2.2) : 1.5;
      canvas.drawRRect(rrect, stroke);

      if (isPrimary) {
        final cornerLen = math.min(14.0, math.min(rect.width, rect.height) * 0.25);
        if (cornerLen >= 4.0) {
          final cornerPaint = Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = o.tier.rank >= 3 ? 3.8 : 2.8
            ..strokeCap = StrokeCap.round;
          canvas.drawLine(rect.topLeft, rect.topLeft + Offset(cornerLen, 0), cornerPaint);
          canvas.drawLine(rect.topLeft, rect.topLeft + Offset(0, cornerLen), cornerPaint);
          canvas.drawLine(rect.topRight, rect.topRight + Offset(-cornerLen, 0), cornerPaint);
          canvas.drawLine(rect.topRight, rect.topRight + Offset(0, cornerLen), cornerPaint);
          canvas.drawLine(rect.bottomLeft, rect.bottomLeft + Offset(cornerLen, 0), cornerPaint);
          canvas.drawLine(rect.bottomLeft, rect.bottomLeft + Offset(0, -cornerLen), cornerPaint);
          canvas.drawLine(rect.bottomRight, rect.bottomRight + Offset(-cornerLen, 0), cornerPaint);
          canvas.drawLine(rect.bottomRight, rect.bottomRight + Offset(0, -cornerLen), cornerPaint);
        }
      }

      final isApproaching = (o.closingSpeed ?? 0) > 0.3;
      final approachText = isApproaching ? ' ▲' : '';
      final labelText = '${_capFirst(o.nameVi)} · ${o.meters.toStringAsFixed(1)}m$approachText';

      final label = TextPainter(
        text: TextSpan(
          text: labelText,
          style: TextStyle(
            fontSize: isPrimary ? 13.5 : 12.0,
            fontWeight: FontWeight.w800,
            color: isPrimary ? Colors.black : color,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final pillWidth = label.width + 12;
      final pillHeight = label.height + 5;
      final pillRect = _placeLabelRect(rect, pillWidth, pillHeight, size, placedLabels);
      final pillRRect = RRect.fromRectAndRadius(pillRect, const Radius.circular(6));

      if (isPrimary) {
        canvas.drawRRect(pillRRect, Paint()..color = color);
      } else {
        canvas.drawRRect(pillRRect, Paint()..color = Tone.bg.withValues(alpha: 0.86));
        canvas.drawRRect(
          pillRRect,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2,
        );
      }
      label.paint(canvas, Offset(pillRect.left + 6, pillRect.top + 2.5));
    }

    // Vẽ thêm vùng cảnh báo vật cản lạ / bậc tụt từ Depth Anything V2 (nét đứt)
    for (final h in depthHazards) {
      if (h.regionNorm.length != 4 || h.regionNorm[2] <= 0 || h.regionNorm[3] <= 0) {
        continue;
      }
      final rect = Rect.fromLTWH(
        h.regionNorm[0] * size.width,
        h.regionNorm[1] * size.height,
        h.regionNorm[2] * size.width,
        h.regionNorm[3] * size.height,
      );
      final color = h.tier == Tier.critical ? Tone.critical : Tone.cyan;
      canvas.drawRect(rect, Paint()..color = color.withValues(alpha: 0.12));
      _drawDashedRect(canvas, rect, color, strokeWidth: 2.2);

      final tag = h.type == DepthHazardType.dropOff
          ? 'Bậc xuống / hố · ${h.meters.toStringAsFixed(1)}m'
          : 'Vật cản lạ · ${h.meters.toStringAsFixed(1)}m';
      final label = TextPainter(
        text: TextSpan(
          text: tag,
          style: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w800,
            color: Colors.black,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final pillWidth = label.width + 12;
      final pillHeight = label.height + 5;
      final pillRect = _placeLabelRect(rect, pillWidth, pillHeight, size, placedLabels);
      canvas.drawRRect(
        RRect.fromRectAndRadius(pillRect, const Radius.circular(6)),
        Paint()..color = color,
      );
      label.paint(canvas, Offset(pillRect.left + 6, pillRect.top + 2.5));
    }
  }

  void _drawDashedRect(
    Canvas canvas,
    Rect rect,
    Color color, {
    double strokeWidth = 2.4,
    double dashLen = 9.0,
    double gapLen = 6.0,
  }) {
    final p = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke;

    void drawSeg(Offset a, Offset b) {
      final dx = b.dx - a.dx;
      final dy = b.dy - a.dy;
      final dist = math.sqrt(dx * dx + dy * dy);
      if (dist <= 0) return;
      final ux = dx / dist;
      final uy = dy / dist;
      var pos = 0.0;
      while (pos < dist) {
        final end = math.min(pos + dashLen, dist);
        canvas.drawLine(
          Offset(a.dx + ux * pos, a.dy + uy * pos),
          Offset(a.dx + ux * end, a.dy + uy * end),
          p,
        );
        pos += dashLen + gapLen;
      }
    }

    drawSeg(rect.topLeft, rect.topRight);
    drawSeg(rect.topRight, rect.bottomRight);
    drawSeg(rect.bottomRight, rect.bottomLeft);
    drawSeg(rect.bottomLeft, rect.topLeft);
  }

  void _drawLaneLabel(
    Canvas canvas,
    String text,
    Offset center,
    Tier tier, {
    bool compact = false,
  }) {
    final color = tier.rank >= 2
        ? Tone.forTier(tier)
        : Colors.white.withValues(alpha: compact ? 0.45 : 0.38);
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: compact ? 11.5 : 13.5,
          fontWeight: FontWeight.w800,
          color: color,
          letterSpacing: 0.6,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, Offset(center.dx - painter.width / 2, center.dy));
  }

  void _drawDistanceTag(Canvas canvas, String text, double rightX, double centerY) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: Colors.white.withValues(alpha: 0.42),
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, Offset(rightX - painter.width, centerY - painter.height / 2));
  }

  @override
  bool shouldRepaint(_BoxOverlay old) =>
      old.isLiveCamera != isLiveCamera ||
      !identical(old.objects, objects) ||
      !identical(old.depthHazards, depthHazards);
}

/// Màn hình đen thuần OLED (#000000) cho Chế độ Tiết Kiệm Pin / Bỏ Túi ("Pocket Mode").
///
/// Chặn toàn bộ chạm nhầm vào màn hình bên dưới, hạ sáng xuống mức tối thiểu
/// (qua `MainActivity.kt` trên Android), nhưng vẫn giữ Camera + YOLO + giọng nói
/// chạy liên tục. Chỉ mở lại khi nhấn giữ hoặc chạm 3 lần liên tiếp.
class _PocketBlackOverlay extends StatefulWidget {
  const _PocketBlackOverlay({
    required this.controller,
    required this.onUnlock,
  });

  final GuardController controller;
  final VoidCallback onUnlock;

  @override
  State<_PocketBlackOverlay> createState() => _PocketBlackOverlayState();
}

class _PocketBlackOverlayState extends State<_PocketBlackOverlay> {
  int _tapCount = 0;
  Timer? _tapResetTimer;

  @override
  void dispose() {
    _tapResetTimer?.cancel();
    super.dispose();
  }

  void _handleTap() {
    _tapResetTimer?.cancel();
    setState(() => _tapCount++);
    if (_tapCount >= 3) {
      _tapCount = 0;
      HapticFeedback.heavyImpact();
      widget.onUnlock();
      return;
    }
    HapticFeedback.selectionClick();
    _tapResetTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _tapCount = 0);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final latestAlert = c.log.isEmpty ? null : c.log.first;
    return Semantics(
      button: true,
      label:
          'Chế độ màn hình đen tiết kiệm pin đang bật. Camera vẫn đang quét. '
          'Nhấn giữ hoặc chạm ba lần liên tiếp để mở lại màn hình.',
      onLongPress: widget.onUnlock,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: _handleTap,
        onLongPress: () {
          _tapResetTimer?.cancel();
          _tapCount = 0;
          HapticFeedback.heavyImpact();
          widget.onUnlock();
        },
        onVerticalDragStart: (_) {},
        onHorizontalDragStart: (_) {},
        child: Container(
          color: Colors.black,
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 68,
                  height: 68,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: const Color(0xFF283A52),
                      width: 1.4,
                    ),
                  ),
                  child: const Icon(
                    Icons.dark_mode_rounded,
                    size: 32,
                    color: Color(0xFF4F7396),
                  ),
                ),
                const SizedBox(height: 18),
                const Text(
                  'MÀN HÌNH ĐEN • TIẾT KIỆM PIN',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.9,
                    color: Color(0xFF5D7FA3),
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Camera & giọng nói vẫn đang quét',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF425872),
                  ),
                ),
                if (latestAlert != null) ...[
                  const SizedBox(height: 20),
                  Text(
                    latestAlert.text,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: Tone.forTier(latestAlert.tier).withValues(alpha: 0.52),
                    ),
                  ),
                ],
                const SizedBox(height: 28),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: const Color(0xFF1B2738)),
                  ),
                  child: Text(
                    _tapCount > 0
                        ? 'Chạm thêm ${3 - _tapCount} lần để mở sáng'
                        : 'Nhấn giữ hoặc chạm 3 lần để mở sáng',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF587391),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
