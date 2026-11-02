/// Chế độ tự kiểm end-to-end trên máy đang chạy app (không cần điện thoại).
///
/// Bật bằng:
///     flutter run -d windows --dart-define=SELFTEST=true --dart-define=QUIET=true
/// Bỏ QUIET thì app đọc thật ra loa - dùng khi muốn tai nghe thấy giọng Piper.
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
import 'self_trace.dart';
import 'settings_store.dart';

/// Loa câm cho self-test. Vẫn nhận đủ WAV từ Piper để chứng minh cả chuỗi
/// asset -> sherpa -> hàng đợi -> "loa" chạy thật, chỉ khác là không phát ra
/// máy đang chạy test.
class SilentAudioOut implements AudioOut {
  int calls = 0;
  int bytes = 0;
  double seconds = 0;

  @override
  Future<void> play(Uint8List wav, double durationSeconds) async {
    calls++;
    bytes += wav.length;
    seconds += durationSeconds;
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

class SelfCheck {
  SelfCheck(this.controller, {this.silentOut});

  final GuardController controller;
  final SilentAudioOut? silentOut;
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
    selfTrace('selfcheck: bat dau');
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
    selfTrace('selfcheck: startGuard ve phase=${controller.phase.name}');
    _check('mở được nguồn khung hình', controller.isRunning, 'phase=${controller.phase.name}');

    // cho quay vài vòng: 400 ms/khung -> ~10 giây là ~25 khung
    final sawFrames = await _wait(() => controller.framesProcessed >= 8, timeout: const Duration(seconds: 30));
    selfTrace('selfcheck: frames=${controller.framesProcessed} skipped=${controller.framesSkipped}');
    _check(
      'suy luận chạy trên khung thật',
      sawFrames && controller.framesProcessed >= 8,
      '${controller.framesProcessed} khung, ${controller.fps.toStringAsFixed(1)} fps, '
          '${controller.lastInferenceMs} ms/suy luận, bỏ ${controller.framesSkipped}',
    );

    // chạm = "nói cho tôi biết trước mặt có gì": đi qua nhánh summarize
    controller.requestDescribe();
    await _wait(() => controller.log.isNotEmpty, timeout: const Duration(seconds: 20));
    selfTrace('selfcheck: log=${controller.log.length} spoken=${speech.spokenCount}');

    _check(
      'engine phát hiện vật thể và ghi nhật ký',
      controller.log.isNotEmpty,
      controller.log.isEmpty ? 'trống' : controller.log.first.text,
    );
    // B2 - bất biến AN TOÀN, không phải kiểm tra hình thức. Nguồn phát lại là ảnh
    // diễn, nên thuật toán vẫn tìm ra vật cản (`alertsSuppressed > 0` chứng minh
    // pipeline còn chạy) nhưng KHÔNG câu nào được phép vào hàng đợi lời nói
    // (`alertsSpoken == 0`). Ai bỏ gate `!_liveSource` thì đúng dòng này đỏ lên,
    // thay vì để người mù nghe "tránh ra - xe" rút từ một tấm ảnh xe buýt cũ.
    _check(
      'ảnh mẫu không đọc cảnh báo vật cản',
      controller.alertsSpoken == 0 && controller.alertsSuppressed > 0,
      '${controller.alertsSuppressed} cảnh báo bị giữ lại, '
          '${controller.alertsSpoken} câu vật cản vào hàng đợi',
    );
    _check(
      'Piper tổng hợp + phát thành tiếng',
      speech.spokenCount > 0,
      '${speech.spokenCount} câu (riêng chế độ kiểm tra là lời báo "ảnh mẫu", '
          'không phải cảnh báo vật cản), câu gần nhất ${speech.lastSynthMs} ms / '
          '${speech.lastSeconds.toStringAsFixed(2)} s audio',
    );
    final out = silentOut;
    if (out != null) {
      // Chế độ im lặng vẫn phải có bằng chứng WAV đi tới loa: byte đến được
      // AudioOut nghĩa là asset giọng nói copy từ bundle ra đĩa còn nguyên.
      _check(
        'WAV tới được loa (chế độ im lặng)',
        out.calls > 0 && out.bytes > 44 * out.calls,
        '${out.calls} lần phát, ${out.bytes} byte, ${out.seconds.toStringAsFixed(2)} s',
      );
    }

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
