import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import 'icons.dart';
import 'theme.dart';

/// ============ 徽章（va-badge：ok / relay / purple / offb / danger） ============
class Badge extends StatelessWidget {
  final String text;
  final String kind;
  const Badge(this.text, {super.key, this.kind = 'ok'});

  @override
  Widget build(BuildContext context) {
    final (fg, bg) = switch (kind) {
      'ok' => (AppColors.ok, onColor(AppColors.ok, .10)),
      'relay' => (AppColors.accent, AppColors.accentBg),
      'purple' => (AppColors.purple, onColor(AppColors.purple, .10)),
      'offb' => (AppColors.dim, AppColors.greyBadge),
      'danger' => (AppColors.danger, onColor(AppColors.danger, .10)),
      _ => (AppColors.dim, AppColors.panel2),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Text(text, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: fg)),
    );
  }
}

/// ============ 小操作按钮（va-act） ============
class ActButton extends StatelessWidget {
  final String label;
  final String kind; // normal / blue / danger
  final VoidCallback? onTap;
  final String? icon;
  const ActButton(this.label, {super.key, this.kind = 'normal', this.onTap, this.icon});

  @override
  Widget build(BuildContext context) {
    final fg = switch (kind) { 'blue' => AppColors.accent, 'danger' => AppColors.danger, _ => AppColors.dim };
    final bc = switch (kind) { 'blue' => onColor(AppColors.accent, .35), 'danger' => onColor(AppColors.danger, .35), _ => AppColors.line2 };
    return _MiniBtn(
      onTap: onTap,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[LineIcon(icon!, size: 13, color: fg), const SizedBox(width: 4)],
        Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: fg)),
      ]),
      border: Border.all(color: onTap == null ? AppColors.line : bc),
    );
  }
}

/// 小按钮基座：白底圆角 8，悬停微染（桌面端 hover）
class _MiniBtn extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final Border border;
  const _MiniBtn({required this.child, this.onTap, required this.border});
  @override
  State<_MiniBtn> createState() => _MiniBtnState();
}

class _MiniBtnState extends State<_MiniBtn> {
  bool _hover = false;
  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: widget.onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: widget.onTap == null ? Colors.transparent : (_hover ? AppColors.hover : AppColors.panel),
            borderRadius: BorderRadius.circular(8),
            border: widget.border,
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

/// ============ 主按钮（va-btn）/ 幽灵按钮 ============
class PrimaryBtn extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;
  final String? icon;
  const PrimaryBtn(this.label, {super.key, this.onTap, this.icon});
  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: onTap == null ? AppColors.accent.withValues(alpha: .45) : AppColors.accent,
            borderRadius: BorderRadius.circular(10),
            boxShadow: onTap == null ? null : [BoxShadow(color: onColor(AppColors.accent, .25), offset: const Offset(0, 3), blurRadius: 8)],
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (icon != null) ...[LineIcon(icon!, size: 14, color: Colors.white), const SizedBox(width: 6)],
            Text(label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Colors.white)),
          ]),
        ),
      ),
    );
  }
}

class GhostBtn extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;
  final String? icon;
  final Color? color; // null 时取运行时 AppColors.dim（默认值不能放 const 构造）
  const GhostBtn(this.label, {super.key, this.onTap, this.icon, this.color});
  @override
  Widget build(BuildContext context) {
    final c = color ?? AppColors.dim;
    return _MiniBtn(
      onTap: onTap,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[LineIcon(icon!, size: 14, color: c), const SizedBox(width: 5)],
        Text(label, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c)),
      ]),
      border: Border.all(color: AppColors.line2),
    );
  }
}

/// ============ 开关（va-switch） ============
class AppSwitch extends StatelessWidget {
  final bool on;
  final ValueChanged<bool> onChanged;
  const AppSwitch({super.key, required this.on, required this.onChanged});
  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () => onChanged(!on),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: 38, height: 21,
          decoration: BoxDecoration(
            color: on ? AppColors.accent : const Color(0xFFc8d2df),
            borderRadius: BorderRadius.circular(999),
          ),
          child: AnimatedAlign(
            duration: const Duration(milliseconds: 150),
            alignment: on ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              width: 17, height: 17, margin: const EdgeInsets.all(2),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(999),
                  boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: .2), offset: const Offset(0, 1), blurRadius: 3)]),
            ),
          ),
        ),
      ),
    );
  }
}

/// ============ 迷你进度条（va-mini） ============
class MiniBar extends StatelessWidget {
  final int pct;
  final bool warn;
  const MiniBar(this.pct, {super.key, this.warn = false});
  @override
  Widget build(BuildContext context) {
    return Container(
      width: 64, height: 4,
      decoration: BoxDecoration(color: const Color(0x141c2430), borderRadius: BorderRadius.circular(999)),
      child: Align(
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: pct.clamp(0, 100) / 100,
          child: Container(
            decoration: BoxDecoration(
              color: warn ? AppColors.warn : AppColors.accent,
              borderRadius: BorderRadius.circular(999),
            ),
          ),
        ),
      ),
    );
  }
}

/// ============ 分区标题行（va-sect：标题 + 分隔线 + 说明 + 右侧插槽） ============
class SectionHeader extends StatelessWidget {
  final String title;
  final String? note;
  final List<Widget> trailing;
  const SectionHeader(this.title, {super.key, this.note, this.trailing = const []});
  @override
  Widget build(BuildContext context) {
    return Row(children: [
      Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
      if (note != null) ...[
        const SizedBox(width: 8),
        Expanded(child: Container(height: 1, color: AppColors.line)),
        const SizedBox(width: 8),
        Text(note!, style: TextStyle(fontSize: 11, color: AppColors.faint)),
      ] else
        const Expanded(child: SizedBox()),
      ...trailing,
    ]);
  }
}

/// ============ 页头（va-h + va-sub） ============
class PageHeader extends StatelessWidget {
  final String title;
  final String sub;
  const PageHeader(this.title, {super.key, required this.sub});
  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      const SizedBox(height: 4),
      Text(sub, style: TextStyle(fontSize: 12, color: AppColors.dim)),
    ]);
  }
}

/// ============ 页签（ptabs：白卡胶囊组） ============
class PageTabs extends StatelessWidget {
  final List<String> tabs;
  final int current;
  final ValueChanged<int> onChanged;
  const PageTabs({super.key, required this.tabs, required this.current, required this.onChanged});
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(color: AppColors.panel, borderRadius: BorderRadius.circular(12), boxShadow: shadow),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < tabs.length; i++)
          _TabItem(tabs[i], selected: i == current, onTap: () => onChanged(i)),
      ]),
    );
  }
}

class _TabItem extends StatefulWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _TabItem(this.label, {required this.selected, required this.onTap});
  @override
  State<_TabItem> createState() => _TabItemState();
}

class _TabItemState extends State<_TabItem> {
  bool _hover = false;
  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: widget.selected ? AppColors.accentBg : (_hover ? AppColors.hover : Colors.transparent),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(widget.label, style: TextStyle(
            fontSize: 12,
            fontWeight: widget.selected ? FontWeight.w700 : FontWeight.w500,
            color: widget.selected ? AppColors.accent : AppColors.dim,
          )),
        ),
      ),
    );
  }
}

/// ============ 白卡容器（va-card / hcard 通用底座） ============
class PanelCard extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  final double radius;
  const PanelCard({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.radius = 14});
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(color: AppColors.panel, borderRadius: BorderRadius.circular(radius), boxShadow: shadow),
      child: child,
    );
  }
}

/// ============ KPI 卡 ============
class KpiCard extends StatelessWidget {
  final String value;
  final String label;
  const KpiCard(this.value, {super.key, required this.label});
  @override
  Widget build(BuildContext context) {
    return PanelCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(value, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Text(label, style: TextStyle(fontSize: 11, color: AppColors.dim)),
      ]),
    );
  }
}

/// ============ 简易下拉选择（原生 select 的 Flutter 映射） ============
class AppSelect<T> extends StatelessWidget {
  final T value;
  final List<(T, String)> items; // (value, label)
  final ValueChanged<T?> onChanged;
  final double fontSize;
  final bool border; // false = 无边框（2026-12-03 二轮：首页口令切换下拉）
  const AppSelect({super.key, required this.value, required this.items, required this.onChanged, this.fontSize = 12.5, this.border = true});
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: AppColors.panel,
        border: border ? Border.all(color: AppColors.line2) : null,
        borderRadius: BorderRadius.circular(10),
      ),
      child: DropdownButton<T>(
        value: value,
        underline: const SizedBox.shrink(),
        isDense: true,
        padding: const EdgeInsets.symmetric(vertical: 7),
        style: TextStyle(fontSize: fontSize, color: AppColors.fg),
        icon: LineIcon('chev', size: 13, color: AppColors.faint),
        dropdownColor: AppColors.panel,
        items: [for (final (v, lb) in items) DropdownMenuItem<T>(value: v, child: Text(lb))],
        onChanged: onChanged,
      ),
    );
  }
}

/// ============ 对话框骨架（dl-mask / dl） ============
Future<T?> showAppDialog<T>(BuildContext context, {required WidgetBuilder builder}) {
  return showDialog<T>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: .35),
    builder: (ctx) => Dialog(
      backgroundColor: AppColors.panel,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(padding: const EdgeInsets.all(22), child: builder(ctx)),
      ),
    ),
  );
}

/// 对话框标题 + 说明 + 警示盒（deny）
class DlgHead extends StatelessWidget {
  final String title;
  final String desc;
  final String? deny;
  const DlgHead(this.title, {super.key, required this.desc, this.deny});
  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      Text(desc, style: TextStyle(fontSize: 11.5, color: AppColors.dim, height: 1.5)),
      if (deny != null) ...[
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: onColor(AppColors.warn, .11), borderRadius: BorderRadius.circular(10)),
          child: Text(deny!, style: TextStyle(fontSize: 11, color: AppColors.warn, height: 1.5)),
        ),
      ],
      const SizedBox(height: 14),
    ]);
  }
}

/// 对话框表单行（fr：label + 控件）
class DlgField extends StatelessWidget {
  final String label;
  final Widget child;
  const DlgField(this.label, this.child, {super.key});
  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: TextStyle(fontSize: 11, color: AppColors.faint)),
      const SizedBox(height: 6),
      child,
      const SizedBox(height: 12),
    ]);
  }
}

/// 空态提示（2026-12-03 UI 优化：替代纯文本空列表提示，居中图标 + 主副文案）
class EmptyHint extends StatelessWidget {
  final String text; // 主文案
  final String? sub; // 副文案（操作引导）
  const EmptyHint(this.text, {super.key, this.sub});
  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 52, height: 52,
            decoration: BoxDecoration(color: AppColors.panel2, borderRadius: BorderRadius.circular(999)),
            alignment: Alignment.center,
            child: LineIcon('inbox', size: 24, color: AppColors.faint),
          ),
          const SizedBox(height: 12),
          Text(text, textAlign: TextAlign.center, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.dim)),
          if (sub != null) ...[
            const SizedBox(height: 6),
            Text(sub!, textAlign: TextAlign.center, style: TextStyle(fontSize: 12, height: 1.5, color: AppColors.faint)),
          ],
        ]),
      ),
    );
  }
}

/// 自定义标题栏（2026-12-03）：macOS 系统红绿灯移除后，右区顶部提供
/// 窗口拖动区 + 右上角最小化/最大化/关闭三按钮（window_manager 驱动）
class AppTitleBar extends StatelessWidget {
  const AppTitleBar({super.key});
  @override
  Widget build(BuildContext context) {
    return DragToMoveArea(
      child: Container(
        height: 44,
        // 2026-12-03 UI：背景与左侧导航 rail 同色（navBg），右区标题栏与左面板视觉一致
        decoration: BoxDecoration(
          color: AppColors.navBg,
          border: Border(bottom: BorderSide(color: AppColors.line)),
        ),
        child: Row(children: [
          const Spacer(), // 左侧留白即为拖动热区
          _winBtn('min', windowManager.minimize, hover: AppColors.panel2),
          _winBtn('max', () async {
            // 已最大化则还原，否则最大化（先查状态再切换）
            if (await windowManager.isMaximized()) {
              await windowManager.unmaximize();
            } else {
              await windowManager.maximize();
            }
          }, hover: AppColors.panel2),
          _winBtn('close', windowManager.close, hover: AppColors.danger, fgHover: Colors.white),
        ]),
      ),
    );
  }

  /// 窗口控制钮：40x44 命中区，hover 高亮（关闭钮 hover 红，贴近桌面端惯例）
  Widget _winBtn(String icon, Future<void> Function() onTap, {Color? hover, Color? fgHover}) =>
      _HoverWinBtn(icon: icon, onTap: onTap, hoverColor: hover, hoverFg: fgHover);
}

class _HoverWinBtn extends StatefulWidget {
  final String icon;
  final Future<void> Function() onTap;
  final Color? hoverColor;
  final Color? hoverFg;
  const _HoverWinBtn({required this.icon, required this.onTap, this.hoverColor, this.hoverFg});
  @override
  State<_HoverWinBtn> createState() => _HoverWinBtnState();
}

class _HoverWinBtnState extends State<_HoverWinBtn> {
  bool h = false;
  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => h = true),
      onExit: (_) => setState(() => h = false),
      child: GestureDetector(
        onTap: () => widget.onTap(),
        child: Container(
          width: 40, height: 44,
          color: h ? (widget.hoverColor ?? AppColors.panel2) : Colors.transparent,
          alignment: Alignment.center,
          child: LineIcon(widget.icon, size: 15,
              color: h && widget.hoverFg != null ? widget.hoverFg : AppColors.dim),
        ),
      ),
    );
  }
}

/// 统一输入框装饰（2026-12-03 UI 优化：圆角 10 / 边框 1.5 / 焦点 accent / 垂直加高）
/// 各页面 TextField 均应引用此规格，避免散装样式漂移
InputDecoration appInputDeco({String? hint, TextStyle? hintStyle}) {
  return InputDecoration(
    hintText: hint,
    hintStyle: hintStyle ?? TextStyle(fontSize: 12.5, color: AppColors.faint),
    isDense: true,
    filled: true,
    fillColor: AppColors.panel2,
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: AppColors.line2, width: 1.5)),
    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: AppColors.accent, width: 1.5)),
    disabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: AppColors.line, width: 1)),
  );
}

/// 对话框输入框（fr input 风格）
class DlgInput extends StatelessWidget {
  final TextEditingController controller;
  final String hint;
  final bool obscure;
  final ValueChanged<String>? onChanged;
  const DlgInput(this.controller, {super.key, required this.hint, this.obscure = false, this.onChanged});
  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      onChanged: onChanged,
      style: TextStyle(fontSize: 13.5, color: AppColors.fg, fontFamily: obscure ? null : monoFamily),
      // 统一输入框装饰（2026-12-03）
      decoration: appInputDeco(hint: hint),
    );
  }
}

/// 对话框底部按钮行（acts）
class DlgActs extends StatelessWidget {
  final VoidCallback onCancel;
  final String okLabel;
  final VoidCallback onOk;
  const DlgActs({super.key, required this.onCancel, required this.okLabel, required this.onOk});
  @override
  Widget build(BuildContext context) {
    return Row(mainAxisAlignment: MainAxisAlignment.end, children: [
      _MiniBtn(
        onTap: onCancel,
        child: Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: Text('取消', style: TextStyle(fontSize: 12.5, color: AppColors.dim))),
        border: Border.all(color: AppColors.line2),
      ),
      const SizedBox(width: 10),
      PrimaryBtn(okLabel, onTap: onOk),
    ]);
  }
}

/// ============ 轻提示（#pdToast：顶部居中深色胶囊） ============
void showAppToast(BuildContext context, String msg) {
  showAppToastVia(Overlay.of(context), msg);
}

/// 树外场景（事件桥回调等无页面 context）直接经 OverlayState 插入：
/// Overlay.of(Navigator.context) 会 No Overlay——Overlay 是 Navigator 的子节点
void showAppToastVia(OverlayState overlay, String msg) {
  final entry = OverlayEntry(
    builder: (_) => Positioned(
      top: 40, left: 0, right: 0,
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          decoration: BoxDecoration(
            color: const Color(0xFF1f2937),
            borderRadius: BorderRadius.circular(10),
            boxShadow: [BoxShadow(color: const Color(0xFF1f2937).withValues(alpha: .35), offset: const Offset(0, 10), blurRadius: 30)],
          ),
          child: Text(msg, style: const TextStyle(fontSize: 12, color: Color(0xFFF2F5F9))),
        ),
      ),
    ),
  );
  overlay.insert(entry);
  Future.delayed(const Duration(milliseconds: 2200), () => entry.remove());
}

/// ============ 头像（渐变圆 + 首字） ============
class Avatar extends StatelessWidget {
  final String name;
  final String colorHex;
  final double size;
  final double radius;
  const Avatar(this.name, this.colorHex, {super.key, this.size = 36, this.radius = 999});
  @override
  Widget build(BuildContext context) {
    final c = Color(int.parse(colorHex.substring(1), radix: 16) | 0xFF000000);
    return Container(
      width: size, height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: [c, Color.lerp(c, Colors.white, .3)!], begin: Alignment.topLeft, end: Alignment.bottomRight),
        borderRadius: BorderRadius.circular(radius),
      ),
      alignment: Alignment.center,
      child: Text(name.characters.first, style: TextStyle(fontSize: size * .39, fontWeight: FontWeight.w700, color: Colors.white)),
    );
  }
}

/// 复制域记录钩子（spec 2026-12-08：复制设备代码/口令只记动作不记内容；
/// AppState 装配时注册为 logger.user，UI 辅助函数不反向依赖全局状态）
void Function(String action)? logCopyAction;

/// 复制到剪贴板 + 吐司反馈；action 非空时记录复制动作（sid.copy / pwd.copy）
void copyText(BuildContext context, String text, String tip, {String? action}) {
  Clipboard.setData(ClipboardData(text: text));
  if (action != null) logCopyAction?.call(action);
  showAppToast(context, tip);
}

/// 设备代码复制小图标（2026-12-03 二轮）：设备代码展示位统一后缀，
/// 点击复制设备代码（复制内容与显示一致：带连字符分段，2026-12-08 统一；非别名）
class CopySidBtn extends StatelessWidget {
  final String shortId;
  const CopySidBtn(this.shortId, {super.key});
  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: () => copyText(context, formatSid(shortId), '设备代码已复制', action: 'sid.copy'),
      tooltip: '复制设备代码',
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
      iconSize: 14,
      icon: Icon(Icons.copy_outlined, color: AppColors.faint),
    );
  }
}

/// ============ 通用表格（va-tbl：th 11px faint / td 12px 行分隔线，末行无线） ============
class AppTable extends StatelessWidget {
  final List<String> headers;
  final List<int> flexes; // 各列 Expanded flex（列宽分配）
  final List<List<Widget>> rows; // 每行单元格（文字样式由调用方决定）
  const AppTable({super.key, required this.headers, required this.flexes, required this.rows});

  /// 单行展开：按 flexes 分配列宽，单元格垂直居中
  List<Widget> _row(List<Widget> cells, {bool head = false}) => [
        for (var i = 0; i < cells.length; i++)
          Expanded(
            flex: i < flexes.length ? flexes[i] : 1,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 10, vertical: head ? 8 : 9),
              child: Align(alignment: Alignment.centerLeft, child: cells[i]),
            ),
          ),
      ];

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      Container(
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.line))),
        child: Row(children: _row([
          for (final h in headers) Text(h, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: AppColors.faint)),
        ], head: true)),
      ),
      for (var r = 0; r < rows.length; r++)
        Container(
          decoration: r == rows.length - 1
              ? null
              : BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.line))),
          child: Row(children: _row(rows[r])),
        ),
    ]);
  }
}
