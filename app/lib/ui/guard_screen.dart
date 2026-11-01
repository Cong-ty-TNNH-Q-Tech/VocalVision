/// Màn hình canh đường: khung nhìn + hộp vật thể + bảng cảnh báo + hai nút.
///
/// Màn hình này phục vụ người KHÔNG nhìn được là chính, nên:
///  * Chạm bất kỳ đâu trong khung = "nói cho tôi biết trước mặt có gì".
///  * Bảng cảnh báo là `liveRegion`: TalkBack đọc lại khi nội dung đổi, không cần
///    tìm lại tiêu điểm.
///  * Phần hình chỉ là trợ giúp cho người còn thị lực một phần - màu hộp lấy theo
///    mức cảnh báo để trùng với giọng đọc, không trang trí.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../app/guard_controller.dart';
import '../engine/alert_engine.dart';
import 'copy.dart';
import 'kit.dart';

class GuardScreen extends StatefulWidget {
  const GuardScreen({super.key, required this.controller});

  final GuardController controller;

  @override
  State<GuardScreen> createState() => _GuardScreenState();
}

class _GuardScreenState extends State<GuardScreen> {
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
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
              child: Column(
                children: [
                  _statusRow(c),
                  const SizedBox(height: 10),
                  Expanded(child: _frameView(context, c)),
                  const SizedBox(height: 10),
                  _alertPanel(context, c),
                  const SizedBox(height: 10),
                  _controls(c),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _statusRow(GuardController c) => Wrap(
    children: [
      StatusChip(
        text: 'Nguồn: ${c.source?.label ?? c.statusMessage ?? '...'}',
        color: c.phase == GuardPhase.running ? Tone.info : Tone.warning,
        icon: Icons.camera_rounded,
      ),
      StatusChip(
        text: '${c.fps.toStringAsFixed(1)} fps',
        color: c.fps >= 3 ? Tone.info : Tone.warning,
        icon: Icons.speed_rounded,
      ),
      StatusChip(
        text: c.speech.muted ? 'Đang im lặng' : 'Có tiếng',
        color: c.speech.muted ? Tone.critical : Tone.info,
        icon: Icons.volume_up_rounded,
      ),
    ],
  );

  Widget _frameView(BuildContext context, GuardController c) {
    final hint = switch (c.phase) {
      GuardPhase.starting => 'Đang mở camera...',
      GuardPhase.booting => 'Đang chuẩn bị mô hình...',
      GuardPhase.failed => c.statusMessage ?? 'Không mở được camera',
      _ => guardTapHint,
    };
    return Semantics(
      button: true,
      label: 'Nghe mô tả phía trước. Chạm vào khung hình.',
      onTap: c.requestDescribe,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: c.requestDescribe,
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFF070707),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: c.phase == GuardPhase.failed ? Tone.critical : Tone.surface,
              width: 3,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Center(
                child: AspectRatio(
                  // khung vẽ theo đúng tỉ lệ khung hình thật, nếu không hộp vẽ
                  // đè sẽ lệch khỏi vị trí người dùng cảm nhận bằng tai
                  aspectRatio: c.lastAspect <= 0 ? 1.0 : c.lastAspect,
                  child: CustomPaint(painter: _BoxOverlay(c.lastObjects)),
                ),
              ),
              Positioned(
                left: 14,
                right: 14,
                bottom: 12,
                child: Text(
                  hint,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 17,
                    color: c.phase == GuardPhase.failed ? Tone.critical : Tone.dim,
                  ),
                ),
              ),
              if (c.phase == GuardPhase.running && c.lastObjects.isEmpty)
                Center(
                  child: Text(
                    'Không thấy vật nào trong tầm',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Tone.dim),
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
    return Semantics(
      liveRegion: true,
      label: lines.isEmpty ? 'Chưa có cảnh báo nào' : [for (final l in lines) l.text].join('. '),
      child: Container(
        height: 132,
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: Tone.surface,
          borderRadius: BorderRadius.circular(18),
        ),
        child: lines.isEmpty
            ? Center(
                child: Text(
                  'App đang im = chưa thấy gì cần nói.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final l in lines)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              margin: const EdgeInsets.only(top: 10, right: 12),
                              decoration: BoxDecoration(
                                color: Tone.forTier(l.tier),
                                shape: BoxShape.circle,
                              ),
                            ),
                            Expanded(
                              child: Text(
                                l.text,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: l.tier.rank >= 3 ? 24 : 19,
                                  fontWeight: l.tier.rank >= 3 ? FontWeight.w800 : FontWeight.w600,
                                  color: Tone.forTier(l.tier),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
      ),
    );
  }

  Widget _controls(GuardController c) => Row(
    children: [
      Expanded(
        child: BigButton(
          label: c.speech.muted ? 'Bật tiếng' : 'Im lặng',
          icon: c.speech.muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
          color: c.speech.muted ? Tone.accent : Tone.surface,
          filled: !c.speech.muted,
          onTap: c.toggleMute,
        ),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: BigButton(
          label: 'Dừng',
          hint: guardStopHint,
          icon: Icons.stop_rounded,
          color: Tone.critical,
          onTap: _stop,
        ),
      ),
    ],
  );
}

/// Vẽ hộp phát hiện lên khung nhìn. Chỉ giúp người còn chút thị lực - tai vẫn là
/// kênh chính, vì hộp vẽ sai cũng không làm người dùng đổi được quyết định.
class _BoxOverlay extends CustomPainter {
  _BoxOverlay(this.objects);

  final List<TrackedObject> objects;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    // vạch chia vùng giữa: engine chỉ ưu tiên vật ở giữa khung hình, vẽ ra để
    // người dùng biết chỉnh máy cho vật rơi vào vùng được nghe
    final guide = Paint()
      ..color = Colors.white.withValues(alpha: 0.12)
      ..strokeWidth = 1;
    for (final fx in const [1 / 3, 2 / 3]) {
      final x = size.width * fx;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), guide);
    }

    for (final o in objects) {
      if (o.boxNorm.length != 4 || o.boxNorm[2] <= 0 || o.boxNorm[3] <= 0) continue;
      final rect = Rect.fromLTWH(
        o.boxNorm[0] * size.width,
        o.boxNorm[1] * size.height,
        o.boxNorm[2] * size.width,
        o.boxNorm[3] * size.height,
      );
      final color = Tone.forTier(o.tier);
      final stroke = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = o.tier.rank >= 3 ? 5 : 3;
      canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(6)), stroke);

      final label = TextPainter(
        text: TextSpan(
          text: '${o.nameVi} ${o.meters.toStringAsFixed(1)} m',
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: Colors.black),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final ty = rect.top - label.height - 4 < 0 ? rect.top + 4 : rect.top - label.height - 4;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(rect.left, ty, label.width + 12, label.height + 6),
          const Radius.circular(4),
        ),
        Paint()..color = color,
      );
      label.paint(canvas, Offset(rect.left + 6, ty + 3));
    }
  }

  @override
  bool shouldRepaint(_BoxOverlay old) => !identical(old.objects, objects);
}
