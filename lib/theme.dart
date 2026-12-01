import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 设计变量 —— 唯一视觉基准：swallowdesk-ui-prototype.html（v4）:root 变量映射。
/// 层次口径：灰底(--bg) < 导航微灰(#fafbfd) < 白卡(--panel)。
abstract final class AppColors {
  static const bg = Color(0xFFeff1f5);        // --bg 内容区底色
  static const panel = Color(0xFFFFFFFF);     // --panel 白卡
  static const panel2 = Color(0xFFf4f6f9);    // --panel2 次级面板
  static const hover = Color(0xFFf0f3f8);     // --hover 悬停底
  static const navBg = Color(0xFFfafbfd);     // 标题栏/左导航微灰底
  static const chatSel = Color(0xFFe4e7ec);   // 会话列表选中态（微信式灰）
  static const chatFlow = Color(0xFFf7f9fc);  // 消息流底
  static const line = Color(0xFFe5e8ee);      // --line 常规描边
  static const line2 = Color(0xFFd4dbe6);     // --line2 输入框描边
  static const fg = Color(0xFF1c2430);        // --fg 主文字
  static const dim = Color(0xFF6b7686);       // --dim 次级文字
  static const faint = Color(0xFF8c96a8);     // --faint 弱文字
  static const accent = Color(0xFF2f6bff);    // --accent 主蓝
  static const accentD = Color(0xFF2258e0);   // --accent-d 深蓝（悬停）
  static const accentBg = Color(0x172f6bff);  // --accent-bg 主蓝 9% 透明底
  static const ok = Color(0xFF18a862);
  static const warn = Color(0xFFd98a1f);
  static const danger = Color(0xFFe04b4b);
  static const purple = Color(0xFF7d5bd6);
  static const offDot = Color(0xFFb9c2cf);    // 离线点/灰徽
  static const greyBadge = Color(0x1f6b7686); // offb 徽章底（dim 12%）
}

/// 透明底色统一用 onColor(color, opacity) 生成，保证与原型 rgba 一致。
Color onColor(Color c, double o) => c.withValues(alpha: o);

/// 设计阴影（--shadow / --shadow-h）。
const List<BoxShadow> shadow = [
  BoxShadow(color: Color(0x0f1c2430), offset: Offset(0, 1), blurRadius: 2),
  BoxShadow(color: Color(0x0f1c2430), offset: Offset(0, 5), blurRadius: 16),
];
const List<BoxShadow> shadowH = [
  BoxShadow(color: Color(0x121c2430), offset: Offset(0, 2), blurRadius: 6),
  BoxShadow(color: Color(0x1a1c2430), offset: Offset(0, 12), blurRadius: 28),
];

/// 等宽数字/代码字体（原型 ui-monospace,Menlo）。
const monoFamily = 'Menlo';
TextStyle mono(double size,
    {FontWeight w = FontWeight.w500, Color? color}) {
  return TextStyle(
    fontFamily: monoFamily,
    fontSize: size,
    fontWeight: w,
    color: color,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
}

/// 应用主题：Material3 基底 + 原型视觉变量映射。
ThemeData appTheme() {
  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.light,
    colorScheme: ColorScheme.fromSeed(
      seedColor: AppColors.accent,
      primary: AppColors.accent,
      brightness: Brightness.light,
    ),
    scaffoldBackgroundColor: AppColors.bg,
    splashFactory: NoSplash.splashFactory, // 桌面端去水波纹，贴近原型 transition
    fontFamily: '-apple-system',
  );
  return base.copyWith(
    textSelectionTheme: const TextSelectionThemeData(
      cursorColor: AppColors.accent,
      selectionColor: AppColors.accentBg,
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: WidgetStateProperty.all(6),
      radius: const Radius.circular(999),
      thumbColor: WidgetStateProperty.resolveWith((s) =>
          s.contains(WidgetState.hovered)
              ? const Color(0x421c2430)
              : const Color(0x211c2430)),
      minThumbLength: 40,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: AppColors.panel,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    ),
    dropdownMenuTheme: DropdownMenuThemeData(
      textStyle: const TextStyle(fontSize: 13, color: AppColors.fg),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: AppColors.panel,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      shadowColor: Colors.black26,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      textStyle: const TextStyle(fontSize: 12.5, color: AppColors.fg),
    ),
  );
}

/// ShortId 分组显示：a1b2c3d4e5f60708 → a1b2-c3d4-e5f6-0708（原型 formatSid）。
String formatSid(String id) {
  final b = StringBuffer();
  for (var i = 0; i < id.length; i++) {
    b.write(id[i]);
    if ((i + 1) % 4 == 0 && i + 1 < id.length) b.write('-');
  }
  return b.toString();
}
