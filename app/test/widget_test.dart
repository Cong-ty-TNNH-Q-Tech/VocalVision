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

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vocal_vision/app/guard_controller.dart';
import 'package:vocal_vision/app/settings_store.dart';
import 'package:vocal_vision/tts/speech_service.dart';
import 'package:vocal_vision/ui/copy.dart';
import 'package:vocal_vision/ui/kit.dart';
import 'package:vocal_vision/ui/screens.dart';
import 'package:vocal_vision/ui/settings_screen.dart';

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

  testWidgets('Blind Touchpad trên ConsentScreen: vuốt dọc đổi tốc độ, chạm đúp đồng ý vào thẳng app', (tester) async {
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

    // Vuốt xuống -> giảm tốc độ đọc (-0.15x)
    await tester.drag(titleFinder, const Offset(0, 120));
    await tester.pumpAndSettle();
    expect(controller.speech.speed, closeTo(startSpeed - 0.15, 1e-6));

    // Vuốt lên -> tăng tốc độ đọc (+0.15x)
    await tester.drag(titleFinder, const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(controller.speech.speed, closeTo(startSpeed, 1e-6));

    // Chạm đúp bất kỳ đâu trên màn hình -> xác nhận "Tôi hiểu" ngay cho người khiếm thị
    await tester.tap(titleFinder);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(titleFinder);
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
}
