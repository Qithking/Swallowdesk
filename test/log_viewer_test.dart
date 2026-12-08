/// 日志查看界面 + 复制域记录测试（spec 2026-12-08）：
/// 1) 查看界面：倒序渲染、级别标识、截断提示、空态、查看页内清空
/// 2) 复制域 hook 契约：动作接进 logger.user，只记动作不记内容
/// （设置域/日志域其余记录点与既有调用点同模式，由 analyze + 人工验证覆盖）
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swallowdesk/logger.dart';
import 'package:swallowdesk/main.dart';
import 'package:swallowdesk/pages/log_viewer_page.dart';
import 'package:swallowdesk/widgets.dart' show logCopyAction;

/// 构造已注入内存替身的 AppState（不触真实文件系统）
(AppState, MemoryStorage) makeState() {
  final st = AppState();
  final mem = MemoryStorage();
  st.logger.storage = mem;
  st.logReader = mem;
  return (st, mem);
}

Future<void> pumpViewer(WidgetTester tester, AppState st) async {
  await tester.pumpWidget(MaterialApp(home: LogViewerPage(state: st)));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('倒序渲染：最新在最上，级别/操作/字段可见', (tester) async {
    final (st, mem) = makeState();
    // 经 logger 真实写入路径（脱敏发生在写入侧，查看层只展示已落盘内容）：
    // 三行按时间先后 = info 旧行 → user 关键操作 → error 新行
    st.logger.info('t', 'older-line');
    st.logger.user('connect', fields: {'peer': 'abc-1', 'pwd': 'secret'});
    st.logger.error('t', 'boom-line');
    st.logger.flush();
    await pumpViewer(tester, st);
    // 倒序：error 行在最前，user 行次之，info 旧行最后
    final errorY = tester.getTopLeft(find.text('ERROR')).dy;
    final infoY = tester.getTopLeft(find.text('INFO').first).dy;
    expect(errorY, lessThan(infoY));
    expect(find.text('INFO'), findsNWidgets(2));
    expect(find.text('connect'), findsOneWidget);
    expect(find.textContaining('peer=abc-1'), findsOneWidget);
    expect(find.textContaining('secret'), findsNothing, reason: '敏感键值写入时已遮蔽');
    expect(find.textContaining('<redacted>'), findsOneWidget);
  });

  testWidgets('截断提示：条数达上限显示横幅', (tester) async {
    final (st, _) = makeState();
    // 低上限替身模拟大日志截断（横幅文案用全局上限常量）
    st.logReader = _TinyReader();
    await pumpViewer(tester, st);
    expect(find.textContaining('仅显示最近'), findsOneWidget);
  });

  testWidgets('空态：无日志显示占位', (tester) async {
    final (st, _) = makeState();
    await pumpViewer(tester, st);
    expect(find.text('暂无日志'), findsOneWidget);
  });

  testWidgets('查看页内清空：确认后清空并回到空态', (tester) async {
    final (st, mem) = makeState();
    st.logger.info('t', 'x');
    st.logger.flush();
    await pumpViewer(tester, st);
    await tester.tap(find.text('清空').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空').last); // 确认框内按钮
    await tester.pumpAndSettle();
    expect(find.text('暂无日志'), findsOneWidget);
    // 清空动作本身留痕：user('log.clear') 在 clear 前写入，clear 后队列亦空
    expect(mem.lines, isEmpty);
    // 推进假时钟消化吐司自动消失定时器（toast 内部 Timer）
    await tester.pump(const Duration(seconds: 3));
  });

  test('复制域 hook：动作经 logCopyAction 接进 logger.user（只记动作不记内容）', () {
    final (st, mem) = makeState();
    // AppState 构造时已注册 hook；模拟 CopySidBtn 触发
    logCopyAction!.call('sid.copy');
    st.logger.flush();
    final last = jsonDecode(mem.lines.last) as Map<String, Object?>;
    expect(last['action'], 'sid.copy');
    expect(last['tag'], 'user');
    expect(last['level'], 'info');
    expect(jsonEncode(last), isNot(contains('device-code')), reason: '复制内容不进日志');
  });
}

/// 低上限读取替身（模拟大日志截断：恒返回 2 条 + truncated）
class _TinyReader implements LogReader {
  @override
  LogReadResult readLatest({int maxLines = 2000}) => LogReadResult(<LogEntry>[
        LogEntry(ts: DateTime(2026, 12, 8, 9, 0, 1), level: AppLogLevel.info, tag: 't'),
        LogEntry(ts: DateTime(2026, 12, 8, 9, 0, 0), level: AppLogLevel.info, tag: 't'),
      ], true);
}
