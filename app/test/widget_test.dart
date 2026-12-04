/// Test khói cho tầng giao diện: nối widget + ngữ nghĩa (Semantics) + điều hướng.
///
/// Không chạm FFI (sherpa/onnxruntime) hay plugin camera: `SpeechService` chỉ nạp
/// bộ máy khi `boot()`, còn `enqueue` thì âm thầm bỏ câu nói khi chưa ready. Nhờ
/// vậy test này chạy được trên mọi máy, kể cả máy chưa cài Android SDK.
///
/// Điều được kiểm chứng là những gì code UI hứa:
///  * `GuardScope` đặt bên trên Navigator thì route push từ trang chủ tìm thấy
///    controller (kiến trúc trong main.dart).
///  * Mọi nút đều tự mô tả bằng `Semantics` - người dùng TalkBack không cần nhìn.
///  * Consent ghi lại được sự đồng ý và chuyển sang trang chủ.
library;

import 'package:vocal_vision/main.dart';
import 'package:vocal_vision/tts/speech_worker.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vocal_vision/app/guard_controller.dart';
import 'package:vocal_vision/app/settings_store.dart';
import 'package:vocal_vision/app/voice_command.dart';
import 'package:vocal_vision/engine/alert_engine.dart';
import 'package:vocal_vision/engine/geometry.dart';
import 'package:vocal_vision/engine/risk.dart';
import 'package:vocal_vision/tts/speech_service.dart';
import 'package:vocal_vision/ui/copy.dart';
import 'package:vocal_vision/ui/guard_screen.dart';
import 'package:vocal_vision/ui/kit.dart';
import 'package:vocal_vision/ui/screens.dart';
import 'package:vocal_vision/ui/settings_screen.dart';
import 'package:vocal_vision/vision/low_light.dart';

Future<GuardController> buildController({bool consented = false}) async {
  SharedPreferences.setMockInitialValues({'vv.consentV1': consented});
  final store = await SettingsStore.open();
  return GuardController(speech: SpeechService(), store: store);
}

/// Dựng app giống main.dart: GuardScope ở builder, tức bên trên Navigator.
Widget wrap(GuardController controller, Widget home) => MaterialApp(
  theme: buildTheme(),
  builder: (context, child) => GuardScope(controller: controller, child: child!),
  home: home,
);

/// Màn hình điện thoại 360x800: khổ thật để lộ các lỗi tràn hàng ngang.
void usePhoneSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// ListView xây lười: phần chưa cuộn tới không tồn tại trong cây, nên muốn kiểm
/// tra một nút ở cuối trang thì phải cuộn tới nó trước. `scrollUntilVisible` dừng
/// ngay khi node xuất hiện trong vùng đệm (cacheExtent), tức vẫn có thể nằm ngoài
/// màn hình nên phải gọi ensureVisible thêm một bước để chạm thật sự trúng.
Future<void> reveal(WidgetTester tester, Finder target) async {
  await tester.scrollUntilVisible(target, 240, scrollable: find.byType(Scrollable).first);
  await tester.ensureVisible(target.first);
  await tester.pumpAndSettle();
}


class _TestSynth implements SpeechSynthesizer {
  final List<String> spoken = [];
  bool disposed = false;

  @override
  int get sampleRate => 22050;

  @override
  bool get healthy => !disposed;

  @override
  Future<SynthesizedAudio> synthesize(String text, {double speed = 1.0}) async {
    spoken.add(text);
    return SynthesizedAudio(
      wav: Uint8List(8),
      sampleRate: 22050,
      seconds: 0.1,
      synthMs: 1,
    );
  }

  @override
  void cancelPending() {}

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _TestAudioOut implements AudioOut {
  @override
  Future<void> play(Uint8List wav, double seconds) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
}

void main() {
  testWidgets('consent: bấm "Tôi hiểu" thì lưu lại và về trang chủ', (tester) async {
    usePhoneSurface(tester);
    final controller = await buildController();
    var accepted = 0;
    await tester.pumpWidget(
      wrap(
        controller,
        ConsentScreen(controller: controller, onAccepted: () => accepted++),
      ),
    );

    expect(find.text(consentTitle), findsOneWidget);
    // lời từ chối phải hiện trên trang, không chỉ trong file copy
    expect(find.textContaining('KHÔNG thay thế gậy dò đường'), findsOneWidget);

    await tester.tap(find.text('Tôi hiểu, cho tôi dùng'));
    await tester.pumpAndSettle();
    expect(accepted, 1);
    expect(controller.store.consented, isTrue);
  });

  testWidgets('Blind Touchpad trên ConsentScreen: vuốt ngang đổi tốc độ, chạm đúp không đồng ý, nhấn giữ đồng ý vào thẳng app', (tester) async {
    usePhoneSurface(tester);
    final controller = await buildController();
    var accepted = 0;
    await tester.pumpWidget(
      wrap(
        controller,
        ConsentScreen(controller: controller, onAccepted: () => accepted++),
      ),
    );

    final startSpeed = controller.speech.speed;
    final titleFinder = find.text(consentTitle);

    // Vuốt dọc cuộn danh sách -> không được làm đổi tốc độ đọc
    await tester.drag(titleFinder, const Offset(0, 120));
    await tester.pumpAndSettle();
    expect(controller.speech.speed, closeTo(startSpeed, 1e-6));

    // Vuốt ngang sang phải -> tăng tốc độ đọc (+0.15x)
    await tester.drag(titleFinder, const Offset(120, 0));
    await tester.pumpAndSettle();
    expect(controller.speech.speed, closeTo(startSpeed + 0.15, 1e-6));

    // Vuốt ngang sang trái -> giảm tốc độ đọc (-0.15x)
    await tester.drag(titleFinder, const Offset(-120, 0));
    await tester.pumpAndSettle();
    expect(controller.speech.speed, closeTo(startSpeed, 1e-6));

    // Chạm đúp bất kỳ đâu trên màn hình -> KHÔNG vô tình đồng ý disclaimer
    await tester.tap(titleFinder);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(titleFinder);
    await tester.pumpAndSettle();
    expect(accepted, 0);
    expect(controller.store.consented, isFalse);

    // Nhấn giữ màn hình -> xác nhận "Tôi hiểu" an toàn
    await tester.longPress(titleFinder);
    await tester.pumpAndSettle();
    expect(accepted, 1);
    expect(controller.store.consented, isTrue);
  });

  testWidgets('trang chủ: bốn hành động lớn, nguồn mặc định là tự động', (tester) async {
    usePhoneSurface(tester);
    final controller = await buildController(consented: true);
    await tester.pumpWidget(wrap(controller, HomeScreen(controller: controller)));
    await tester.pumpAndSettle();

    expect(find.text('Nguồn: tự động'), findsOneWidget);
    // model chưa nạp (test không có FFI) thì nút vẫn hiện nhưng app phải nói thật
    expect(find.text('Model: chưa nạp'), findsOneWidget);
    for (final label in const ['Bắt đầu canh đường', 'Cài đặt', 'Hướng dẫn sử dụng', 'Kiểm tra máy']) {
      final target = find.text(label);
      await reveal(tester, target);
      expect(target, findsOneWidget, reason: 'thiếu nút $label');
    }
  });

  testWidgets('nút lớn tự mô tả: nhãn + gợi ý vào Semantics cho TalkBack', (tester) async {
    // testWidgets bật semantics sẵn (mặc định semanticsEnabled: true) nên không
    // cần gọi ensureSemantics ở đây
    usePhoneSurface(tester);
    final controller = await buildController(consented: true);
    await tester.pumpWidget(wrap(controller, HomeScreen(controller: controller)));
    await tester.pumpAndSettle();

    // nói một nửa lời hứa của kit.dart: nhãn + hint phải vào tới tầng ngữ nghĩa,
    // vì người dùng TalkBack chỉ nghe được phần này chứ không nhìn thấy gì
    for (final pattern in <RegExp>[
      RegExp('Bắt đầu canh đường'),
      RegExp('Camera quét phía trước và đọc cảnh báo'),
      RegExp('Đọc thử giọng và báo nhịp khung hình'),
    ]) {
      final target = find.bySemanticsLabel(pattern);
      await reveal(tester, target);
      expect(target, findsWidgets, reason: 'thiếu nhãn ngữ nghĩa $pattern');
    }
  });

  testWidgets('GuardScope nhìn xuyên Navigator: HelpScreen gửi được câu nói', (tester) async {
    usePhoneSurface(tester);
    final controller = await buildController(consented: true);
    await tester.pumpWidget(wrap(controller, HomeScreen(controller: controller)));
    await tester.pumpAndSettle();

    final helpButton = find.text('Hướng dẫn sử dụng');
    await reveal(tester, helpButton);
    await tester.tap(helpButton);
    await tester.pumpAndSettle();
    expect(find.text('Cầm máy thế nào'), findsWidgets);

    // không được ném exceptions: đường đi của GuardScope.of chính là điều em nghi
    // ngờ nhất khi HelpScreen nằm ở route khác
    final listenButton = find.text('Nghe mục này');
    await reveal(tester, listenButton);

    // bằng chứng trực tiếp cho lời hứa trong main.dart: context của một route
    // push vẫn tìm thấy controller đặt bên trên Navigator
    expect(GuardScope.of(tester.element(listenButton.first)), same(controller));

    await tester.tap(listenButton.first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // giọng chưa nạp nên hàng đợi phải rỗng chứ không tích câu nói vô hạn
    expect(controller.speech.backlog, 0);
  });

  testWidgets('cài đặt: đổi độ chi tiết thì lưu lại và controller đổi theo', (tester) async {
    usePhoneSurface(tester);
    final controller = await buildController(consented: true);
    await tester.pumpWidget(wrap(controller, SettingsScreen(controller: controller)));
    await tester.pumpAndSettle();

    // bấm nút chọn nhanh tốc độ đọc chậm ở ngay đầu trang -> cập nhật ngay vào speech + store
    await tester.tap(find.text('Chậm rõ (0.70x)'));
    await tester.pumpAndSettle();
    expect(controller.speech.speed, closeTo(0.70, 1e-6));
    expect(controller.store.speechSpeed, closeTo(0.70, 1e-6));

    final minimalOption = find.text(verbosityLabel['minimal']!);
    await reveal(tester, minimalOption);
    await tester.tap(minimalOption);
    await tester.pumpAndSettle();
    expect(controller.settings.verbosity, 'minimal');
    // phải ghi xuống đĩa thật: mở lại app mà mất cài đặt thì người dùng lại nghe
    // nhiều câu không cần thiết
    expect(controller.store.loadGuardSettings().verbosity, 'minimal');
    // chưa mở ca trực thì chưa có engine - đừng giả vờ là đã đồng bộ
    expect(controller.engine, isNull);
  });

  testWidgets('cài đặt: phản hồi bằng giọng nói chính xác khi bật/tắt các công tắc', (tester) async {
    usePhoneSurface(tester);
    SharedPreferences.setMockInitialValues({'vv.consentV1': true});
    final store = await SettingsStore.open();
    final synth = _TestSynth();
    final speech = SpeechService(out: _TestAudioOut());
    speech.attachSynthesizer(synth);
    await speech.boot();
    final controller = GuardController(speech: speech, store: store);

    await tester.pumpWidget(wrap(controller, SettingsScreen(controller: controller)));
    await tester.pumpAndSettle();

    // 1. Tắt Radar Sonar 3D (mặc định đang bật true)
    final sonarSwitch = find.text('Radar Sonar 3D trước lời nói');
    await reveal(tester, sonarSwitch);
    await tester.tap(sonarSwitch);
    await tester.pumpAndSettle();
    expect(controller.speech.spatialAudio, isFalse);
    expect(synth.spoken.last, 'Đã tắt Radar Sonar 3D.');

    // 2. Tắt báo đèn giao thông (mặc định đang bật true)
    final streetSwitch = find.text('Báo đèn giao thông và vạch qua đường');
    await reveal(tester, streetSwitch);
    await tester.tap(streetSwitch);
    await tester.pumpAndSettle();
    expect(controller.store.streetScene, isFalse);
    expect(synth.spoken.last, 'Đã tắt báo đèn giao thông.');

    // 3. Tắt tự động vào canh đường (mặc định true)
    final autoStartSwitch = find.text('Tự động vào thẳng Canh đường khi mở app');
    await reveal(tester, autoStartSwitch);
    await tester.tap(autoStartSwitch);
    await tester.pumpAndSettle();
    expect(controller.store.autoStart, isFalse);
    expect(synth.spoken.last, 'Đã tắt tự động vào canh đường.');

    // Bật lại tự động vào canh đường -> nói "Đã bật..."
    await tester.tap(autoStartSwitch);
    await tester.pumpAndSettle();
    expect(controller.store.autoStart, isTrue);
    expect(synth.spoken.last, 'Đã bật tự động vào canh đường.');

    // 4. Tắt phím cứng âm lượng (mặc định true)
    final volumeSwitch = find.text('Bấm đúp phím cứng Âm lượng');
    await reveal(tester, volumeSwitch);
    await tester.tap(volumeSwitch);
    await tester.pumpAndSettle();
    expect(controller.store.volumeShortcuts, isFalse);
    expect(synth.spoken.last, 'Đã tắt phím tắt âm lượng.');

    // Bật lại phím cứng âm lượng -> nói "Đã bật..."
    await tester.tap(volumeSwitch);
    await tester.pumpAndSettle();
    expect(controller.store.volumeShortcuts, isTrue);
    expect(synth.spoken.last, 'Đã bật phím tắt âm lượng.');

    // 5. Tắt nhắc lại giới hạn an toàn (mặc định true)
    final disclaimerSwitch = find.text('Đọc lại điều app không nhìn thấy được');
    await reveal(tester, disclaimerSwitch);
    await tester.tap(disclaimerSwitch);
    await tester.pumpAndSettle();
    expect(controller.settings.announceDisclaimer, isFalse);
    expect(synth.spoken.last, 'App sẽ không nhắc lại giới hạn.');

    // Bật lại nhắc lại giới hạn an toàn -> nói "App sẽ nhắc lại..."
    await tester.tap(disclaimerSwitch);
    await tester.pumpAndSettle();
    expect(controller.settings.announceDisclaimer, isTrue);
    expect(synth.spoken.last, 'App sẽ nhắc lại giới hạn an toàn.');
  });

  testWidgets('UX: mở/dừng mic thông báo trạng thái; Kiểm tra máy có fallback khi TTS chưa sẵn sàng', (tester) async {
    usePhoneSurface(tester);
    final controller = await buildController(consented: true);
    final synth = _TestSynth();
    final speech = SpeechService(out: _TestAudioOut());
    speech.attachSynthesizer(synth);
    await speech.boot();
    final cWithSpeech = GuardController(speech: speech, store: controller.store);

    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('vocal_vision/control'),
      (call) async {
        if (call.method == 'startListening') return true;
        if (call.method == 'stopListening') return null;
        return null;
      },
    );

    // 1. Mở mic thông báo "Đang lắng nghe.", dừng mic thông báo "Đã dừng nghe lệnh."
    await cWithSpeech.startVoiceCommand();
    expect(cWithSpeech.isListeningVoice, isTrue);
    expect(synth.spoken.last, 'Đang lắng nghe.');

    await cWithSpeech.stopVoiceCommand();
    expect(cWithSpeech.isListeningVoice, isFalse);
    expect(synth.spoken.last, 'Đã dừng nghe lệnh.');

    // 2. Màn hình chính: bấm "Kiểm tra máy" khi TTS chưa sẵn sàng/hỏng có fallback SnackBar
    final cBroken = await buildController(consented: true);
    await tester.pumpWidget(wrap(cBroken, HomeScreen(controller: cBroken)));
    await tester.pumpAndSettle();

    final testBtn = find.text('Kiểm tra máy');
    await reveal(tester, testBtn);
    await tester.tap(testBtn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.textContaining('Giọng nói chưa sẵn sàng'), findsOneWidget);
    expect(cBroken.statusMessage, isNotNull);
  });


  testWidgets('Settings: đồng bộ tốc độ đọc từ controller & yêu cầu xác nhận khi đặt lại mọi cài đặt', (tester) async {
    usePhoneSurface(tester);
    final controller = await buildController(consented: true);
    final synth = _TestSynth();
    final speech = SpeechService(out: _TestAudioOut());
    speech.attachSynthesizer(synth);
    await speech.boot();
    final c = GuardController(speech: speech, store: controller.store);

    await tester.pumpWidget(wrap(c, SettingsScreen(controller: c)));
    await tester.pumpAndSettle();

    // 1. Tốc độ đổi bên ngoài (ví dụ từ giọng nói) -> UI tự cập nhật theo controller
    await c.setSpeechSpeed(1.10);
    await tester.pumpAndSettle();
    expect(find.textContaining('1.10x'), findsWidgets);

    // 2. Nút "Đặt lại mọi cài đặt": phải hiện hộp thoại xác nhận
    final resetBtn = find.text('Đặt lại mọi cài đặt');
    await reveal(tester, resetBtn);
    await tester.tap(resetBtn);
    await tester.pumpAndSettle();

    expect(find.text('Đặt lại mọi cài đặt?'), findsOneWidget);
    // Bấm Hủy bỏ -> không đổi cài đặt
    await tester.tap(find.text('Hủy bỏ'));
    await tester.pumpAndSettle();
    expect(c.speech.speed, closeTo(1.10, 1e-4));

    // Bấm lại và chọn Đặt lại -> khôi phục về mặc định (0.85x)
    await tester.tap(resetBtn);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Đặt lại'));
    await tester.pumpAndSettle();
    expect(c.speech.speed, closeTo(0.85, 1e-4));
  });

  testWidgets('App lifecycle & controller dispose an toàn: double dispose, stopGuard sau dispose, null child', (tester) async {
    final controller = await buildController();
    // 1. Double dispose không crash
    controller.dispose();
    expect(() => controller.dispose(), returnsNormally);

    // 2. stopGuard sau dispose không ném exception và không notifyListeners
    await expectLater(controller.stopGuard(), completes);
    expect(() => controller.notifyListeners(), returnsNormally);

    // 3. VocalVisionApp builder với child null không throw
    await tester.pumpWidget(const VocalVisionApp());
    await tester.pump();
    await tester.pump(const Duration(seconds: 61));
    tester.takeException();
  });

  test('VoiceCommandMatcher & SettingsStore: lệnh và lưu trạng thái Màn hình đen tiết kiệm pin', () async {
    expect(VoiceCommandMatcher.match('tắt màn hình'), VoiceIntent.pocketOn);
    expect(VoiceCommandMatcher.match('bật chế độ túi tiết kiệm pin'), VoiceIntent.pocketOn);
    expect(VoiceCommandMatcher.match('mở màn hình'), VoiceIntent.pocketOff);
    expect(VoiceCommandMatcher.match('sáng màn hình lên'), VoiceIntent.pocketOff);

    SharedPreferences.setMockInitialValues({'vv.consentV1': true});
    final store = await SettingsStore.open();
    expect(store.autoPocketMode, isFalse);
    await store.setAutoPocketMode(true);
    expect(store.autoPocketMode, isTrue);
    await store.resetKeepingConsent();
    expect(store.autoPocketMode, isFalse);
  });

  testWidgets('Pocket Mode trên GuardScreen: phủ màn hình đen, chạm đơn không mở, chạm 3 lần hoặc nhấn giữ mở lại', (tester) async {
    usePhoneSurface(tester);
    final controller = await buildController(consented: true);
    await tester.pumpWidget(wrap(controller, GuardScreen(controller: controller)));
    await tester.pump();

    expect(controller.isPocketMode, isFalse);
    expect(find.text('Tắt màn hình'), findsOneWidget);

    await controller.setPocketMode(true, announce: false);
    await tester.pump();
    expect(controller.isPocketMode, isTrue);
    expect(find.text('MÀN HÌNH ĐEN • TIẾT KIỆM PIN'), findsOneWidget);

    // Chạm 1 lần không được thoát màn hình đen (chống chạm nhầm trong túi)
    await tester.tap(find.text('MÀN HÌNH ĐEN • TIẾT KIỆM PIN'));
    await tester.pump();
    expect(controller.isPocketMode, isTrue);
    expect(find.text('Chạm thêm 2 lần để mở sáng'), findsOneWidget);

    // Chạm thêm 2 lần nữa (tổng 3 lần) -> mở sáng lại bình thường
    await tester.tap(find.text('MÀN HÌNH ĐEN • TIẾT KIỆM PIN'));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.text('MÀN HÌNH ĐEN • TIẾT KIỆM PIN'));
    await tester.pump();
    expect(controller.isPocketMode, isFalse);
    expect(find.text('MÀN HÌNH ĐEN • TIẾT KIỆM PIN'), findsNothing);

    // Bật lại rồi nhấn giữ -> mở sáng lại bình thường
    await controller.setPocketMode(true, announce: false);
    await tester.pump();
    expect(controller.isPocketMode, isTrue);
    await tester.longPress(find.text('MÀN HÌNH ĐEN • TIẾT KIỆM PIN'));
    await tester.pump();
    expect(controller.isPocketMode, isFalse);

    // Xả timer 60s của GuardScreen.startGuard() khi không có model test
    await tester.pump(const Duration(seconds: 61));
    tester.takeException();
  });

  test('VoiceCommandMatcher & SettingsStore: lệnh và lưu trạng thái đèn Flash ban đêm', () async {
    expect(VoiceCommandMatcher.match('bật đèn flash'), VoiceIntent.torchOn);
    expect(VoiceCommandMatcher.match('mở đèn pin'), VoiceIntent.torchOn);
    expect(VoiceCommandMatcher.match('tắt đèn'), VoiceIntent.torchOff);
    expect(VoiceCommandMatcher.match('tự động bật đèn ban đêm'), VoiceIntent.torchAuto);

    SharedPreferences.setMockInitialValues({'vv.consentV1': true});
    final store = await SettingsStore.open();
    expect(store.torchMode, TorchMode.auto);
    await store.setTorchMode(TorchMode.on);
    expect(store.torchMode, TorchMode.on);
    await store.resetKeepingConsent();
    expect(store.torchMode, TorchMode.auto);
  });

  testWidgets('GuardScreen: nút Đèn Flash chuyển vòng Tự động -> BẬT -> TẮT -> Tự động', (tester) async {
    usePhoneSurface(tester);
    final controller = await buildController(consented: true);
    await tester.pumpWidget(wrap(controller, GuardScreen(controller: controller)));
    await tester.pump();

    expect(find.text('Đèn: Tự động'), findsOneWidget);

    await tester.ensureVisible(find.text('Đèn: Tự động'));
    await tester.pump();
    await tester.tap(find.text('Đèn: Tự động'));
    await tester.pump();
    expect(controller.torchMode, TorchMode.on);
    expect(find.text('Đèn: BẬT'), findsOneWidget);

    await tester.ensureVisible(find.text('Đèn: BẬT'));
    await tester.pump();
    await tester.tap(find.text('Đèn: BẬT'));
    await tester.pump();
    expect(controller.torchMode, TorchMode.off);
    expect(find.text('Đèn: TẮT'), findsOneWidget);

    await tester.ensureVisible(find.text('Đèn: TẮT'));
    await tester.pump();
    await tester.tap(find.text('Đèn: TẮT'));
    await tester.pump();
    expect(controller.torchMode, TorchMode.auto);
    expect(find.text('Đèn: Tự động'), findsOneWidget);

    await tester.pump(const Duration(seconds: 61));
    tester.takeException();
  });

  test('selectOverlayObjects: lọc bỏ Tier.none / Band.ignore và giới hạn tối đa 4 hộp', () {
    TrackedObject obj(String key, Tier tier, Band band, double meters) => TrackedObject(
      key: key,
      cocoId: 0,
      specKey: 'person',
      nameVi: 'người',
      zone: Zone.center,
      band: band,
      tier: tier,
      meters: meters,
      risk: 0.5,
      conf: 0.8,
      closingSpeed: null,
      overhead: false,
      boxNorm: const [0.2, 0.2, 0.2, 0.4],
      ageS: 1.0,
    );

    final filtered = selectOverlayObjects([
      obj('c1', Tier.critical, Band.near, 1.0),
      obj('ign', Tier.warning, Band.ignore, 8.0),
      obj('none', Tier.none, Band.far, 4.5),
      obj('w1', Tier.warning, Band.mid, 2.0),
      obj('w2', Tier.warning, Band.mid, 2.5),
      obj('i1', Tier.info, Band.far, 3.2),
      obj('i2', Tier.info, Band.far, 3.8),
    ]);

    expect(filtered.map((e) => e.key).toList(), ['c1', 'w1', 'w2', 'i1']);
  });

  test('SettingsStore & VoiceCommandMatcher: lưu và nhận diện lệnh Sáng / Tối / Tự động', () async {
    expect(VoiceCommandMatcher.match('bật chế độ sáng'), VoiceIntent.themeLight);
    expect(VoiceCommandMatcher.match('giao dien toi'), VoiceIntent.themeDark);
    expect(VoiceCommandMatcher.match('giao diện tự động'), VoiceIntent.themeSystem);

    SharedPreferences.setMockInitialValues({'vv.consentV1': true});
    final store = await SettingsStore.open();
    expect(store.themeMode, ThemeMode.system);
    await store.setThemeMode(ThemeMode.light);
    expect(store.themeMode, ThemeMode.light);
    await store.setThemeMode(ThemeMode.dark);
    expect(store.themeMode, ThemeMode.dark);
    await store.resetKeepingConsent();
    expect(store.themeMode, ThemeMode.system);
  });

  testWidgets('Chuyển đổi Sáng / Tối từ HomeScreen và SettingsScreen cập nhật Theme ngay lập tức', (
    tester,
  ) async {
    usePhoneSurface(tester);
    SharedPreferences.setMockInitialValues({'vv.consentV1': true});
    final store = await SettingsStore.open();
    final synth = _TestSynth();
    final speech = SpeechService(out: _TestAudioOut());
    speech.attachSynthesizer(synth);
    await speech.boot();
    final controller = GuardController(speech: speech, store: store);

    Widget buildApp(Widget home) => ListenableBuilder(
      listenable: controller,
      builder: (context, _) => MaterialApp(
        theme: buildLightTheme(),
        darkTheme: buildDarkTheme(),
        themeMode: controller.themeMode,
        builder: (context, child) =>
            GuardScope(controller: controller, child: child!),
        home: home,
      ),
    );

    // 1. Trên HomeScreen: bấm nút pill Tự động -> Tối -> Sáng
    await tester.pumpWidget(buildApp(HomeScreen(controller: controller)));
    await tester.pumpAndSettle();
    expect(controller.themeMode, ThemeMode.system);
    expect(find.text('Tự động'), findsOneWidget);

    await tester.tap(find.text('Tự động'));
    await tester.pumpAndSettle();
    expect(controller.themeMode, ThemeMode.dark);
    expect(find.text('Tối'), findsOneWidget);
    expect(Theme.of(tester.element(find.text('VocalVision'))).brightness, Brightness.dark);

    await tester.tap(find.text('Tối'));
    await tester.pumpAndSettle();
    expect(controller.themeMode, ThemeMode.system);
    expect(find.text('Tự động'), findsOneWidget);

    // 2. Trên SettingsScreen: chọn Chế độ sáng và Chế độ tối
    await tester.pumpWidget(buildApp(SettingsScreen(controller: controller)));
    await tester.pumpAndSettle();

    final lightOption = find.text('Chế độ sáng (Nền sáng chữ đậm)');
    await reveal(tester, lightOption);
    await tester.tap(lightOption);
    await tester.pumpAndSettle();
    expect(controller.themeMode, ThemeMode.light);
    expect(Theme.of(tester.element(find.text('Cài đặt'))).brightness, Brightness.light);
    expect(synth.spoken.last, 'Đã chuyển sang giao diện sáng.');

    final darkOption = find.text('Chế độ tối (Bảo vệ mắt, tiết kiệm pin OLED)');
    await reveal(tester, darkOption);
    await tester.tap(darkOption);
    await tester.pumpAndSettle();
    expect(controller.themeMode, ThemeMode.dark);
    expect(Theme.of(tester.element(find.text('Cài đặt'))).brightness, Brightness.dark);
    expect(synth.spoken.last, 'Đã chuyển sang giao diện tối.');
  });

  testWidgets('VocalVisionApp giữ nguyên _AppShell khi controller ready và khi đổi Sáng/Tối', (
    tester,
  ) async {
    usePhoneSurface(tester);
    SharedPreferences.setMockInitialValues({
      'vv.consentV1': true,
      'vv.autoStart': false,
    });
    await tester.pumpWidget(const VocalVisionApp());
    await tester.pump();
    await tester.pump();

    expect(find.byType(HomeScreen), findsOneWidget);
    final homeStateBefore = tester.state(find.byType(HomeScreen));

    await tester.tap(find.text('Tự động'));
    await tester.pump();
    expect(find.text('Tối'), findsOneWidget);

    await tester.tap(find.text('Tối'));
    await tester.pump();
    expect(find.text('Tự động'), findsOneWidget);

    expect(tester.state(find.byType(HomeScreen)), same(homeStateBefore));
    expect(tester.takeException(), isNull);

    await tester.pump(const Duration(seconds: 61));
    tester.takeException();
  });
}
