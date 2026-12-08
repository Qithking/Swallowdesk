import 'dart:async';

import 'package:flutter/material.dart';

import '../logger.dart' show AppLogLevel, LogEntry, LogReadResult, logReadMaxLines;
import '../main.dart' show AppState;
import '../theme.dart';
import '../widgets.dart';

/// 日志查看界面（spec 2026-12-08）：设置页「日志」分区「查看日志」入口进入。
/// - 倒序展示（最新在最上），含历史轮换文件；超量截断顶部明示
/// - 级别标识：error=红 / warn=橙 / info=灰；条目渲染时间/来源域/操作/摘要/元数据
/// - 手动刷新 + 带确认清空（复用设置页清空确认口径）；基座未加载也可用
class LogViewerPage extends StatefulWidget {
  final AppState state;
  const LogViewerPage({super.key, required this.state});
  @override
  State<LogViewerPage> createState() => _LogViewerPageState();
}

class _LogViewerPageState extends State<LogViewerPage> {
  LogReadResult? _result; // null = 加载中
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// 异步读取防阻塞 UI（读取实现为同步 IO，包 Future 丢到事件队列执行）
  Future<void> _load() async {
    setState(() => _loading = true);
    final r = await Future<LogReadResult>(() => widget.state.logReader.readLatest());
    if (!mounted) return;
    setState(() {
      _result = r;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _head(),
          if (_result != null && _result!.truncated) ...[
            const SizedBox(height: 10),
            _truncBanner(),
          ],
          const SizedBox(height: 10),
          Expanded(child: _list()),
        ]),
      ),
    );
  }

  /// 页头：返回 + 标题 + 刷新/清空
  Widget _head() {
    return Row(children: [
      IconButton(
        onPressed: () => Navigator.pop(context),
        tooltip: '返回设置',
        icon: Icon(Icons.arrow_back, color: AppColors.fg, size: 18),
      ),
      const SizedBox(width: 6),
      Text('日志查看',
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.fg)),
      const SizedBox(width: 8),
      Expanded(
        child: Text('最新在最上 · 含历史滚动文件（单文件 5MB，保留 5 个）',
            style: TextStyle(fontSize: 11, color: AppColors.faint), overflow: TextOverflow.ellipsis),
      ),
      ActButton(_loading ? '读取中…' : '刷新', onTap: _loading ? null : _load),
      const SizedBox(width: 8),
      ActButton('清空', onTap: _loading ? null : _clear),
    ]);
  }

  /// 截断横幅（spec：超出上限在界面顶部明确提示）
  Widget _truncBanner() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(color: AppColors.panel2, borderRadius: BorderRadius.circular(8)),
        child: Text('日志量较大，仅显示最近 $logReadMaxLines 行（更早内容可通过设置页「打开目录」在文件系统中查看）',
            style: TextStyle(fontSize: 11, color: AppColors.warn)),
      );

  Widget _list() {
    final r = _result;
    if (r == null) return const SizedBox.shrink(); // 读取中（按钮已反馈）
    final entries = r.entries;
    if (entries.isEmpty) {
      return Center(
        child: Text('暂无日志',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.faint)),
      );
    }
    return Container(
      decoration: BoxDecoration(color: AppColors.panel, borderRadius: BorderRadius.circular(16)),
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: entries.length,
        separatorBuilder: (_, _) => Container(height: 1, color: AppColors.line),
        itemBuilder: (_, i) => _row(entries[i]),
      ),
    );
  }

  /// 条目行：首行 = 级别徽标 + 时间 + tag + action；次行 = msg；三行 = fields
  Widget _row(LogEntry e) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          _levelBadge(e.level),
          const SizedBox(width: 8),
          Text(_fmtTs(e.ts), style: mono(11, color: AppColors.dim)),
          const SizedBox(width: 8),
          Text(e.tag, style: mono(11, color: AppColors.faint)),
          if (e.action != null) ...[
            const SizedBox(width: 8),
            Flexible(child: Text(e.action!,
                style: mono(11, w: FontWeight.w600, color: AppColors.accent),
                overflow: TextOverflow.ellipsis)),
          ],
        ]),
        if (e.msg != null && e.msg!.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(e.msg!, style: TextStyle(fontSize: 12, color: AppColors.fg)),
        ],
        if (e.fields.isNotEmpty) ...[
          const SizedBox(height: 3),
          // fields 键值摘要（已脱敏内容原样展示）；空值键跳过
          Text(
            [for (final kv in e.fields.entries) if (kv.value != null) '${kv.key}=${kv.value}']
                .join('  '),
            style: mono(11, color: AppColors.dim),
            overflow: TextOverflow.ellipsis,
            maxLines: 2,
          ),
        ],
      ]),
    );
  }

  /// 级别徽标：色块胶囊（error 红 / warn 橙 / info 灰）
  Widget _levelBadge(AppLogLevel level) {
    final (label, color) = switch (level) {
      AppLogLevel.error => ('ERROR', AppColors.danger),
      AppLogLevel.warn => ('WARN', AppColors.warn),
      AppLogLevel.info => ('INFO', AppColors.faint),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(color: color.withValues(alpha: .14), borderRadius: BorderRadius.circular(4)),
      child: Text(label, style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: color, letterSpacing: .5)),
    );
  }

  /// 时间本地时区短格式（跨天场景带日期）
  String _fmtTs(DateTime ts) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(ts.month)}-${two(ts.day)} ${two(ts.hour)}:${two(ts.minute)}:${two(ts.second)}';
  }

  /// 清空（spec：带不可撤销确认，复用设置页清空确认口径；先收敛在途队列再清）
  Future<void> _clear() async {
    final ok = await showAppDialog<bool>(
      context,
      builder: (dctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const DlgHead('清空日志', desc: '删除日志目录下全部日志文件（含滚动历史），操作不可撤销。'),
          const SizedBox(height: 16),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            ActButton('取消', onTap: () => Navigator.pop(dctx, false)),
            const SizedBox(width: 8),
            ActButton('清空', onTap: () => Navigator.pop(dctx, true)),
          ]),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    widget.state.logger.flush();
    widget.state.logger.user('log.clear'); // 清空动作记录在案（与设置页清空同 action）
    widget.state.logger.storage.clear();
    showAppToast(context, '日志已清空');
    await _load();
  }
}
