/// Chế độ tự kiểm end-to-end trên máy đang chạy app (không cần điện thoại).
///
/// Bật bằng:
///     flutter run -d windows --dart-define=SELFTEST=1
///
/// Mục đích: chứng minh cả chuỗi "khung hình -> tensor -> YOLO -> AlertEngine ->
/// Piper -> loa" chạy thật trên đúng asset đóng gói trong app, chứ không chỉ trong
/// test. Mỗi bước in một dòng PASS/FAIL rồi thoát với mã lỗi tương ứng, để người
/// lập trình biết chỗ hỏng mà không phải nhìn màn hình.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../tts/speech_service.dart';
import 'guard_controller.dart';
import 'settings_store.dart';

const bool kSelfTest = bool.fromEnvironment('SELFTEST');

class SelfCheck {
  SelfCheck(this.controller);

  final GuardController controller;
  final List<String> lines = [];
  bool get ok => lines.every((l) => !l.startsWith('FAIL'));

  void _check(String name, bool pass, [String detail = '']) {
    lines.add('${pass ? "PASS" : "FAIL"}  $name${detail.isEmpty ? "" : "  ($detail)"}');
    debugPrint(lines.last);
  }

  /// Chờ một điều kiện thành thật, có giới hạn thời gian - không được treo.
  Future<bool> _wait(bool Function() condition, {Duration timeout = const Duration(seconds: 60)}) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (condition()) return true;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    return condition();
  }

  Future<void> run() async {
    final speech = controller.speech;
    debugPrint('=== VocalVision SELFTEST ===');

    // desktop không có plugin camera: ép dùng ảnh mẫu để chạy đúng pipeline thuật
    // toán, không phải một nhánh code riêng
    await controller.setSourceMode(SourceMode.replay);

    _check(
      'model YOLO nạp được từ asset',
      controller.detector != null,
      'status=${controller.statusMessage}',
    );
    _check(
      'giọng nói Piper nạp được',
      speech.phase == SpeechPhase.ready,
      'phase=${speech.phase.name}${speech.error == null ? "" : " lỗi=${speech.error}"}',
    );

    await controller.startGuard();
    _check('mở được nguồn khung hình', controller.isRunning, 'phase=${controller.phase.name}');

    // cho quay vài vòng: 400 ms/khung -> ~10 giây là ~25 khung
    final sawFrames = await _wait(() => controller.framesProcessed >= 8, timeout: const Duration(seconds: 30));
    _check(
      'suy luận chạy trên khung thật',
      sawFrames && controller.framesProcessed >= 8,
      '${controller.framesProcessed} khung, ${controller.fps.toStringAsFixed(1)} fps, '
          '${controller.lastInferenceMs} ms/suy luận, bỏ ${controller.framesSkipped}',
    );

    // chạm = "nói cho tôi biết trước mặt có gì": đi qua nhánh summarize
    controller.requestDescribe();
    await _wait(() => controller.log.isNotEmpty, timeout: const Duration(seconds: 20));

    _check(
      'phát hiện vật thể và sinh cảnh báo',
      controller.log.isNotEmpty,
      controller.log.isEmpty ? 'trống' : controller.log.first.text,
    );
    _check(
      'Piper tổng hợp + phát thành tiếng',
      speech.spokenCount > 0,
      '${speech.spokenCount} câu, câu gần nhất ${speech.lastSynthMs} ms / '
          '${speech.lastSeconds.toStringAsFixed(2)} s audio',
    );

    debugPrint('--- Vật đang theo dõi ---');
    for (final o in controller.lastObjects.take(6)) {
      debugPrint(
        '${o.nameVi.padRight(16)} ${o.zone.name.padRight(7)} ${o.band.name.padRight(8)} '
            '${o.tier.name.padRight(8)} ${o.meters.toStringAsFixed(2)} m  risk=${o.risk.toStringAsFixed(2)}',
      );
    }
    debugPrint('--- Nhật ký lời đã nói ---');
    for (final l in controller.log) {
      debugPrint('${l.tier.name.padRight(8)} ${l.kind.padRight(10)} ${l.text}');
    }

    await controller.stopGuard();
    debugPrint(ok ? '=== SELFTEST OK ===' : '=== SELFTEST CÓ PHẦN FAIL ===');
    for (final l in lines) {
      if (l.startsWith('FAIL')) debugPrint('  $l');
    }
  }

  /// In báo cáo rồi thoát. `exit` chấp nhận được ở đây vì self-test là chế độ chạy
  /// một lần từ dòng lệnh, không phải đường đi của người dùng.
  void finish() {
    exit(ok ? 0 : 1);
  }
}
