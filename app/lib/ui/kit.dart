/// Nền tảng giao diện cho người khiếm thị / giảm thị lực nghiêm trọng.
///
/// Ba quy tắc dẫn tới mọi quyết định dưới đây:
///  1. Chạm phải dễ: nút cao >= 88-96 dp, cách nhau rõ, không có vùng chết gần mép.
///  2. Nhìn phải thấy: nền tối sâu Obsidian Midnight (#060911), thẻ Midnight Slate (#101726),
///     viền thép xanh mảnh (#23304A), điểm nhấn Electric Sky (#38BDF8) + trắng sáng
///     tương phản cao (WCAG AAA >= 7.0:1), phân cấp thị giác rõ.
///  3. Nghe phải đủ: mọi nút có `Semantics` tự mô tả (TalkBack đọc được), và mọi
///     thao tác quan trọng đều được xác nhận bằng lời chứ không bằng hình.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/risk.dart';

/// Bảng màu tương phản cao WCAG AAA.
class Tone {
  Tone._();

  static const bg = Color(0xFF060911); // Deep Obsidian Midnight
  static const surface = Color(0xFF101726); // Midnight Slate
  static const surfaceRaised = Color(0xFF182238); // Elevated Midnight Glass
  static const border = Color(0xFF23304A); // Subtle Steel Blue hairline
  static const borderLight = Color(0xFF33476B); // Active hairline

  static const fg = Color(0xFFF8FAFC); // Crisp Snow White
  static const dim = Color(0xFFB8C7E0); // Cool Mist Silver (10.4:1+ trên surface)

  // Bảng nhấn Arctic Sky hiện đại nhưng vẫn giữ chuẩn WCAG AAA >= 7.0:1
  static const accent = Color(0xFF38BDF8); // Electric Sky Blue
  static const cyan = Color(0xFF67E8F9); // Luminous Ice Cyan
  static const info = Color(0xFF34D399); // Emerald Mint
  static const warning = Color(0xFFFBBF24); // Warm Solar Gold
  static const critical = Color(0xFFFF8296); // Vivid Rose Coral (7.6:1+ trên surface)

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
    dividerColor: Tone.border,
    cardColor: Tone.surface,
    colorScheme: const ColorScheme.dark(
      primary: Tone.accent,
      onPrimary: Colors.black,
      secondary: Tone.cyan,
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

/// Nút chạm lớn công thái học, hỗ trợ rung phản hồi Haptic Feedback, nhãn rõ ràng.
class BigButton extends StatelessWidget {
  const BigButton({
    super.key,
    required this.label,
    required this.onTap,
    this.onLongPress,
    this.icon,
    this.iconAccent,
    this.hint,
    this.color = Tone.accent,
    this.filled = true,
    this.enabled = true,
    this.isGlowing = false,
  });

  final String label;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final IconData? icon;
  final Color? iconAccent;
  final String? hint;
  final Color color;
  final bool filled;
  final bool enabled;
  final bool isGlowing;

  @override
  Widget build(BuildContext context) {
    // Lưới an toàn tương phản: nền surface luôn dùng chữ Tone.fg bất kể filled.
    final isSurfaceCard = color == Tone.surface;
    final useFilledStyle = filled && !isSurfaceCard;
    final fg = useFilledStyle ? Colors.black : (isSurfaceCard ? Tone.fg : color);
    final edge = useFilledStyle
        ? color.withValues(alpha: 0.9)
        : (isSurfaceCard ? Tone.borderLight.withValues(alpha: 0.75) : color.withValues(alpha: 0.65));
    final badgeTint = iconAccent ?? fg;

    final scale = MediaQuery.textScalerOf(context).scale(100) / 100;
    final screenH = MediaQuery.sizeOf(context).height;
    final compact = screenH < 700 || scale >= 1.4;
    final showHint = hint != null && scale < 1.5 && screenH >= 700;
    final labelMaxLines = scale >= 2.5 ? 1 : 2;
    final showBadgeBox = icon != null && scale < 1.35;
    final gradientColors = useFilledStyle && isGlowing && enabled
        ? (color == Tone.critical
            ? [color, const Color(0xFFFFA3B1)]
            : [color, Tone.cyan])
        : null;

    return Semantics(
      button: true,
      enabled: enabled,
      label: hint == null ? label : '$label. $hint',
      child: Material(
        color: useFilledStyle
            ? (gradientColors != null
                ? Colors.transparent
                : (enabled ? color : color.withValues(alpha: 0.55)))
            : Tone.surface,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          onTap: enabled && onTap != null
              ? () {
                  HapticFeedback.lightImpact();
                  onTap!();
                }
              : null,
          onLongPress: enabled && onLongPress != null
              ? () {
                  HapticFeedback.heavyImpact();
                  onLongPress!();
                }
              : null,
          borderRadius: BorderRadius.circular(20),
          child: ExcludeSemantics(
            child: Container(
              constraints: BoxConstraints(
                minHeight: compact ? 74 : (isGlowing ? 88 : 80),
                minWidth: double.infinity,
              ),
              padding: EdgeInsets.symmetric(
                horizontal: scale >= 1.8 ? 14 : 18,
                vertical: compact ? 10 : 13,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                gradient: gradientColors != null
                    ? LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: gradientColors,
                      )
                    : null,
                border: Border.all(
                  color: edge,
                  width: useFilledStyle ? (isGlowing ? 1.5 : 1.4) : 1.2,
                ),
                boxShadow: useFilledStyle && enabled && isGlowing
                    ? [
                        BoxShadow(
                          color: color.withValues(alpha: 0.22),
                          blurRadius: 20,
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
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(14),
                          color: useFilledStyle
                              ? Colors.black.withValues(alpha: 0.14)
                              : (isSurfaceCard
                                  ? badgeTint.withValues(alpha: 0.14)
                                  : color.withValues(alpha: 0.14)),
                          border: useFilledStyle
                              ? null
                              : Border.all(
                                  color: badgeTint.withValues(alpha: 0.30),
                                  width: 1,
                                ),
                        ),
                        child: Icon(
                          icon,
                          size: 23,
                          color: enabled
                              ? (useFilledStyle ? Colors.black : badgeTint)
                              : fg.withValues(alpha: 0.4),
                        ),
                      )
                    else
                      Icon(
                        icon,
                        size: 28,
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
                            fontSize: compact ? 20 : 21,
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
                              fontSize: 16,
                              height: 1.25,
                              color: (enabled ? fg : fg.withValues(alpha: 0.4))
                                  .withValues(alpha: 0.80),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (!useFilledStyle && showBadgeBox) ...[
                    const SizedBox(width: 8),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 22,
                      color: Tone.dim.withValues(alpha: 0.72),
                    ),
                  ],
                ],
              ),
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
      padding: const EdgeInsets.only(top: 20, bottom: 10),
      child: Row(
        children: [
          Container(
            width: 4,
            height: 20,
            decoration: BoxDecoration(
              color: Tone.accent,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          const SizedBox(width: 10),
          if (icon != null) ...[
            Icon(icon, size: 20, color: Tone.accent),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w800,
              ),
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
      label: hint == null ? label : '$label. $hint',
      child: Material(
        color: selected ? Tone.surfaceRaised : Tone.surface,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          borderRadius: BorderRadius.circular(18),
          child: ExcludeSemantics(
            child: Container(
              constraints: const BoxConstraints(minHeight: 84),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: selected ? Tone.accent : Tone.border,
                  width: selected ? 1.8 : 1.2,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    selected
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_off_rounded,
                    size: 24,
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
                            fontSize: 19,
                            fontWeight: FontWeight.w700,
                            color: selected ? Tone.accent : Tone.fg,
                          ),
                        ),
                        if (hint != null) ...[
                          const SizedBox(height: 3),
                          Text(
                            hint!,
                            style: const TextStyle(fontSize: 16, color: Tone.dim, height: 1.3),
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
    ),
  );
}

/// Công tắc lớn kèm nhãn trạng thái rõ ràng, dùng cho bật/tắt tiếng và bật/tắt các tính năng.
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
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        button: true,
        checked: value,
        label: hint == null ? label : '$label. $hint',
        child: Material(
          color: value ? Tone.surfaceRaised : Tone.surface,
          borderRadius: BorderRadius.circular(18),
          child: InkWell(
            onTap: () {
              HapticFeedback.selectionClick();
              onChanged(!value);
            },
            borderRadius: BorderRadius.circular(18),
            child: ExcludeSemantics(
              child: Container(
                constraints: const BoxConstraints(minHeight: 84),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: value ? Tone.accent.withValues(alpha: 0.7) : Tone.border,
                    width: value ? 1.8 : 1.2,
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
                              fontSize: 19,
                              fontWeight: FontWeight.w700,
                              color: Tone.fg,
                            ),
                          ),
                          if (hint != null) ...[
                            const SizedBox(height: 3),
                            Text(
                              hint!,
                              style: const TextStyle(fontSize: 16, color: Tone.dim, height: 1.3),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: value ? Tone.accent.withValues(alpha: 0.18) : Tone.bg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: value ? Tone.accent.withValues(alpha: 0.55) : Tone.border,
                        ),
                      ),
                      child: Text(
                        value ? 'BẬT' : 'TẮT',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: value ? Tone.accent : Tone.dim,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    // ExcludeSemantics để TalkBack chỉ đọc 1 node cho cả hàng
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
      ),
    );
  }
}

/// Dòng trạng thái gọn nhẹ kèm icon hoặc chấm chỉ báo.
class StatusChip extends StatelessWidget {
  const StatusChip({
    super.key,
    required this.text,
    this.color = Tone.dim,
    this.icon,
    this.showDot = true,
  });

  final String text;
  final Color color;
  final IconData? icon;
  final bool showDot;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(right: 6, bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.28), width: 1.0),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 6),
          ] else if (showDot) ...[
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(shape: BoxShape.circle, color: color),
            ),
            const SizedBox(width: 6),
          ],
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

/// Badge trạng thái hiện đại với chấm phát sáng và viền màu theo mức rủi ro.
class StatusBadge extends StatelessWidget {
  const StatusBadge({
    super.key,
    required this.label,
    this.color = Tone.info,
    this.icon,
  });

  final String label;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.5), width: 1.2),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color,
              boxShadow: [
                BoxShadow(
                  color: color.withValues(alpha: 0.9),
                  blurRadius: 5,
                  spreadRadius: 1,
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          if (icon != null) ...[
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: color,
              letterSpacing: 0.3,
            ),
          ),
        ],
      ),
    );
  }
}

/// Thanh TopBar chuẩn công thái học có nút quay lại lớn và nhãn rõ ràng.
class TopBar extends StatelessWidget implements PreferredSizeWidget {
  const TopBar({
    super.key,
    required this.title,
    this.subtitle,
    this.onBack,
    this.actions,
  });

  final String title;
  final String? subtitle;
  final VoidCallback? onBack;
  final List<Widget>? actions;

  @override
  Size get preferredSize => Size.fromHeight(subtitle != null ? 72 : 58);

  @override
  Widget build(BuildContext context) {
    final canPop = Navigator.of(context).canPop();
    return SafeArea(
      bottom: false,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: const BoxDecoration(
          color: Tone.bg,
          border: Border(bottom: BorderSide(color: Tone.border, width: 1.2)),
        ),
        child: Row(
          children: [
            if (canPop || onBack != null)
              Semantics(
                button: true,
                label: 'Quay lại',
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 56, minHeight: 56),
                  child: IconButton(
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, color: Tone.fg, size: 24),
                    onPressed: () {
                    HapticFeedback.lightImpact();
                    if (onBack != null) {
                      onBack!();
                    } else {
                      Navigator.of(context).maybePop();
                    }
                  },
                ),
                ),
              )
            else
              const SizedBox(width: 6),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: Tone.fg,
                      letterSpacing: -0.3,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: Tone.dim,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            ...?actions,
          ],
        ),
      ),
    );
  }
}

/// Thẻ thông tin Nhóm tác giả & Đơn vị nghiên cứu đề tài KHKT.
class AuthorsCard extends StatelessWidget {
  const AuthorsCard({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: EdgeInsets.all(compact ? 14 : 16),
      decoration: BoxDecoration(
        color: Tone.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Tone.border, width: 1.2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Tone.cyan.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.school_rounded,
                  color: Tone.cyan,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Nhóm tác giả đề tài KHKT',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: Tone.cyan,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Lớp 12A1 • THPT Chu Văn An - Thái Nguyên',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: Tone.dim,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: Tone.bg.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Tone.border),
            ),
            child: const Column(
              children: [
                _AuthorRow(
                  name: 'Nguyễn Cảnh Thắng',
                  birth: '28/09/2009',
                  role: 'Đồng tác giả',
                ),
                Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Divider(color: Tone.border, height: 1),
                ),
                _AuthorRow(
                  name: 'Nguyễn Duy Quang',
                  birth: '30/08/2009',
                  role: 'Đồng tác giả',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AuthorRow extends StatelessWidget {
  const _AuthorRow({
    required this.name,
    required this.birth,
    required this.role,
  });

  final String name;
  final String birth;
  final String role;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: Tone.accent.withValues(alpha: 0.15),
            shape: BoxShape.circle,
            border: Border.all(color: Tone.accent.withValues(alpha: 0.5)),
          ),
          child: const Icon(
            Icons.person_rounded,
            color: Tone.accent,
            size: 20,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    name,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: Tone.fg,
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: Tone.surfaceRaised,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Tone.border),
                    ),
                    child: Text(
                      role,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: Tone.accent,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                'Sinh ngày: $birth',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Tone.dim,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
