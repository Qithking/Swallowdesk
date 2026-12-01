import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:swallowdesk/main.dart';

/// 应用骨架冒烟测试：六页导航均能构建（内存假数据，无网络依赖）
void main() {
  testWidgets('六页导航切换冒烟', (tester) async {
    // 模拟真实桌面窗口 1180×760（默认 800×600 会误报窄窗溢出）
    tester.view.physicalSize = const Size(1180, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const SwallowdeskApp());
    await tester.pump();

    // 默认首页：左导航与"关于"入口可见
    expect(find.text('首页'), findsWidgets);
    expect(find.text('关于'), findsOneWidget);

    // 切传输页（页内含 900ms 文件进度 Timer，不用 pumpAndSettle，用固定帧推进）
    await tester.tap(find.text('传输').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 950));

    // 设备页：页头文案
    await tester.tap(find.text('设备').first);
    await tester.pump();
    expect(find.text('本机作为源端 / 消费端的双视角权限视图 · 局域网发现默认关'), findsOneWidget);

    // 分组页：默认"我的分组"含创建分组主按钮
    await tester.tap(find.text('分组').first);
    await tester.pump();
    expect(find.text('创建分组'), findsOneWidget);

    // 统计页：默认"我的统计"KPI
    await tester.tap(find.text('统计').first);
    await tester.pump();
    expect(find.text('累计被用次数'), findsOneWidget);

    // 设置页：页头文案
    await tester.tap(find.text('设置').first);
    await tester.pump();
    expect(find.text('应用自身设置（基座配置映射 fabric.toml / allow.toml / tokens.toml）'), findsOneWidget);
  });
}
