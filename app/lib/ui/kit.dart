/// Nền tảng giao diện cho người khiếm thị / giảm thị lực nghiêm trọng.
///
/// Ba quy tắc dẫn tới mọi quyết định dưới đây:
///  1. Chạm phải dễ: nút cao >= 96 dp, cách nhau rõ, không có vùng chết gần mép.
///  2. Nhìn phải thấy: nền đen tuyệt đối, chữ vàng/trắng tương phản cao, cỡ chữ
///     gốc đã lớn (không bắt người dùng tìm hệ số phóng đại).
///  3. Nghe phải đủ: mọi nút có `Semantics` tự mô tả (TalkBack đọc được), và mọi
///     thao tác quan trọng đều được xác nhận bằng lời chứ không bằng hình.
library;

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
    displaySmall: TextStyle(fontSize: 34, fontWeight: FontWeight.w800, height: 1.15),
    headlineMedium: TextStyle(fontSize: 28, fontWeight: FontWeight.w700, height: 1.2),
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
    final fg = filled ? Colors.black : color;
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
            constraints: const BoxConstraints(minHeight: 96, minWidth: double.infinity),
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: filled ? color : fg, width: 3),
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
                        style: TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w800,
                          color: enabled ? fg : fg.withValues(alpha: 0.4),
                        ),
                      ),
                      if (hint != null)
                        Text(
                          hint!,
                          style: TextStyle(
                            fontSize: 16,
                            color: (enabled ? fg : fg.withValues(alpha: 0.4)).withValues(alpha: 0.75),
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
    label: hint == null ? '$label${selected ? ', đã chọn' : ''}' : '$label. $hint${selected ? ', đã chọn' : ''}',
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
            border: Border.all(color: selected ? Tone.accent : Tone.surface, width: 3),
          ),
          child: Row(
            children: [
              Icon(selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                  size: 28, color: selected ? Tone.accent : Tone.dim),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label,
                        style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                            color: selected ? Tone.accent : Tone.fg)),
                    if (hint != null)
                      Text(hint!, style: const TextStyle(fontSize: 16, color: Tone.dim)),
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
          constraints: const BoxConstraints(minHeight: 68),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
          child: Row(
            children: [
              Expanded(
                child: Text(label,
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: Tone.fg)),
              ),
              Switch(
                value: value,
                onChanged: onChanged,
                activeThumbColor: Tone.accent,
                activeTrackColor: Tone.accent.withValues(alpha: 0.35),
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
  const StatusChip({super.key, required this.text, this.color = Tone.dim, this.icon});
  final String text;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Container(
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
        if (icon != null) ...[Icon(icon, size: 18, color: color), const SizedBox(width: 8)],
        // nhãn trạng thái dài hơn chiều rộng màn hình (360 dp) thì phải thu gọn,
        // không được đẩy hàng chip tràn ngang
        Flexible(
          child: Text(
            text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 16, color: color, fontWeight: FontWeight.w700),
          ),
        ),
      ],
    ),
  );
}
