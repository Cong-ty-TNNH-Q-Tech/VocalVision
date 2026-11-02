/// Nền tảng giao diện cho người khiếm thị / giảm thị lực nghiêm trọng.
///
/// Ba quy tắc dẫn tới mọi quyết định dưới đây:
///  1. Chạm phải dễ: nút cao >= 96 dp, cách nhau rõ, không có vùng chết gần mép.
///  2. Nhìn phải thấy: nền đen tuyệt đối, chữ vàng/trắng tương phản cao, cỡ chữ
///     gốc đã lớn (không bắt người dùng tìm hệ số phóng đại).
///  3. Nghe phải đủ: mọi nút có `Semantics` tự mô tả (TalkBack đọc được), và mọi
///     thao tác quan trọng đều được xác nhận bằng lời chứ không bằng hình.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../engine/risk.dart';

/// Bảng màu tương phản cao. Tên class là `Tone` chứ không phải `Ink`: Flutter
/// đã có `Ink` trong material, trùng tên thì mọi tham chiếu đều ambiguous.
class Tone {
  Tone._();

  static const bg = Color(0xFF000000);
  static const fg = Color(0xFFFFFFFF);
  static const accent = Color(0xFFFFD400); // vàng - hành động chính
  static const dim = Color(0xFFBDBDBD);
  static const critical = Color(0xFFFF3B30);
  static const warning = Color(0xFFFF9F0A);
  static const info = Color(0xFF4CD964);
  static const surface = Color(0xFF141414);

  /// Tỷ số tương phản WCAG 2.1 giữa hai màu (công thức của W3C).
  ///
  /// Hàm này tồn tại vì `Color` trong Flutter không hề phản đối khi chữ trùng nền:
  /// đặt chữ `#141414` lên nền `#141414` là hợp lệ, chạy êm, và vô hình. Có phép
  /// đo để test chứng minh "≥ 4.5:1" thay vì để em tin bằng mắt. Chỉ áp cho chữ
  /// thường; WCAG miễn tương phản với chữ bị disable.
  static double contrastRatio(Color a, Color b) {
    final l1 = _relLuminance(a), l2 = _relLuminance(b);
    final hi = l1 > l2 ? l1 : l2, lo = l1 > l2 ? l2 : l1;
    return (hi + 0.05) / (lo + 0.05);
  }

  static double _relLuminance(Color c) {
    double lin(double v) => v <= 0.03928
        ? v / 12.92
        : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
    return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b);
  }

  /// Màu theo mức cảnh báo. Dùng enum chứ không dùng chuỗi: gọi nhầm tên mức
  /// thì im lặng rơi về màu xám, người dùng không phân biệt được "không có gì"
  /// với "app vẽ nhầm".
  static Color forTier(Tier tier) => switch (tier) {
    Tier.critical => critical,
    Tier.warning => warning,
    Tier.info => info,
    Tier.none => dim,
  };
}

ThemeData buildTheme() {
  const base = TextTheme(
    displaySmall: TextStyle(
      fontSize: 34,
      fontWeight: FontWeight.w800,
      height: 1.15,
    ),
    headlineMedium: TextStyle(
      fontSize: 28,
      fontWeight: FontWeight.w700,
      height: 1.2,
    ),
    titleLarge: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
    bodyLarge: TextStyle(fontSize: 22, height: 1.45),
    bodyMedium: TextStyle(fontSize: 19, height: 1.45),
    bodySmall: TextStyle(fontSize: 17, color: Tone.dim, height: 1.4),
  );
  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    scaffoldBackgroundColor: Tone.bg,
    colorScheme: const ColorScheme.dark(
      primary: Tone.accent,
      onPrimary: Colors.black,
      secondary: Tone.accent,
      surface: Tone.surface,
      onSurface: Tone.fg,
      error: Tone.critical,
    ),
    textTheme: base.apply(bodyColor: Tone.fg, displayColor: Tone.fg),
    // không cho hiệu ứng điều hướng làm lệch nhịp chạm của người khiếm thị
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.iOS: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.windows: FadeUpwardsPageTransitionsBuilder(),
      },
    ),
  );
}

/// Nút chạm lớn, có nhãn đọc được. `hint` là dòng nhỏ dưới nhãn chính.
class BigButton extends StatelessWidget {
  const BigButton({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.hint,
    this.color = Tone.accent,
    this.filled = true,
    this.enabled = true,
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final String? hint;
  final Color color;
  final bool filled;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    // Lưới an toàn tương phản. Caller hay truyền `color: Tone.surface` với ý "nút
    // này không tô nền"; công thức `fg = color` bên dưới biến CHỮ + ICON + VIỀN
    // thành đúng màu nền của nút (#141414 trên #141414, tương phản 1,05:1 - tức vô
    // hình). Bảy nút trong app đang sai như vậy, gồm cả nút "Im lặng" là nút người
    // dùng bấm nhiều nhất. Nút outline không được phép lấy màu chữ trùng màu nền.
    final onSurfaceBg = !filled && color == Tone.surface;
    final fg = filled ? Colors.black : (onSurfaceBg ? Tone.fg : color);
    final edge = filled ? color : (onSurfaceBg ? Tone.dim : color);
    // Ở cỡ chữ to, `hint` (dài ~40 ký tự) bị buộc xuống hàng liên tục trong ô 90-160
    // dp và biến nút thành cây cột cao gần 600 dp -> cả màn hình tràn. Hint vẫn nằm
    // trong `Semantics.label` ở trên, nên người dùng TalkBack còn nghe được; chỉ
    // phần HÌNH lùi lại. test/accessibility_test.dart chốt hành vi này.
    // Hai điều kiện, đều do đo mà ra:
    //  * `scale < 1.5`: chữ to thì một hint ~40 ký tự đã cao hơn chính cái nút.
    //  * `height >= 700 dp`: trên máy 360x640 dp (kịch bản thật: máy rẻ, màn nhỏ),
    //    hai hàng hint ăn hết chỗ của khung hình - mà khung hình mới là nơi người
    //    còn thị lực nhìn vào. Máy 360x800 dp trở lên (đa số điện thoại 2020+) vẫn
    //    đầy đủ hint.
    final scale = MediaQuery.textScalerOf(context).scale(100) / 100;
    final showHint =
        hint != null &&
        scale < 1.5 &&
        MediaQuery.sizeOf(context).height >= 700;
    // Ở 3.0x (mức tối đa của Accessibility Android) hai dòng nhãn 78 px đã là 188 dp,
    // riêng cặp nút chiếm 452 dp -> màn hình 640 dp tràn 138 dp. Một dòng + dấu ba
    // chấm giữ được nút "Kết thúc" nằm trong tầm tay; TalkBack vẫn đọc nhãn đầy đủ.
    final labelMaxLines = scale >= 2.5 ? 1 : 2;
    return Semantics(
      button: true,
      enabled: enabled,
      label: hint == null ? label : '$label. $hint',
      child: Material(
        color: filled ? color : Tone.surface,
        borderRadius: BorderRadius.circular(22),
        child: InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: BorderRadius.circular(22),
          child: Container(
            constraints: const BoxConstraints(
              minHeight: 96,
              minWidth: double.infinity,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: edge, width: 3),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 34, color: fg),
                  const SizedBox(width: 14),
                ],
                Flexible(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        // HAI dòng là trần cứng, đo trên 320x640 dp + chữ 2.0x (kịch
                        // bản xấu nhất: máy rất hẹp và phóng to hết cỡ). Ở đó cỡ chữ
                        // 52 px, nhãn "Kết thúc ca trực" cần 4 dòng; để nó cao thêm thì
                        // hai nút ngốn 502 dp và màn hình TRÀN 39 px - nghĩa là nút
                        // "Kết thúc" bị đẩy một phần ra ngoài, đúng cái nút mà người
                        // dùng phải bấm khi có gì sai. TalkBack không bị ảnh hưởng:
                        // `Semantics.label` ở trên vẫn là chuỗi đầy đủ.
                        maxLines: labelMaxLines,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w800,
                          color: enabled ? fg : fg.withValues(alpha: 0.4),
                        ),
                      ),
                      if (showHint)
                        Text(
                          hint!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 16,
                            color: (enabled ? fg : fg.withValues(alpha: 0.4))
                                .withValues(alpha: 0.75),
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
}

/// Tiêu đề mục, đọc thành tiếng bởi trình đọc màn hình khi gặp.
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 8),
      child: Text(text, style: Theme.of(context).textTheme.headlineMedium),
    ),
  );
}

/// Đoạn chữ dài cho người đọc chậm: giãn dòng rộng, tương phản cao.
class BodyText extends StatelessWidget {
  const BodyText(this.text, {super.key, this.color = Tone.fg});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: color),
    ),
  );
}

/// Một lựa chọn trong nhóm radio (độ nhạy, ngôn ngữ...). Cả hàng là vùng chạm.
class ChoiceRow extends StatelessWidget {
  const ChoiceRow({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.hint,
  });

  final String label;
  final String? hint;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    // trình đọc màn hình phải nói được "đã chọn", không chỉ đọc nhãn
    label: hint == null
        ? '$label${selected ? ', đã chọn' : ''}'
        : '$label. $hint${selected ? ', đã chọn' : ''}',
    child: Material(
      color: selected ? Tone.accent.withValues(alpha: 0.14) : Tone.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          constraints: const BoxConstraints(minHeight: 72),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? Tone.accent : Tone.surface,
              width: 3,
            ),
          ),
          child: Row(
            children: [
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                size: 28,
                color: selected ? Tone.accent : Tone.dim,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        color: selected ? Tone.accent : Tone.fg,
                      ),
                    ),
                    if (hint != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        hint!,
                        style: const TextStyle(fontSize: 16, color: Tone.dim),
                      ),
                    ],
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

/// Công tắc lớn kèm nhãn, dùng cho bật/tắt tiếng và bật/tắt lớp vật thể.
class BigSwitchRow extends StatelessWidget {
  const BigSwitchRow({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.hint,
  });

  final String label;
  final String? hint;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    checked: value,
    label: hint == null ? label : '$label. $hint',
    child: Material(
      color: Tone.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: () => onChanged(!value),
        borderRadius: BorderRadius.circular(16),
        child: Container(
          // 68 dp là thấp hơn mức tối thiểu 72 dp mà checklist đề ra cho một điểm
          // chạm; ngón tay run và màn hình ướt thì chạm hụt xuống khe giữa hai hàng.
          constraints: const BoxConstraints(minHeight: 72),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                        color: Tone.fg,
                      ),
                    ),
                    if (hint != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        hint!,
                        style: const TextStyle(fontSize: 16, color: Tone.dim),
                      ),
                    ],
                  ],
                ),
              ),
              // `Switch` bên trong một hàng đã là `Semantics(button, checked)` sẽ
              // sinh THÊM một node toggle nữa: TalkBack đọc hai mục cho cùng một
              // lựa chọn và người dùng không biết cái nào thật. Hàng là control duy
              // nhất, nên công tắc chỉ còn vai trò minh họa: tắt chạm và tắt ngữ nghĩa.
              // Tap lên nó xuyên qua `IgnorePointer` rơi xuống `InkWell` của hàng.
              ExcludeSemantics(
                child: IgnorePointer(
                  child: Switch(
                    value: value,
                    onChanged: null,
                    activeThumbColor: Tone.accent,
                    activeTrackColor: Tone.accent.withValues(alpha: 0.35),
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

/// Dòng trạng thái ngắn (model, giọng nói, fps...).
class StatusChip extends StatelessWidget {
  const StatusChip({
    super.key,
    required this.text,
    this.color = Tone.dim,
    this.icon,
  });
  final String text;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    // MỘT dòng, cắt bằng dấu ba chấm — ở MỌI cỡ chữ. Đo thật: trên 360x640 dp, hai
    // dòng nhãn trạng thái biến hàng chip thành 176 dp và cả màn hình canh báo tràn
    // 62 px. Chip chỉ là nhắc lại trạng thái; nội dung đầy đủ đã có trong
    // `healthLine()` (đọc bằng lời) và trong dòng chữ ở giữa khung hình.
    return Container(
      margin: const EdgeInsets.only(right: 10, bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: Tone.surface,
        borderRadius: BorderRadius.circular(30),
        border: Border.all(color: color, width: 2),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 8),
          ],
          // nhãn trạng thái dài hơn chiều rộng màn hình (360 dp) thì phải thu gọn,
          // không được đẩy hàng chip tràn ngang
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16,
                color: color,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
