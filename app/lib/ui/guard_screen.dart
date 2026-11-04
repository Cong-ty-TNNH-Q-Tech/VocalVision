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

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/guard_controller.dart';
import '../engine/alert_engine.dart';
import '../engine/geometry.dart';
import '../engine/risk.dart';
import 'copy.dart';
import 'kit.dart';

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
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Tone.surface,
        title: const Text('Dừng canh đường?'),
        content: const Text('Ứng dụng sẽ ngừng phát hiện vật cản và tắt camera.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Tiếp tục canh'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Tone.critical),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Dừng ngay'),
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
      final textScale = MediaQuery.textScalerOf(context).scale(100) / 100;
      final gap = textScale >= 2.5 ? 4.0 : 8.0;
      return PopScope(
        // nút back vật lý / Esc: phải dừng camera chứ không được để chạy ngầm
        canPop: false,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop) unawaited(_stop());
        },
        child: Scaffold(
          body: SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, textScale >= 2.5 ? 4 : 10, 16, textScale >= 2.5 ? 6 : 14),
              child: Column(
                children: [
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
                    child: _statusRow(c),
                  ),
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
                    child: _alertPanel(context, c),
                  ),
                  SizedBox(height: gap),
                  _controls(c),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _statusRow(GuardController c) {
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
    final scale = MediaQuery.textScalerOf(context).scale(100) / 100;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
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
            child: StatusChip(
              text: c.phase == GuardPhase.failed
                  ? 'Nguồn: $source (Lỗi)'
                  : (c.phase == GuardPhase.running ? 'Nguồn: $source (Đang quét)' : 'Nguồn: $source'),
              color: c.phase == GuardPhase.failed
                  ? Tone.critical
                  : (c.phase == GuardPhase.running ? Tone.info : Tone.warning),
              icon: c.phase == GuardPhase.failed
                  ? Icons.error_outline_rounded
                  : (c.source?.canSwitchCamera == true
                      ? Icons.cameraswitch_rounded
                      : Icons.sensors_rounded),
            ),
          ),
        ),
        StatusChip(
          text: '${c.fps.toStringAsFixed(1)} fps',
          color: c.fps >= 3 ? Tone.info : Tone.warning,
          icon: c.fps >= 3 ? Icons.speed_rounded : Icons.warning_amber_rounded,
        ),
        StatusChip(
          text: c.isListeningVoice
              ? 'Đang nghe lệnh'
              : (c.speech.muted ? 'Đang im lặng' : '3D Sonar: Bật'),
          color: c.isListeningVoice
              ? Tone.accent
              : (c.speech.muted ? Tone.critical : Tone.info),
          icon: c.isListeningVoice
              ? Icons.mic_rounded
              : (c.speech.muted ? Icons.volume_off_rounded : Icons.surround_sound_rounded),
        ),
        if ((kDebugMode || c.isReplayMode) && scale < 1.3)
          Semantics(
            button: true,
            label: c.isSimulating ? 'Thoát chế độ giả lập về camera thật' : 'Demo giả lập tình huống vật cản cho máy ảo',
            onTap: c.isSimulating ? c.exitSimulation : c.triggerEmulatorSimulation,
            child: GestureDetector(
              onTap: c.isSimulating ? c.exitSimulation : c.triggerEmulatorSimulation,
              excludeFromSemantics: true,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
                child: StatusChip(
                  text: c.isSimulating ? 'Thoát giả lập' : 'Demo giả lập',
                  color: c.isSimulating ? Tone.critical : Tone.warning,
                  icon: c.isSimulating ? Icons.close_rounded : Icons.smart_toy_rounded,
                ),
              ),
            ),
          ),
      ],
    );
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
    final topTier = c.lastObjects.isEmpty ? Tier.none : c.lastObjects.first.tier;
    final borderColor = c.phase == GuardPhase.failed
        ? Tone.critical
        : (c.isListeningVoice
              ? Tone.accent
              : (topTier.rank >= 2 ? Tone.forTier(topTier) : Tone.border));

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
            gradient: const RadialGradient(
              center: Alignment(0, -0.2),
              radius: 1.15,
              colors: [Color(0xFF141C2E), Color(0xFF090D17)],
            ),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: borderColor,
              width: topTier.rank >= 3 || c.isListeningVoice ? 3.0 : 2.0,
            ),
            boxShadow: [
              BoxShadow(
                color: (topTier.rank >= 2 ? Tone.forTier(topTier) : Tone.accent)
                    .withValues(alpha: topTier.rank >= 3 ? 0.25 : 0.08),
                blurRadius: 18,
                spreadRadius: 1,
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 1. Live Camera Preview (khi có camera thật và người dùng bật xem camera)
              if (_showCamera &&
                  c.source?.cameraController != null &&
                  c.source!.cameraController!.value.isInitialized) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(24),
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: c.lastAspect <= 0 ? (4 / 3) : c.lastAspect,
                      child: CameraPreview(c.source!.cameraController!),
                    ),
                  ),
                ),
                Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(24),
                    color: Colors.black.withValues(alpha: 0.16),
                  ),
                ),
              ],

              // 2. HUD Radar hành lang & Hộp vật thể AI vẽ đè lên hình ảnh
              Center(
                child: AspectRatio(
                  aspectRatio: c.lastAspect <= 0 ? 1.0 : c.lastAspect,
                  child: RepaintBoundary(
                    child: CustomPaint(painter: _BoxOverlay(c.lastObjects)),
                  ),
                ),
              ),

              // 3. Banner cảnh báo rõ ràng khi đang bấm chạy kịch bản giả lập
              if (c.isSimulating)
                Positioned(
                  top: 10,
                  left: 12,
                  right: 12,
                  child: GestureDetector(
                    onTap: c.exitSimulation,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                      decoration: BoxDecoration(
                        color: Tone.critical,
                        borderRadius: BorderRadius.circular(14),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.4),
                            blurRadius: 8,
                          ),
                        ],
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.smart_toy_rounded, color: Colors.white, size: 20),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'ĐANG CHẠY KỊCH BẢN GIẢ LẬP MẪU',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                                letterSpacing: 0.3,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.black,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Text(
                              'THOÁT RA',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              // 4. Các nút điều khiển camera: Đổi camera trước/sau & Bật/tắt kính ngắm
              if (c.source?.cameraController != null &&
                  c.source!.cameraController!.value.isInitialized)
                Positioned(
                  bottom: 12,
                  right: 12,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Nút xoay / đổi camera (sau <-> trước)
                      if (c.source?.canSwitchCamera == true) ...[
                        Semantics(
                          button: true,
                          label: 'Xoay camera. Đang là ${c.sourceLabel}. Bấm để chuyển giữa camera sau và camera trước',
                          child: Material(
                            color: Tone.surfaceRaised.withValues(alpha: 0.92),
                            borderRadius: BorderRadius.circular(16),
                            child: InkWell(
                              onTap: c.switchCamera,
                              borderRadius: BorderRadius.circular(16),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: Tone.accent,
                                    width: 1.4,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.flip_camera_android_rounded,
                                      size: 18,
                                      color: Tone.accent,
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      c.sourceLabel.contains('trước') ? 'Cam trước' : 'Cam sau',
                                      style: const TextStyle(
                                        fontSize: 16,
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
                        const SizedBox(width: 8),
                      ],

                      // Nút chuyển đổi nhanh Camera thật / Radar tối OLED
                      Semantics(
                        button: true,
                        label: _showCamera ? 'Chuyển sang chế độ Radar nền tối OLED' : 'Bật xem hình ảnh camera',
                        child: Material(
                          color: Tone.surfaceRaised.withValues(alpha: 0.88),
                          borderRadius: BorderRadius.circular(16),
                          child: InkWell(
                            onTap: () {
                              HapticFeedback.selectionClick();
                              setState(() => _showCamera = !_showCamera);
                            },
                            borderRadius: BorderRadius.circular(16),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: _showCamera ? Tone.accent : Tone.border,
                                  width: 1.4,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _showCamera ? Icons.videocam_rounded : Icons.radar_rounded,
                                    size: 18,
                                    color: _showCamera ? Tone.accent : Tone.dim,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    _showCamera ? 'Camera: BẬT' : 'Radar OLED',
                                    style: TextStyle(
                                      fontSize: 16,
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

              // Street Scene HUD: Đèn giao thông & Vạch qua đường
              Positioned(
                top: 10,
                left: 12,
                right: 12,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    // Mini Traffic Light HUD Widget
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
                          if (hasRedLight || hasYellowLight || hasGreenLight) ...[
                            const SizedBox(width: 6),
                            Text(
                              hasRedLight ? 'ĐÈN ĐỎ' : (hasYellowLight ? 'ĐÈN VÀNG' : 'ĐÈN XANH'),
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: hasRedLight
                                    ? Tone.critical
                                    : (hasYellowLight ? Tone.warning : Tone.info),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),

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
                                fontSize: 16,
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

              if (c.phase == GuardPhase.running && c.lastObjects.isEmpty)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                      decoration: BoxDecoration(
                        color: Tone.surface.withValues(alpha: 0.88),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: Tone.borderLight, width: 1.5),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.3),
                            blurRadius: 10,
                          ),
                        ],
                      ),
                      child: Text(
                        'Không thấy vật nào trong tầm',
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Tone.dim,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),

              // Chỉ dẫn Blind Touchpad ở mép dưới khung
              Positioned(
                left: 12,
                right: 12,
                bottom: 10,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  decoration: BoxDecoration(
                    color: Tone.bg.withValues(alpha: 0.82),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Tone.borderLight),
                  ),
                  child: Text(
                    hint,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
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

  /// Dynamic Alert Banner tự động co giãn, chữ to đậm, viền phát sáng theo mức cảnh báo nguy cấp nhất.
  Widget _alertPanel(BuildContext context, GuardController c) {
    final scale = MediaQuery.textScalerOf(context).scale(100) / 100;
    final lines = c.log.take(3).toList();
    final latestTier = lines.isEmpty ? Tier.none : lines.first.tier;
    final tierColor = latestTier.rank >= 2 ? Tone.forTier(latestTier) : Tone.border;

    return Semantics(
      liveRegion: true,
      label: lines.isEmpty
          ? 'Chưa có cảnh báo nào'
          : [for (final l in lines) l.text].join('. '),
      child: ExcludeSemantics(
        child: Container(
        constraints: BoxConstraints(
          minHeight: (86 / scale).clamp(44.0, 86.0),
          maxHeight: (142 / scale).clamp(70.0, 142.0),
        ),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: Tone.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: latestTier.rank >= 2
                ? tierColor.withValues(alpha: 0.85)
                : Tone.border,
            width: latestTier.rank >= 3 ? 2.5 : 1.8,
          ),
          boxShadow: latestTier.rank >= 2
              ? [
                  BoxShadow(
                    color: tierColor.withValues(alpha: latestTier.rank >= 3 ? 0.30 : 0.14),
                    blurRadius: 16,
                    offset: const Offset(0, 4),
                  ),
                ]
              : null,
        ),
        child: lines.isEmpty
            ? Center(
                child: Text(
                  'App đang im = chưa thấy gì cần nói.',
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              )
            : SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final l in lines)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 3, right: 8),
                              child: Icon(
                                switch (l.tier) {
                                  Tier.critical => Icons.warning_rounded,
                                  Tier.warning => Icons.error_outline_rounded,
                                  Tier.info => Icons.info_outline_rounded,
                                  _ => Icons.circle,
                                },
                                color: Tone.forTier(l.tier),
                                size: l.tier.rank >= 3 ? 22 : 18,
                              ),
                            ),
                            Flexible(
                              child: Text(
                                l.text,
                                style: TextStyle(
                                  fontSize: l.tier.rank >= 3 ? 22 : 18,
                                  fontWeight: l.tier.rank >= 3
                                      ? FontWeight.w800
                                      : FontWeight.w600,
                                  color: Tone.forTier(l.tier),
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

  Widget _controls(GuardController c) {
    final mute = BigButton(
      label: c.speech.muted ? 'Bật tiếng' : 'Im lặng',
      icon: c.speech.muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
      color: c.speech.muted ? Tone.accent : Tone.surface,
      filled: !c.speech.muted,
      onTap: c.toggleMute,
    );
    final stop = BigButton(
      label: 'Dừng',
      hint: 'Nhấn giữ để dừng ngay hoặc chạm để xác nhận',
      icon: Icons.stop_rounded,
      color: Tone.critical,
      isGlowing: true,
      onTap: _showStopConfirmation,
      onLongPress: _stop,
    );
    return Column(children: [mute, const SizedBox(height: 10), stop]);
  }
}

/// Vẽ HUD radar 3 luồng không gian (Trái - Chính diện - Phải) + hộp phát hiện lên khung nhìn.
class _BoxOverlay extends CustomPainter {
  _BoxOverlay(this.objects);

  final List<TrackedObject> objects;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    // Phân tích mức rủi ro tối đa của từng luồng không gian (Trái - Chính diện - Phải)
    Tier maxLeftTier = Tier.none;
    Tier maxCenterTier = Tier.none;
    Tier maxRightTier = Tier.none;

    for (final o in objects) {
      switch (o.zone) {
        case Zone.left:
          if (o.tier.rank > maxLeftTier.rank) maxLeftTier = o.tier;
        case Zone.center:
          if (o.tier.rank > maxCenterTier.rank) maxCenterTier = o.tier;
        case Zone.right:
          if (o.tier.rank > maxRightTier.rank) maxRightTier = o.tier;
      }
    }

    final laneWidth = size.width / 3.0;

    // Tô nhẹ từng hành lang theo mức rủi ro phản hồi
    // 1. Luồng Trái
    if (maxLeftTier.rank >= 2) {
      canvas.drawRect(
        Rect.fromLTWH(0, 0, laneWidth, size.height),
        Paint()..color = Tone.forTier(maxLeftTier).withValues(alpha: maxLeftTier.rank >= 3 ? 0.12 : 0.06),
      );
    }
    // 2. Luồng Chính diện (Hành lang ưu tiên di chuyển)
    canvas.drawRect(
      Rect.fromLTWH(laneWidth, 0, laneWidth, size.height),
      Paint()..color = maxCenterTier.rank >= 2
          ? Tone.forTier(maxCenterTier).withValues(alpha: maxCenterTier.rank >= 3 ? 0.14 : 0.08)
          : Tone.accent.withValues(alpha: 0.04),
    );
    // 3. Luồng Phải
    if (maxRightTier.rank >= 2) {
      canvas.drawRect(
        Rect.fromLTWH(laneWidth * 2, 0, laneWidth, size.height),
        Paint()..color = Tone.forTier(maxRightTier).withValues(alpha: maxRightTier.rank >= 3 ? 0.12 : 0.06),
      );
    }

    // Vạch chia 3 luồng Trái / Chính diện / Phải kèm nhãn
    final guide = Paint()
      ..color = Colors.white.withValues(alpha: 0.16)
      ..strokeWidth = 1.2;
    for (final fx in const [1 / 3, 2 / 3]) {
      final x = size.width * fx;
      canvas.drawLine(Offset(x, 26), Offset(x, size.height), guide);
    }

    // Nhãn 3 luồng ở trên cùng của Radar
    _drawLaneLabel(canvas, 'TRÁI', Offset(laneWidth * 0.5, 30), maxLeftTier);
    _drawLaneLabel(canvas, 'CHÍNH DIỆN', Offset(laneWidth * 1.5, 30), maxCenterTier);
    _drawLaneLabel(canvas, 'PHẢI', Offset(laneWidth * 2.5, 30), maxRightTier);

    // Vạch khoảng cách (1.5m / 3.0m / 5.0m)
    final horizonPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.10)
      ..strokeWidth = 1;
    for (final (fy, distText) in const [(0.38, '5m'), (0.60, '3m'), (0.80, '1.5m')]) {
      final y = size.height * fy;
      canvas.drawLine(Offset(size.width * 0.10, y), Offset(size.width * 0.90, y), horizonPaint);
      _drawDistanceTag(canvas, distText, Offset(size.width * 0.92, y - 6));
    }

    // 4 góc ngắm HUD (viewfinder brackets)
    final bracketPaint = Paint()
      ..color = Tone.cyan.withValues(alpha: 0.6)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    const m = 14.0;
    const len = 22.0;
    // Top-left
    canvas.drawLine(const Offset(m, m), const Offset(m + len, m), bracketPaint);
    canvas.drawLine(const Offset(m, m), const Offset(m, m + len), bracketPaint);
    // Top-right
    canvas.drawLine(Offset(size.width - m, m), Offset(size.width - m - len, m), bracketPaint);
    canvas.drawLine(Offset(size.width - m, m), Offset(size.width - m, m + len), bracketPaint);
    // Bottom-left
    canvas.drawLine(Offset(m, size.height - m), Offset(m + len, size.height - m), bracketPaint);
    canvas.drawLine(Offset(m, size.height - m), Offset(m, size.height - m - len), bracketPaint);
    // Bottom-right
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

    // Vẽ từng hộp vật thể đã nhận diện
    for (final o in objects) {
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
      final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(8));

      // Nền bán trong suốt bên trong hộp vật thể
      canvas.drawRRect(
        rrect,
        Paint()..color = color.withValues(alpha: 0.15),
      );

      final stroke = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = o.tier.rank >= 3 ? 4.0 : 2.5;
      canvas.drawRRect(rrect, stroke);

      // Nhãn vật thể + khoảng cách mét + chiều xe tới
      final isApproaching = (o.closingSpeed ?? 0) > 0.3;
      final approachText = isApproaching ? ' ▲' : '';
      final labelText = '${o.nameVi.toUpperCase()} · ${o.meters.toStringAsFixed(1)}m$approachText';

      final label = TextPainter(
        text: TextSpan(
          text: labelText,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w800,
            color: Colors.black,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final ty = rect.top - label.height - 8 < 0
          ? rect.top + 4
          : rect.top - label.height - 8;

      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(rect.left, ty, label.width + 14, label.height + 6),
          const Radius.circular(6),
        ),
        Paint()..color = color,
      );
      label.paint(canvas, Offset(rect.left + 7, ty + 3));
    }
  }

  void _drawLaneLabel(Canvas canvas, String text, Offset center, Tier tier) {
    final color = tier.rank >= 2 ? Tone.forTier(tier) : Colors.white.withValues(alpha: 0.35);
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w800,
          color: color,
          letterSpacing: 0.5,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, Offset(center.dx - painter.width / 2, center.dy));
  }

  void _drawDistanceTag(Canvas canvas, String text, Offset offset) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w700,
          color: Colors.white.withValues(alpha: 0.35),
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, offset);
  }

  @override
  bool shouldRepaint(_BoxOverlay old) => !identical(old.objects, objects);
}
