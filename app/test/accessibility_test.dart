/// Test khả năng tiếp cận (accessibility) — phần mà `flutter analyze` không bao giờ
/// tự bắt được: tương phản thật của chữ, tràn hộp ở cỡ chữ to, và node ngữ nghĩa
/// bị nhân đôi khi TalkBack đi qua.
///
/// Ba con số dẫn dắt file này, lấy từ nguyên tắc thiết kế trong
/// `.qoder/agents/ui-ux-promax.md` và WCAG 2.1:
///  * 4.5:1 — tương phản tối thiểu cho chữ thường.
///  * textScaler 2.0 + 360x640 dp — "điện thoại nhỏ, người dùng phóng chữ to hết cỡ"
///    là kịch bản CÓ THẬT, và app cho người khiếm thị phải sống sót được qua nó.
///  * 1 — số node có hành động chạm cho một điều khiển. Hai node là TalkBack đọc đúp.
///
/// Hai lỗi đầu là lỗi THẬT đã tồn tại trong mã trước khi file test này ra đời:
///  * `BigButton(filled: false, color: Tone.surface)` vẽ chữ/icon/viền đúng màu nền
///    của nó (1,05:1) — bảy nút trong app bị vậy, gồm nút "Im lặng".
///  * bảng cảnh báo `height: 132` + ba `Expanded` → `RenderFlex overflow` khi chữ to,
///    cắt nửa dưới của chính câu cảnh báo.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/semantics.dart' show SemanticsAction, SemanticsNode;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vocal_vision/app/guard_controller.dart';
import 'package:vocal_vision/app/settings_store.dart';
import 'package:vocal_vision/engine/risk.dart';
import 'package:vocal_vision/tts/speech_service.dart';
import 'package:vocal_vision/ui/guard_screen.dart';
import 'package:vocal_vision/ui/kit.dart';
import 'package:vocal_vision/ui/screens.dart' show GuardScope;

Future<GuardController> makeController() async {
  SharedPreferences.setMockInitialValues({'vv.consentV1': true});
  final store = await SettingsStore.open();
  return GuardController(speech: SpeechService(), store: store);
}

/// Dựng y như main.dart: `GuardScope` nằm trên Navigator để mọi màn hình tìm thấy
/// controller (kiến trúc đã chốt ở widget_test).
Widget wrap(GuardController controller, Widget home) => MaterialApp(
  theme: buildTheme(),
  builder: (context, child) =>
      GuardScope(controller: controller, child: child!),
  home: home,
);

/// Khổ máy nhỏ + cỡ chữ to nhất người dùng có thể chọn.
void useSmallPhoneLargeText(WidgetTester tester, {double scale = 2.0}) {
  tester.view.physicalSize = const Size(720, 1280); // 360 x 640 dp
  tester.view.devicePixelRatio = 2.0;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

/// Đếm node có hành động chạm trong toàn bộ cây con của [node].
///
/// `SemanticsData.actions` là một **mask bit** (int), không phải Set - compiler
/// đã sửa cho em chỗ này sau khi em đoán sai. Muốn test "có chạm" thì AND với
/// `SemanticsAction.tap.index`.
int countTapActions(SemanticsNode node) {
  var n = (node.getSemanticsData().actions & SemanticsAction.tap.index) != 0
      ? 1
      : 0;
  node.visitChildren((child) {
    n += countTapActions(child);
    return true;
  });
  return n;
}

/// Màu chữ thật của một `Text` đã render (đọc từ RenderObject, không đoán từ source).
Color textColorOf(WidgetTester tester, Finder text) {
  final render = tester.renderObject<RenderParagraph>(text);
  return render.text.style!.color!;
}

/// `GuardScreen.initState` gọi `startGuard` -> `boot()` await `YoloDetector.load()`
/// (thứ không bao giờ hoàn tất trong môi trường test), nên `.timeout(60s)` ở
/// guard_controller để lại một Timer vẫn còn sống khi cây widget bị gỡ - framework
/// kết tội "A Timer is still pending" cho một test BỐ CỤC ĐÃ ĐẠT. Cho đồng hồ giả
/// chạy qua cả 60 giây để nó nở hết, vứt exception vì `boot()` đã tự catch.
Future<void> drainBootTimer(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 61));
  tester.takeException();
}

void main() {
  group('tương phản', () {
    test('bảng màu Tone đạt 4.5:1 trên đúng nền nó được dùng', () {
      // Mỗi cặp dưới đây là một chỗ chữ THẬT đang đứng trong app.
      const pairs = <(String, Color, Color)>[
        // (mô tả, màu chữ, màu nền) - mỗi bộ là một chỗ chữ THẬT đang đứng trong app.
        ('chữ thường trên nền đen', Tone.fg, Tone.bg),
        ('chữ phụ (dim) trên nền đen', Tone.dim, Tone.bg),
        ('nút vàng: chữ đen trên accent', Colors.black, Tone.accent),
        ('chip info trên surface', Tone.info, Tone.surface),
        ('chip warning trên surface', Tone.warning, Tone.surface),
        ('chip critical trên surface', Tone.critical, Tone.surface),
        ('chip dim trên surface', Tone.dim, Tone.surface),
        ('nút outline: chữ trắng trên surface', Tone.fg, Tone.surface),
        ('nút outline: hint dim trên surface', Tone.dim, Tone.surface),
      ];
      for (final (name, fg, bg) in pairs) {
        final ratio = Tone.contrastRatio(fg, bg);
        expect(
          ratio,
          greaterThanOrEqualTo(7.0),
          reason: '$name: $ratio:1 < 7.0:1',
        );
      }
    });

    testWidgets('nút outline không được phép lấy màu chữ trùng màu nền nút', (
      tester,
    ) async {
      useSmallPhoneLargeText(tester, scale: 1.0);
      // Đây chính xác là cách screens.dart/settings_screen.dart gọi nút phụ:
      // `color: Tone.surface, filled: false` với ý "nút này không tô nền".
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: Center(
              child: BigButton(
                label: 'Im lặng',
                color: Tone.surface,
                filled: false,
                onTap: () {},
              ),
            ),
          ),
        ),
      );
      final label = find.text('Im lặng');
      expect(label, findsOneWidget);
      final fg = textColorOf(tester, label);
      // Lưới an toàn trong kit.dart phải đổi chữ sang Tone.fg và viền sang Tone.dim.
      expect(
        fg,
        isNot(equals(Tone.surface)),
        reason: 'chữ == màu nền nút nghĩa là vô hình',
      );
      expect(Tone.contrastRatio(fg, Tone.surface), greaterThanOrEqualTo(7.0));
    });

    testWidgets('nút filled vẫn giữ chữ đen trên nền màu như thiết kế', (
      tester,
    ) async {
      useSmallPhoneLargeText(tester, scale: 1.0);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: Center(
              child: BigButton(label: 'Bắt đầu', onTap: () {}),
            ),
          ),
        ),
      );
      expect(textColorOf(tester, find.text('Bắt đầu')), equals(Colors.black));
    });
  });

  group('chịu cỡ chữ to', () {
    // 1.0 KHÔNG phải cỡ mặc định an toàn: đo thật trên 360x640 dp, màn hình canh báo
    // từng TRÀN 62 px ở đúng chữ 1.0x vì hai nút to đặt cạnh nhau (mỗi nút 158 dp,
    // `hint` tiếng Việt bị dồn thành cột 283 dp). Test chỉ ở 2.0 sẽ không thấy lỗi
    // đó, nên vòng lặp quét cả THANG cỡ chữ (1.0 -> 3.0x) nhân với hai bề ngang
    // hẹp nhất hay gặp ở Việt Nam: 320 dp (máy đời cũ) và 360 dp (máy rẻ 2020+).
    for (final (scale, widthDp) in const [
      (1.0, 360.0),
      (1.3, 360.0), // mức "Large" mặc định của nhiều máy Android VN
      (1.4, 320.0),
      (1.5, 360.0),
      (2.0, 360.0),
      (2.0, 320.0),
      (3.0, 360.0), // cực đại trong Accessibility -> screen này phải còn dùng được
    ]) {
      testWidgets(
        'màn hình canh báo không tràn hộp ở chữ ${scale}x, ngang $widthDp dp',
        (tester) async {
          tester.view.physicalSize = Size(widthDp * 2, 640 * 2);
          tester.view.devicePixelRatio = 2.0;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(
            tester.platformDispatcher.clearTextScaleFactorTestValue,
          );
          final controller = await makeController();
          // Nhồi ba câu CRITICAL dài — trường hợp xấu nhất: chữ 24sp (-> 48sp khi scale
          // 2.0), mỗi câu dài hơn một màn hình.
          controller.log.addAll([
            for (final t in const [
              'Tránh ra — xe máy đang tới sát phía trước bên phải, cách hai mét',
              'Bậc xuống ngay trước mặt, cách một mét rưỡi, đi chậm thôi',
              'Người đứng chắn giữa lối đi, cách ba mét, đang di chuyển về phía bạn',
            ])
              AlertLine(
                text: t,
                tier: Tier.critical,
                kind: 'voice',
                at: DateTime(2026),
              ),
          ]);
          await tester.pumpWidget(
            wrap(controller, GuardScreen(controller: controller)),
          );
          await tester.pump();
          // `takeException()` trả về null khi cây render sạch; một `RenderFlex overflowed`
          // sẽ rơi đúng vào đây và làm fail test — đó chính là cách nó từng âm thầm cắt
          // nửa dưới câu cảnh báo mà không ai thấy.
          expect(tester.takeException(), isNull);
          await drainBootTimer(tester);
        },
      );
    }
  });

  group('ngữ nghĩa cho TalkBack', () {
    testWidgets('khung hình chỉ có MỘT node chạm, không đọc đúp', (
      tester,
    ) async {
      useSmallPhoneLargeText(tester, scale: 1.0);
      final controller = await makeController();
      await tester.pumpWidget(
        wrap(controller, GuardScreen(controller: controller)),
      );
      await tester.pump();
      // RegExp chứ không phải chuỗi chặn: nhãn của một node `Semantics` gộp cả nhãn
      // của con cháu (ở đây là câu "Đang mở camera..."), nên so bằng chuỗi đầy đủ
      // sẽ vỡ mỗi lần ai đó thêm một chữ vào khung hình.
      final frame = find.bySemanticsLabel(RegExp('Nghe mô tả phía trước'));
      expect(frame, findsOneWidget);
      final node = tester.getSemantics(frame);
      // Chính node mang nhãn phải là node có hành động chạm, và bên dưới nó không
      // được còn node con nào cũng biết chạm nữa: đó đúng là hậu quả của việc đặt
      // `Semantics(onTap:)` bao ngoài `GestureDetector(onTap:)` — TalkBack đọc hai
      // lần cùng một câu và người dùng không biết chạm cái nào mới ăn.
      expect(
        node.getSemanticsData().actions & SemanticsAction.tap.index,
        isNot(0),
      );
      // Đếm riêng con cháu (không tính chính node - nó CÓ chạm là đúng):
      var nested = 0;
      node.visitChildren((child) {
        nested += countTapActions(child);
        return true;
      });
      expect(
        nested,
        0,
        reason: 'node con trùng hành động chạm -> TalkBack đọc đúp',
      );
      await drainBootTimer(tester);
    });
    testWidgets('chip trạng thái không bị biến mất ở text scale >= 1.3 và icon phân biệt trạng thái', (
      tester,
    ) async {
      useSmallPhoneLargeText(tester, scale: 1.5);
      final controller = await makeController();
      controller.log.add(AlertLine(text: 'Cẩn thận. Người phía trước, cách hai bước.', tier: Tier.critical, kind: 'alert', at: DateTime.now()));
      await tester.pumpWidget(
        wrap(controller, GuardScreen(controller: controller)),
      );
      await tester.pump();

      // Chip trạng thái mic / im lặng / 3D Sonar vẫn hiển thị ở text scale 1.5x
      expect(find.textContaining('3D Sonar'), findsOneWidget);

      // Icon cảnh báo critical hiển thị rõ ràng
      expect(find.byIcon(Icons.warning_rounded), findsOneWidget);

      await drainBootTimer(tester);
    });
  });

  group('chế độ Sáng (Light Mode) đạt chuẩn WCAG AAA', () {
    test('toàn bộ cặp màu TonePalette.light đạt >= 7.0:1', () {
      const p = TonePalette.light;
      final pairs = <(String, Color, Color)>[
        ('fg trên bg', p.fg, p.bg),
        ('dim trên bg', p.dim, p.bg),
        ('fg trên surface', p.fg, p.surface),
        ('dim trên surface', p.dim, p.surface),
        ('fg trên surfaceRaised', p.fg, p.surfaceRaised),
        ('dim trên surfaceRaised', p.dim, p.surfaceRaised),
        ('accent trên surface', p.accent, p.surface),
        ('accent trên bg', p.accent, p.bg),
        ('accent trên surfaceRaised', p.accent, p.surfaceRaised),
        ('onAccent trên accent', p.onAccent, p.accent),
        ('cyan trên surface', p.cyan, p.surface),
        ('info trên surface', p.info, p.surface),
        ('info trên surfaceRaised', p.info, p.surfaceRaised),
        ('warning trên surface', p.warning, p.surface),
        ('warning trên surfaceRaised', p.warning, p.surfaceRaised),
        ('critical trên surface', p.critical, p.surface),
        ('critical trên surfaceRaised', p.critical, p.surfaceRaised),
        ('onCritical trên critical', p.onCritical, p.critical),
      ];
      for (final (name, fg, bg) in pairs) {
        final ratio = Tone.contrastRatio(fg, bg);
        expect(
          ratio,
          greaterThanOrEqualTo(7.0),
          reason: '$name: $ratio:1 < 7.0:1',
        );
      }
    });

    testWidgets('BigButton ở Light Mode giữ chữ trắng trên accent và chữ tối trên surface', (
      tester,
    ) async {
      useSmallPhoneLargeText(tester, scale: 1.0);
      const p = TonePalette.light;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildLightTheme(),
          home: Scaffold(
            body: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                BigButton(label: 'Bắt đầu', onTap: () {}),
                const SizedBox(height: 12),
                BigButton(
                  label: 'Im lặng',
                  color: Tone.surface,
                  filled: false,
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      );

      final startFg = textColorOf(tester, find.text('Bắt đầu'));
      expect(startFg, equals(Colors.white));
      expect(Tone.contrastRatio(startFg, p.accent), greaterThanOrEqualTo(7.0));

      final muteFg = textColorOf(tester, find.text('Im lặng'));
      expect(muteFg, equals(p.fg));
      expect(Tone.contrastRatio(muteFg, p.surface), greaterThanOrEqualTo(7.0));
    });

    for (final scale in const [1.0, 2.0]) {
      testWidgets('GuardScreen ở Light Mode không tràn hộp tại textScale ${scale}x', (
        tester,
      ) async {
        useSmallPhoneLargeText(tester, scale: scale);
        final controller = await makeController();
        await controller.setThemeMode(ThemeMode.light, announce: false);
        controller.log.add(
          AlertLine(
            text: 'Cẩn thận. Xe máy bên trái, cách hai bước.',
            tier: Tier.warning,
            kind: 'alert',
            at: DateTime(2026),
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: buildLightTheme(),
            darkTheme: buildDarkTheme(),
            themeMode: controller.themeMode,
            builder: (context, child) =>
                GuardScope(controller: controller, child: child!),
            home: GuardScreen(controller: controller),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        await drainBootTimer(tester);
      });
    }
  });
}
