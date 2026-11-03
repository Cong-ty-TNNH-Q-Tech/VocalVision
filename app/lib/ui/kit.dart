/// Nền tảng giao diện cho người khiếm thị / giảm thị lực nghiêm trọng.
///
/// Ba quy tắc dẫn tới mọi quyết định dưới đây:
///  1. Chạm phải dễ: nút cao >= 88-96 dp, cách nhau rõ, không có vùng chết gần mép.
///  2. Nhìn phải thấy: nền tối sâu, chữ vàng/trắng tương phản cao (WCAG AAA), cỡ chữ
///     gốc đã lớn (không bắt người dùng tìm hệ số phóng đại), phân cấp thị giác rõ.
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

  static const bg = Color(0xFF07090E);
  static const fg = Color(0xFFFFFFFF);
  static const accent = Color(0xFFFFD60A); // vàng kim tương phản cao - hành động chính
  static const dim = Color(0xFFC4C9D4);
  static const critical = Color(0xFFFF453A);
  static const warning = Color(0xFFFF9F0A);
  static const info = Color(0xFF32D74B);
  static const surface = Color(0xFF141821);
  static const surfaceRaised = Color(0xFF1C2230);
  static const border = Color(0xFF2B3346);

  /// Tỷ số tương phản WCAG 2.1 giữa hai màu (công thức của W3C).
  ///
  /// Hàm này tồn tại vì `Color` trong Flutter không hề phản đối khi chữ trùng nền:
  /// đặt chữ `#141821` lên nền `#141821` là hợp lệ, chạy êm, và vô hình. Có phép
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
      fontSize: 32,
      fontWeight: FontWeight.w800,
      height: 1.15,
      letterSpacing: -0.5,
    ),
    headlineMedium: TextStyle(
      fontSize: 24,
      fontWeight: FontWeight.w800,
      height: 1.2,
      letterSpacing: -0.3,
    ),
    titleLarge: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
    bodyLarge: TextStyle(fontSize: 20, height: 1.45),
    bodyMedium: TextStyle(fontSize: 18, height: 1.45),
    bodySmall: TextStyle(fontSize: 16, color: Tone.dim, height: 1.4),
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
    appBarTheme: const AppBarTheme(
      backgroundColor: Tone.bg,
      foregroundColor: Tone.fg,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontSize: 24,
        fontWeight: FontWeight.w800,
        color: Tone.fg,
        letterSpacing: -0.3,
      ),
    ),
    sliderTheme: SliderThemeData(
      trackHeight: 10,
      activeTrackColor: Tone.accent,
      inactiveTrackColor: Tone.border,
      thumbColor: Tone.accent,
      overlayColor: Tone.accent.withValues(alpha: 0.2),
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 14),
      trackShape: const RoundedRectSliderTrackShape(),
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
    // thành đúng màu nền của nút (tức vô hình). Nút outline không được phép lấy
    // màu chữ trùng màu nền.
    final onSurfaceBg = !filled && color == Tone.surface;
    final fg = filled ? Colors.black : (onSurfaceBg ? Tone.fg : color);
    final edge = filled ? color : (onSurfaceBg ? Tone.border : color.withValues(alpha: 0.75));

    final scale = MediaQuery.textScalerOf(context).scale(100) / 100;
    final screenH = MediaQuery.sizeOf(context).height;
    final compact = screenH < 700 || scale >= 1.4;
    final showHint = hint != null && scale < 1.5 && screenH >= 700;
    final labelMaxLines = scale >= 2.5 ? 1 : 2;
    final showBadgeBox = icon != null && scale < 1.35;

    return Semantics(
      button: true,
      enabled: enabled,
      label: hint == null ? label : '$label. $hint',
      child: Material(
        color: filled ? color : Tone.surface,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: BorderRadius.circular(20),
          child: Container(
            constraints: BoxConstraints(
              minHeight: compact ? 82 : 94,
              minWidth: double.infinity,
            ),
            padding: EdgeInsets.symmetric(
              horizontal: scale >= 1.8 ? 14 : 18,
              vertical: compact ? 12 : 15,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: edge, width: filled ? 2.5 : 2.0),
              boxShadow: filled && enabled
                  ? [
                      BoxShadow(
                        color: color.withValues(alpha: 0.22),
                        blurRadius: 16,
                        offset: const Offset(0, 6),
                      ),
                    ]
                  : null,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icon != null) ...[
                  if (showBadgeBox)
                    Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: filled
                            ? Colors.black.withValues(alpha: 0.14)
                            : (onSurfaceBg
                                  ? Tone.surfaceRaised
                                  : color.withValues(alpha: 0.15)),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(
                        icon,
                        size: 28,
                        color: enabled ? fg : fg.withValues(alpha: 0.4),
                      ),
                    )
                  else
                    Icon(
                      icon,
                      size: 30,
                      color: enabled ? fg : fg.withValues(alpha: 0.4),
                    ),
                  const SizedBox(width: 14),
                ],
                Flexible(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: icon != null && showBadgeBox
                        ? CrossAxisAlignment.start
                        : CrossAxisAlignment.center,
                    children: [
                      Text(
                        label,
                        maxLines: labelMaxLines,
                        overflow: TextOverflow.ellipsis,
                        textAlign: icon != null && showBadgeBox
                            ? TextAlign.left
                            : TextAlign.center,
                        style: TextStyle(
                          fontSize: compact ? 23 : 24,
                          fontWeight: FontWeight.w800,
                          height: 1.18,
                          color: enabled ? fg : fg.withValues(alpha: 0.4),
                        ),
                      ),
                      if (showHint) ...[
                        const SizedBox(height: 3),
                        Text(
                          hint!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: icon != null && showBadgeBox
                              ? TextAlign.left
                              : TextAlign.center,
                          style: TextStyle(
                            fontSize: 15,
                            height: 1.25,
                            color: (enabled ? fg : fg.withValues(alpha: 0.4))
                                .withValues(alpha: 0.78),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (!filled && showBadgeBox) ...[
                  const SizedBox(width: 8),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 26,
                    color: Tone.dim.withValues(alpha: 0.75),
                  ),
                ],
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
  const SectionTitle(this.text, {super.key, this.icon});
  final String text;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Padding(
      padding: const EdgeInsets.only(top: 22, bottom: 10),
      child: Row(
        children: [
          Container(
            width: 5,
            height: 24,
            decoration: BoxDecoration(
              color: Tone.accent,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          const SizedBox(width: 10),
          if (icon != null) ...[
            Icon(icon, size: 22, color: Tone.accent),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.headlineMedium,
            ),
          ),
        ],
      ),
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
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Semantics(
      button: true,
      selected: selected,
      // trình đọc màn hình phải nói được "đã chọn", không chỉ đọc nhãn
      label: hint == null
          ? '$label${selected ? ', đã chọn' : ''}'
          : '$label. $hint${selected ? ', đã chọn' : ''}',
      child: Material(
        color: selected ? Tone.accent.withValues(alpha: 0.14) : Tone.surface,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(18),
          child: Container(
            constraints: const BoxConstraints(minHeight: 74),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: selected ? Tone.accent : Tone.border,
                width: selected ? 2.5 : 1.5,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected
                        ? Tone.accent.withValues(alpha: 0.2)
                        : Tone.surfaceRaised,
                  ),
                  child: Icon(
                    selected
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_off_rounded,
                    size: 24,
                    color: selected ? Tone.accent : Tone.dim,
                  ),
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
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: selected ? Tone.accent : Tone.fg,
                        ),
                      ),
                      if (hint != null) ...[
                        const SizedBox(height: 3),
                        Text(
                          hint!,
                          style: const TextStyle(fontSize: 15, color: Tone.dim),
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
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Semantics(
      button: true,
      checked: value,
      label: hint == null ? label : '$label. $hint',
      child: Material(
        color: value ? Tone.surfaceRaised : Tone.surface,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          onTap: () => onChanged(!value),
          borderRadius: BorderRadius.circular(18),
          child: Container(
            constraints: const BoxConstraints(minHeight: 74),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: value ? Tone.accent.withValues(alpha: 0.6) : Tone.border,
                width: 1.5,
              ),
            ),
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
                          fontWeight: FontWeight.w700,
                          color: Tone.fg,
                        ),
                      ),
                      if (hint != null) ...[
                        const SizedBox(height: 3),
                        Text(
                          hint!,
                          style: const TextStyle(fontSize: 15, color: Tone.dim),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                // `Switch` bên trong một hàng đã là `Semantics(button, checked)` sẽ
                // sinh THÊM một node toggle nữa: TalkBack đọc hai mục cho cùng một
                // lựa chọn. Tắt chạm và tắt ngữ nghĩa cho Switch.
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
    // MỘT dòng, cắt bằng dấu ba chấm — ở MỌI cỡ chữ.
    return Container(
      margin: const EdgeInsets.only(right: 8, bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: Tone.surface,
        borderRadius: BorderRadius.circular(30),
        border: Border.all(color: color.withValues(alpha: 0.75), width: 1.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 17, color: color),
            const SizedBox(width: 7),
          ],
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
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
