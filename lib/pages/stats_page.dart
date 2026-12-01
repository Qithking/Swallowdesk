import 'package:flutter/material.dart' hide Badge;

import '../data.dart';
import '../icons.dart';
import '../main.dart' show AppState;
import '../theme.dart';
import '../widgets.dart';

/// 统计页：双子页签
/// 我的统计 = 我开通出去的权限被谁使用（次数/占比）；使用统计 = 我使用别人的权限（按设备聚合）
class StatsPage extends StatelessWidget {
  final AppState state;
  const StatsPage({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final mine = state.stab == 0;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const PageHeader('统计', sub: '使用事件本地记账 + 实时上报权限登记方（双向可见）。我的统计 = 我开通出去的；使用统计 = 我使用别人的。'),
        const SizedBox(height: 14),
        PageTabs(tabs: const ['我的统计', '使用统计'], current: state.stab,
            onChanged: (i) { state.stab = i; state.commit(); }),
        const SizedBox(height: 4),
        mine ? _mineBody() : _useBody(context),
      ]),
    );
  }

  /// KPI 行（4 卡，原型 va-kpis）
  Widget _kpis(List<(String, String)> items) => Row(children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(width: 14),
          Expanded(child: KpiCard(items[i].$1, label: items[i].$2)),
        ],
      ]);

  // ================= 我的统计（出向用量） =================
  Widget _mineBody() {
    // 各权限被用总次数（占比条数据源）
    final totals = [for (final s in outStats) s.users.fold(0, (a, u) => a + u.$2)];
    final maxN = totals.fold(0, (a, b) => a > b ? a : b);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 16),
      _kpis([('${kpiOut.opened}', '开通权限数'), ('${kpiOut.activePeers}', '使用中的设备'),
        ('${kpiOut.times}', '累计被用次数'), (kpiOut.bytes, '累计被用流量')]),
      const SizedBox(height: 4),
      _card('chart', '各权限使用次数占比（我开通出去的）', [
        AppTable(
          headers: const ['权限', '使用设备数', '总次数', '指标', '占比'],
          flexes: const [2, 1, 1, 2, 2],
          rows: [
            for (var i = 0; i < outStats.length; i++) [
              Text(outStats[i].proto, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              Text('${outStats[i].users.length}', style: const TextStyle(fontSize: 12)),
              Text('${totals[i]}', style: const TextStyle(fontSize: 12)),
              Text(outStats[i].metric, style: const TextStyle(fontSize: 12, color: AppColors.dim)),
              _Bar(maxN == 0 ? 0 : totals[i] * 100 ~/ maxN),
            ],
          ],
        ),
      ]),
      const SizedBox(height: 14),
      // 每个权限的"谁在使用"明细卡
      for (final s in outStats) ...[
        _card(protoIcon(s.proto), '${s.proto} · 谁在使用', [
          AppTable(
            headers: const ['设备', '次数', '最近使用', '说明'],
            flexes: const [2, 1, 2, 2],
            rows: [
              for (final u in s.users) [
                Text(u.$1, style: const TextStyle(fontSize: 12)),
                Text('${u.$2}', style: const TextStyle(fontSize: 12)),
                Text(u.$3, style: const TextStyle(fontSize: 12, color: AppColors.dim)),
                Text(s.metric, style: const TextStyle(fontSize: 12, color: AppColors.dim)),
              ],
            ],
          ),
        ]),
        const SizedBox(height: 14),
      ],
    ]);
  }

  // ================= 使用统计（入向用量，按设备聚合） =================
  Widget _useBody(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 16),
      _kpis([('${kpiUse.peers}', '使用的设备'), ('${kpiUse.times}', '累计使用次数'),
        (kpiUse.files, '传输文件'), (kpiUse.bytes, '传输流量')]),
      const SizedBox(height: 4),
      for (final g in useStats) ...[
        PanelCard(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const LineIcon('monitor', size: 16, color: AppColors.fg),
              const SizedBox(width: 8),
              Text(g.peer, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
              const SizedBox(width: 8),
              Badge('${g.rows.length} 项权限'),
              const Spacer(),
              Text('我用 ${g.rows.fold(0, (a, r) => a + r.n)} 次',
                  style: const TextStyle(fontSize: 11, color: AppColors.faint)),
            ]),
            const SizedBox(height: 12),
            AppTable(
              headers: const ['权限', '使用次数', '文件 / 流量', '最近使用', ''],
              flexes: const [2, 1, 2, 2, 1],
              rows: [
                for (final r in g.rows) [
                  Text(r.proto, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                  Text('${r.n}', style: const TextStyle(fontSize: 12)),
                  Text(r.files, style: const TextStyle(fontSize: 12, color: AppColors.dim)),
                  Text(r.last, style: const TextStyle(fontSize: 12, color: AppColors.dim)),
                  ActButton('明细', kind: 'blue',
                      onTap: () => showAppToast(context, '用量明细：时长 · 字节 · 事件（原型演示）')),
                ],
              ],
            ),
          ]),
        ),
        const SizedBox(height: 14),
      ],
    ]);
  }

  /// 白卡 + 卡头（icon + 标题）
  Widget _card(String icon, String title, List<Widget> children) => PanelCard(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            LineIcon(icon, size: 16, color: AppColors.fg),
            const SizedBox(width: 8),
            Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
          ]),
          const SizedBox(height: 12),
          ...children,
        ]),
      );
}

/// 占比条形（va-tbl .bar：5px 渐变蓝条）
class _Bar extends StatelessWidget {
  final int pct;
  const _Bar(this.pct);
  @override
  Widget build(BuildContext context) {
    return Container(
      height: 5,
      decoration: BoxDecoration(color: const Color(0x1a1c2430), borderRadius: BorderRadius.circular(999)),
      child: Align(
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: pct.clamp(0, 100) / 100,
          child: Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: [AppColors.accent, onColor(AppColors.accent, .55)]),
              borderRadius: BorderRadius.circular(999),
            ),
          ),
        ),
      ),
    );
  }
}
