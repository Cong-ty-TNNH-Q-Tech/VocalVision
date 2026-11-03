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

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/guard_controller.dart';
import '../engine/alert_engine.dart';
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

  @override
  void initState() {
    super.initState();
    // mở ca trực SAU khi khung hình đã có chỗ hiển thị trạng thái, để người dùng
    // thấy "Đang mở camera..." thay vì một màn hình đen không giải thích gì
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(widget.controller.startGuard());
    });
  }

  @override
  void dispose() {
    // rời màn hình là hết ca. Không await vì dispose không được trả về Future.
    unawaited(widget.controller.stopGuard());
    super.dispose();
  }

  Future<void> _stop() async {
    await widget.controller.stopGuard();
    if (mounted) Navigator.of(context).pop();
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
      unawaited(c.stepSpeechSpeed(0.15));
    } else if (_dragDy >= 36.0 || vy >= 180.0) {
      // Vuốt xuống -> Giảm tốc độ đọc (-0.15x) kèm đọc thử ngay
      _dragDy = 0.0;
      unawaited(c.stepSpeechSpeed(-0.15));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final c = widget.controller;
      return PopScope(
        // nút back vật lý / Esc: phải dừng camera chứ không được để chạy ngầm
        canPop: false,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop) unawaited(_stop());
        },
        child: Scaffold(
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
              child: Column(
                children: [
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    excludeFromSemantics: true,
                    onTap: _handleBlindTap,
                    onLongPress: c.toggleVoiceCommand,
                    onVerticalDragStart: _onVerticalDragStart,
                    onVerticalDragUpdate: _onVerticalDragUpdate,
                    onVerticalDragEnd: _onVerticalDragEnd,
                    child: _statusRow(c),
                  ),
                  const SizedBox(height: 8),
                  Expanded(child: _frameView(context, c)),
                  const SizedBox(height: 8),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    excludeFromSemantics: true,
                    onTap: _handleBlindTap,
                    onLongPress: c.toggleVoiceCommand,
                    onVerticalDragStart: _onVerticalDragStart,
                    onVerticalDragUpdate: _onVerticalDragUpdate,
                    onVerticalDragEnd: _onVerticalDragEnd,
                    child: _alertPanel(context, c),
                  ),
                  const SizedBox(height: 8),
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
      children: [
        StatusChip(
          text: 'Nguồn: $source',
          color: c.phase == GuardPhase.running ? Tone.info : Tone.warning,
          icon: Icons.sensors_rounded,
        ),
        if (scale < 1.3)
          StatusChip(
            text: '${c.fps.toStringAsFixed(1)} fps',
            color: c.fps >= 3 ? Tone.info : Tone.warning,
            icon: Icons.speed_rounded,
          ),
        if (scale < 1.3)
          StatusChip(
            text: c.isListeningVoice
                ? 'Đang nghe lệnh'
                : (c.speech.muted ? 'Đang im lặng' : '3D Sonar'),
            color: c.isListeningVoice
                ? Tone.accent
                : (c.speech.muted ? Tone.critical : Tone.info),
            icon: c.isListeningVoice
                ? Icons.mic_rounded
                : (c.speech.muted ? Icons.volume_off_rounded : Icons.surround_sound_rounded),
          ),
        if (scale < 1.3)
          Semantics(
            button: true,
            label: 'Giả lập tình huống vật cản đường phố cho máy ảo',
            onTap: c.triggerEmulatorSimulation,
            child: GestureDetector(
              onTap: c.triggerEmulatorSimulation,
              excludeFromSemantics: true,
              child: StatusChip(
                text: c.isSimulating ? 'Giả lập: tiếp' : 'Test giả lập',
                color: c.isSimulating ? Tone.accent : Tone.warning,
                icon: Icons.smart_toy_rounded,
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

    return Semantics(
      button: true,
      label:
          'Nghe mô tả phía trước. Chạm 1 lần để hỏi có gì, chạm đúp để tắt bật tiếng, nhấn giữ để ra lệnh giọng nói, vuốt lên xuống để chỉnh tốc độ đọc.',
      onTap: _handleBlindTap,
      onLongPress: c.toggleVoiceCommand,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _handleBlindTap,
        onLongPress: c.toggleVoiceCommand,
        onVerticalDragStart: _onVerticalDragStart,
        onVerticalDragUpdate: _onVerticalDragUpdate,
        onVerticalDragEnd: _onVerticalDragEnd,
        // TalkBack mà thấy HAI node cùng hành động chạm (node `Semantics` ở trên +
        // node do `GestureDetector` tự tạo) thì đọc đúp. Chỉ bỏ GestureDetector khỏi
        // cây ngữ nghĩa.
        excludeFromSemantics: true,
        child: Container(
          decoration: BoxDecoration(
            gradient: const RadialGradient(
              center: Alignment(0, -0.2),
              radius: 1.1,
              colors: [Color(0xFF131A29), Color(0xFF090C14)],
            ),
            borderRadius: BorderRadius.circular(22),
            border: Border.all(
              color: borderColor,
              width: topTier.rank >= 3 || c.isListeningVoice ? 3.0 : 2.0,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Center(
                child: AspectRatio(
                  aspectRatio: c.lastAspect <= 0 ? 1.0 : c.lastAspect,
                  child: CustomPaint(painter: _BoxOverlay(c.lastObjects)),
                ),
              ),
              if (c.phase == GuardPhase.running && c.lastObjects.isEmpty)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      decoration: BoxDecoration(
                        color: Tone.surface.withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: Tone.border),
                      ),
                      child: Text(
                        'Không thấy vật nào trong tầm',
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Tone.dim,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              Positioned(
                left: 12,
                right: 12,
                bottom: 10,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: Tone.bg.withValues(alpha: 0.78),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    hint,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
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

  /// Ba dòng gần nhất, màu theo mức. `liveRegion` để trình đọc màn hình nói lại.
  Widget _alertPanel(BuildContext context, GuardController c) {
    final lines = c.log.take(3).toList();
    final scale = MediaQuery.textScalerOf(context).scale(100) / 100;
    final latestTier = lines.isEmpty ? Tier.none : lines.first.tier;
    return Semantics(
      liveRegion: true,
      label: lines.isEmpty
          ? 'Chưa có cảnh báo nào'
          : [for (final l in lines) l.text].join('. '),
      child: Container(
        constraints: BoxConstraints(
          minHeight: (86 / scale).clamp(44.0, 86.0),
          maxHeight: (142 / scale).clamp(70.0, 142.0),
        ),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: Tone.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: latestTier.rank >= 2
                ? Tone.forTier(latestTier).withValues(alpha: 0.65)
                : Tone.border,
            width: 1.8,
          ),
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
                            Container(
                              width: 10,
                              height: 10,
                              margin: const EdgeInsets.only(top: 9, right: 12),
                              decoration: BoxDecoration(
                                color: Tone.forTier(l.tier),
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: Tone.forTier(l.tier).withValues(alpha: 0.5),
                                    blurRadius: 6,
                                  ),
                                ],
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
      hint: guardStopHint,
      icon: Icons.stop_rounded,
      color: Tone.critical,
      onTap: _stop,
    );
    return Column(children: [mute, const SizedBox(height: 10), stop]);
  }
}

/// Vẽ HUD radar + hộp phát hiện lên khung nhìn.
class _BoxOverlay extends CustomPainter {
  _BoxOverlay(this.objects);

  final List<TrackedObject> objects;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    // Tô nhẹ hành lang ưu tiên ở giữa (1/3 -> 2/3)
    final centerCorridor = Rect.fromLTWH(size.width / 3, 0, size.width / 3, size.height);
    canvas.drawRect(
      centerCorridor,
      Paint()..color = Tone.accent.withValues(alpha: 0.03),
    );

    // Vạch chia vùng trái / giữa / phải
    final guide = Paint()
      ..color = Colors.white.withValues(alpha: 0.14)
      ..strokeWidth = 1.2;
    for (final fx in const [1 / 3, 2 / 3]) {
      final x = size.width * fx;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), guide);
    }

    // Vạch chân trời ước lượng khoảng cách (xa / vừa / gần)
    final horizonPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.08)
      ..strokeWidth = 1;
    for (final fy in const [0.35, 0.58, 0.78]) {
      final y = size.height * fy;
      canvas.drawLine(Offset(size.width * 0.15, y), Offset(size.width * 0.85, y), horizonPaint);
    }

    // 4 góc ngắm HUD (viewfinder brackets)
    final bracketPaint = Paint()
      ..color = Tone.accent.withValues(alpha: 0.45)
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
        Paint()..color = color.withValues(alpha: 0.14),
      );

      final stroke = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = o.tier.rank >= 3 ? 4.0 : 2.5;
      canvas.drawRRect(rrect, stroke);

      final label = TextPainter(
        text: TextSpan(
          text: '${o.nameVi} · ${o.meters.toStringAsFixed(1)} m',
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w800,
            color: Colors.black,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final ty = rect.top - label.height - 6 < 0
          ? rect.top + 4
          : rect.top - label.height - 6;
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

  @override
  bool shouldRepaint(_BoxOverlay old) => !identical(old.objects, objects);
}
