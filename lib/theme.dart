import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 设计变量 —— 唯一视觉基准：swallowdesk-ui-prototype.html（v4）:root 变量映射。
/// 层次口径：灰底(--bg) < 导航微灰(#fafbfd) < 白卡(--panel)；深色下反转（最暗 < 稍浅 < 最浅）。
/// 深色模式：main.dart 按设置页 state.theme（0 亮 / 1 深 / 2 跟随系统）计算后写 AppColors.dark，
/// 全部取色为运行时 getter（调用处不可再置于 const 上下文）。
abstract final class AppColors {
  /// 深色模式全局开关（每帧构建前由 main.dart 定板）
  static bool dark = false;

  // —— 亮色板（原型 :root 逐字对应）——
  static const _lBg = Color(0xFFeff1f5);        // --bg 内容区底色
  static const _lPanel = Color(0xFFFFFFFF);     // --panel 白卡
  static const _lPanel2 = Color(0xFFf4f6f9);    // --panel2 次级面板
  static const _lHover = Color(0xFFf0f3f8);     // --hover 悬停底
  static const _lNavBg = Color(0xFFfafbfd);     // 标题栏/左导航微灰底
  static const _lChatSel = Color(0xFFe4e7ec);   // 会话列表选中态（微信式灰）
  static const _lChatFlow = Color(0xFFf7f9fc);  // 消息流底
  static const _lLine = Color(0xFFe5e8ee);      // --line 常规描边
  static const _lLine2 = Color(0xFFd4dbe6);     // --line2 输入框描边
  static const _lFg = Color(0xFF1c2430);        // --fg 主文字
  static const _lDim = Color(0xFF6b7686);       // --dim 次级文字
  static const _lFaint = Color(0xFF8c96a8);     // --faint 弱文字
  static const _lAccent = Color(0xFF2f6bff);    // --accent 主蓝
  static const _lAccentD = Color(0xFF2258e0);   // --accent-d 深蓝（悬停）
  static const _lAccentBg = Color(0x172f6bff);  // --accent-bg 主蓝 9% 透明底
  static const _lOk = Color(0xFF18a862);
  static const _lWarn = Color(0xFFd98a1f);
  static const _lDanger = Color(0xFFe04b4b);
  static const _lPurple = Color(0xFF7d5bd6);
  static const _lOffDot = Color(0xFFb9c2cf);    // 离线点/灰徽
  static const _lGreyBadge = Color(0x1f6b7686); // offb 徽章底（dim 12%）

  // —— 深色板（与亮色同色相、层次反转；主蓝提亮保证对比度）——
  static const _dBg = Color(0xFF15181e);
  static const _dPanel = Color(0xFF20252e);
  static const _dPanel2 = Color(0xFF262c37);
  static const _dHover = Color(0xFF252b35);
  static const _dNavBg = Color(0xFF191d24);
  static const _dChatSel = Color(0xFF2c3340);
  static const _dChatFlow = Color(0xFF181c23);
  static const _dLine = Color(0xFF2b313c);
  static const _dLine2 = Color(0xFF3c4554);
  static const _dFg = Color(0xFFe9edf3);
  static const _dDim = Color(0xFFa3adbd);
  static const _dFaint = Color(0xFF8994a7);
  static const _dAccent = Color(0xFF5b8dff);
  static const _dAccentD = Color(0xFF4a7bf2);
  static const _dAccentBg = Color(0x2a5b8dff); // 深色下透明度略升（16%）
  static const _dOk = Color(0xFF34c47c);
  static const _dWarn = Color(0xFFe6a93f);
  static const _dDanger = Color(0xFFea5c5c);
  static const _dPurple = Color(0xFFa48ee8);
  static const _dOffDot = Color(0xFF4d5665);
  static const _dGreyBadge = Color(0x24a3adbd);

  static Color get bg => dark ? _dBg : _lBg;
  static Color get panel => dark ? _dPanel : _lPanel;
  static Color get panel2 => dark ? _dPanel2 : _lPanel2;
  static Color get hover => dark ? _dHover : _lHover;
  static Color get navBg => dark ? _dNavBg : _lNavBg;
  static Color get chatSel => dark ? _dChatSel : _lChatSel;
  static Color get chatFlow => dark ? _dChatFlow : _lChatFlow;
  static Color get line => dark ? _dLine : _lLine;
  static Color get line2 => dark ? _dLine2 : _lLine2;
  static Color get fg => dark ? _dFg : _lFg;
  static Color get dim => dark ? _dDim : _lDim;
  static Color get faint => dark ? _dFaint : _lFaint;
  static Color get accent => dark ? _dAccent : _lAccent;
  static Color get accentD => dark ? _dAccentD : _lAccentD;
  static Color get accentBg => dark ? _dAccentBg : _lAccentBg;
  static Color get ok => dark ? _dOk : _lOk;
  static Color get warn => dark ? _dWarn : _lWarn;
  static Color get danger => dark ? _dDanger : _lDanger;
  static Color get purple => dark ? _dPurple : _lPurple;
  static Color get offDot => dark ? _dOffDot : _lOffDot;
  static Color get greyBadge => dark ? _dGreyBadge : _lGreyBadge;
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

/// 等宽数字/代码字体（2026-12-03 三端对齐：原 Menlo 为 macOS 专属，
/// 改用打包的 JetBrains Mono，三端渲染一致）
const monoFamily = 'SwallowMono';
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

/// 应用主题：Material3 基底 + 原型视觉变量映射（[dark] 决定 Material 侧色板亮度）。
ThemeData appTheme(bool dark) {
  final brightness = dark ? Brightness.dark : Brightness.light;
  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: ColorScheme.fromSeed(
      seedColor: AppColors.accent,
      primary: AppColors.accent,
      brightness: brightness,
    ),
    scaffoldBackgroundColor: AppColors.bg,
    splashFactory: NoSplash.splashFactory, // 桌面端去水波纹，贴近原型 transition
    // 2026-12-03 三端 UI 对齐：原 '-apple-system' 仅 macOS 可解析（Win/Linux
    // 回退系统字体导致视觉差异），改用打包的 Noto Sans SC；fallback 兜底缺字形场景
    fontFamily: 'SwallowSans',
    fontFamilyFallback: const ['PingFang SC', 'Microsoft YaHei UI', 'Noto Sans CJK SC'],
  );
  return base.copyWith(
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: AppColors.accent,
      selectionColor: AppColors.accentBg,
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: WidgetStateProperty.all(6),
      radius: const Radius.circular(999),
      // 滚动条拇指：亮色用主文字低透明，深色用浅色低透明
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.hovered)
          ? onColor(AppColors.fg, .30)
          : onColor(AppColors.fg, .18)),
      minThumbLength: 40,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: AppColors.panel,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    ),
    dropdownMenuTheme: DropdownMenuThemeData(
      textStyle: TextStyle(fontSize: 13, color: AppColors.fg),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: AppColors.panel,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      shadowColor: Colors.black26,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      textStyle: TextStyle(fontSize: 12.5, color: AppColors.fg),
    ),
  );
}

/// ShortId 分组显示：a1b2c3d4e5f60708 → a1b2-c3d4-e5f6-0708（原型 formatSid）。
/// 入参已带连字符时先剥离再分段，保证幂等（显示/复制/输入统一走此函数，2026-12-08）。
String formatSid(String id) {
  final raw = id.replaceAll('-', '');
  final b = StringBuffer();
  for (var i = 0; i < raw.length; i++) {
    b.write(raw[i]);
    if ((i + 1) % 4 == 0 && i + 1 < raw.length) b.write('-');
  }
  return b.toString();
}

/// 设备代码归一化：剥离连字符/空白并转小写（基座 shortId 为小写 16 位 hex）。
String normalizeSid(String raw) => raw.replaceAll('-', '').trim().toLowerCase();

/// 设备代码合法性：归一化后须为 16 位十六进制。
bool isValidSid(String id) => RegExp(r'^[0-9a-f]{16}$').hasMatch(id);

/// 输入框即时统一设备代码格式：仅保留 hex、转小写、4-4-4-4 分段（最多 16 位）。
/// 让“使用时带 -”成为输入常态；提交侧仍以 normalizeSid 剥离，兼容粘贴连续 16 位。
void formatSidCtl(TextEditingController ctl) {
  final raw = ctl.text.toLowerCase().replaceAll(RegExp(r'[^0-9a-f]'), '');
  final fmt = formatSid(raw.length > 16 ? raw.substring(0, 16) : raw);
  if (fmt != ctl.text) {
    ctl.value = TextEditingValue(text: fmt, selection: TextSelection.collapsed(offset: fmt.length));
  }
}

/// 口令掩码显示（2026-12-03 二轮）：前后 2 位明文 + 中间 4 星遮挡；
/// 长度 < 8 时前 2/后 2 会重叠、不足以按规则遮挡，整体逐字掩码
String maskPwd(String p) {
  if (p.length < 8) return '•' * p.length;
  return '${p.substring(0, 2)}****${p.substring(p.length - 2)}';
}

/// 设备标识组合显示（2026-12-03 二轮）：别名(设备代码)
String aliasSidLabel(String alias, String sid) => '$alias(${formatSid(sid)})';
