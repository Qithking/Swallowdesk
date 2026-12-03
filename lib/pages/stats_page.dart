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
        // 批次⑥：demoMode 保留原型常量；真实分支走四元组双视图（R4 不造数据）
        mine
            ? (state.demoMode ? _mineBody() : _realMineBody())
            : (state.demoMode ? _useBody(context) : _realUseBody()),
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

  // ================= 我的统计（出向用量，真实分支批次⑥ AC-5） =================

  /// 我的统计（真实分支）：四元组口径——UI 特化字段（页数/文件数）无基座承载，
  /// 行指标 = 流量 · 时长（R4 不造数据）；开通权限数 = 设备页 shares 树组数
  Widget _realMineBody() {
    final out = state.statsOut;
    final maxN = out.fold(0, (a, s) => a > s.count.toInt() ? a : s.count.toInt());
    final times = out.fold(BigInt.zero, (a, s) => a + s.count);
    final bytes = out.fold(BigInt.zero, (a, s) => a + s.bytes);
    final peers = {for (final s in out) for (final u in s.users) u.peerId}.length;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 16),
      _kpis([('${state.shares.length}', '开通权限数'), ('$peers', '使用中的设备'),
        ('$times', '累计被用次数'), (_fmtBytes(bytes), '累计被用流量')]),
      // KPI 行与下方卡片间距加大（原 4 太贴，2026-12-03 UI 统一）
      const SizedBox(height: 14),
      _card('chart', '各权限使用次数占比（我开通出去的）', [
        out.isEmpty
            ? _emptyHint()
            : AppTable(
                headers: const ['权限', '使用设备数', '总次数', '流量 · 时长', '占比'],
                flexes: const [2, 1, 1, 2, 2],
                rows: [
                  for (final s in out) [
                    Text(_protoName(s.proto), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    Text('${s.peers}', style: const TextStyle(fontSize: 12)),
                    Text('${s.count}', style: const TextStyle(fontSize: 12)),
                    Text('${_fmtBytes(s.bytes)} · ${_fmtDur(s.secs)}', style: TextStyle(fontSize: 12, color: AppColors.dim)),
                    _Bar(maxN == 0 ? 0 : s.count.toInt() * 100 ~/ maxN),
                  ],
                ],
              ),
      ]),
      const SizedBox(height: 14),
      // 每个权限的"谁在使用"明细卡（逐 consumer 四元组行）
      for (final s in out) ...[
        _card(protoIcon(_protoName(s.proto)), '${_protoName(s.proto)} · 谁在使用', [
          AppTable(
            headers: const ['设备', '次数', '最近使用', '流量 · 时长'],
            flexes: const [2, 1, 2, 2],
            rows: [
              for (final u in s.users) [
                // 设备列：别名(设备代码) + 复制图标（2026-12-03 二轮）
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(child: Text(state.devLabelOf(null, u.shortId), style: const TextStyle(fontSize: 12), maxLines: 1, overflow: TextOverflow.ellipsis)),
                  CopySidBtn(u.shortId),
                ]),
                Text('${u.count}', style: const TextStyle(fontSize: 12)),
                Text(_fmtLastAt(u.lastAt), style: TextStyle(fontSize: 12, color: AppColors.dim)),
                Text('${_fmtBytes(u.bytes)} · ${_fmtDur(u.secs)}', style: TextStyle(fontSize: 12, color: AppColors.dim)),
              ],
            ],
          ),
        ]),
        const SizedBox(height: 14),
      ],
    ]);
  }

  // ================= 使用统计（入向用量按设备聚合，真实分支批次⑥ AC-5） =================

  /// 使用统计（真实分支）：假数据 KPI「传输文件」特化字段无承载 → 改「累计时长」；
  /// 「明细」按钮为原型演示断层（行内已展示全部四元组字段），真实分支删除
  Widget _realUseBody() {
    final use = state.statsUse;
    final times = use.fold(BigInt.zero, (a, g) => a + g.count);
    final bytes = use.fold(BigInt.zero, (a, g) => a + g.bytes);
    final secs = use.fold(BigInt.zero, (a, g) => a + g.secs);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 16),
      _kpis([('${use.length}', '使用的设备'), ('$times', '累计使用次数'),
        (_fmtDur(secs), '累计时长'), (_fmtBytes(bytes), '累计流量')]),
      const SizedBox(height: 14),
      if (use.isEmpty) PanelCard(padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16), child: _emptyHint()),
      for (final g in use) ...[
        PanelCard(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              LineIcon('monitor', size: 16, color: AppColors.fg),
              const SizedBox(width: 8),
              // 设备卡头：别名(设备代码) + 复制图标（2026-12-03 二轮）
              Flexible(child: Text(state.devLabelOf(null, g.shortId), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis)),
              CopySidBtn(g.shortId),
              const SizedBox(width: 8),
              Badge('${g.rows.length} 项权限'),
              const Spacer(),
              Text('我用 ${g.count} 次', style: TextStyle(fontSize: 11, color: AppColors.faint)),
            ]),
            const SizedBox(height: 12),
            AppTable(
              headers: const ['权限', '使用次数', '流量 · 时长', '最近使用'],
              flexes: const [2, 1, 2, 2],
              rows: [
                for (final r in g.rows) [
                  Text(_protoName(r.proto), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                  Text('${r.count}', style: const TextStyle(fontSize: 12)),
                  Text('${_fmtBytes(r.bytes)} · ${_fmtDur(r.secs)}', style: TextStyle(fontSize: 12, color: AppColors.dim)),
                  Text(_fmtLastAt(r.lastAt), style: TextStyle(fontSize: 12, color: AppColors.dim)),
                ],
              ],
            ),
          ]),
        ),
        const SizedBox(height: 14),
      ],
    ]);
  }

  /// 空账本提示（无使用事件）
  Widget _emptyHint() => Text('暂无使用记录（记账在 Gate 放行会话关闭后聚合）',
      style: TextStyle(fontSize: 12, color: AppColors.faint));

  /// 协议显示名：protoOptions 反查首个命中（查不到显示协议号本身；账本 proto 为线上全名）
  String _protoName(String code) {
    for (final (name, c) in protoOptions) {
      if (c == code) return name;
    }
    return code;
  }

  /// 字节格式化（1024 进制；四元组 bytes 口径）
  String _fmtBytes(BigInt b) {
    final v = b.toDouble();
    if (v < 1024) return '$b B';
    if (v < 1048576) return '${(v / 1024).toStringAsFixed(1)} KB';
    if (v < 1073741824) return '${(v / 1048576).toStringAsFixed(1)} MB';
    if (v < 1099511627776) return '${(v / 1073741824).toStringAsFixed(1)} GB';
    return '${(v / 1099511627776).toStringAsFixed(1)} TB';
  }

  /// 时长格式化（秒 → 分/时/天；四元组 secs 口径）
  String _fmtDur(BigInt s) {
    final v = s.toInt();
    if (v < 60) return '$v 秒';
    if (v < 3600) return '${v ~/ 60} 分钟';
    if (v < 86400) return '${(v / 3600).toStringAsFixed(1)} 小时';
    return '${(v / 86400).toStringAsFixed(1)} 天';
  }

  /// 最近使用文案：Unix 秒 → 本地时间点（沿 device_page _fmtLastAt 口径）
  String _fmtLastAt(BigInt secs) {
    final t = DateTime.fromMillisecondsSinceEpoch(secs.toInt() * 1000);
    String p2(int v) => v.toString().padLeft(2, '0');
    return '${p2(t.month)}-${p2(t.day)} ${p2(t.hour)}:${p2(t.minute)}';
  }

  // ================= 我的统计（出向用量，演示分支） =================

  /// demo 设备名反查 shortId（peers 表 name 匹配；查不到返回 null 仅显示别名）
  String? _demoSid(String name) {
    for (final p in peers) {
      if (p.name == name) return p.shortId;
    }
    return null;
  }

  Widget _mineBody() {
    // 各权限被用总次数（占比条数据源）
    final totals = [for (final s in outStats) s.users.fold(0, (a, u) => a + u.$2)];
    final maxN = totals.fold(0, (a, b) => a > b ? a : b);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 16),
      _kpis([('${kpiOut.opened}', '开通权限数'), ('${kpiOut.activePeers}', '使用中的设备'),
        ('${kpiOut.times}', '累计被用次数'), (kpiOut.bytes, '累计被用流量')]),
      const SizedBox(height: 14),
      _card('chart', '各权限使用次数占比（我开通出去的）', [
        AppTable(
          headers: const ['权限', '使用设备数', '总次数', '指标', '占比'],
          flexes: const [2, 1, 1, 2, 2],
          rows: [
            for (var i = 0; i < outStats.length; i++) [
              Text(outStats[i].proto, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              Text('${outStats[i].users.length}', style: const TextStyle(fontSize: 12)),
              Text('${totals[i]}', style: const TextStyle(fontSize: 12)),
              Text(outStats[i].metric, style: TextStyle(fontSize: 12, color: AppColors.dim)),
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
                // 设备列：别名(设备代码) + 复制图标（2026-12-03 二轮）
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(child: Text(_demoSid(u.$1) != null ? aliasSidLabel(u.$1, _demoSid(u.$1)!) : u.$1,
                      style: const TextStyle(fontSize: 12), maxLines: 1, overflow: TextOverflow.ellipsis)),
                  if (_demoSid(u.$1) != null) CopySidBtn(_demoSid(u.$1)!),
                ]),
                Text('${u.$2}', style: const TextStyle(fontSize: 12)),
                Text(u.$3, style: TextStyle(fontSize: 12, color: AppColors.dim)),
                Text(s.metric, style: TextStyle(fontSize: 12, color: AppColors.dim)),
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
      const SizedBox(height: 14),
      for (final g in useStats) ...[
        PanelCard(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              LineIcon('monitor', size: 16, color: AppColors.fg),
              const SizedBox(width: 8),
              // 设备卡头：别名(设备代码) + 复制图标（2026-12-03 二轮）
              Flexible(child: Text(_demoSid(g.peer) != null ? aliasSidLabel(g.peer, _demoSid(g.peer)!) : g.peer,
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis)),
              if (_demoSid(g.peer) != null) CopySidBtn(_demoSid(g.peer)!),
              const SizedBox(width: 8),
              Badge('${g.rows.length} 项权限'),
              const Spacer(),
              Text('我用 ${g.rows.fold(0, (a, r) => a + r.n)} 次',
                  style: TextStyle(fontSize: 11, color: AppColors.faint)),
            ]),
            const SizedBox(height: 12),
            AppTable(
              headers: const ['权限', '使用次数', '文件 / 流量', '最近使用', ''],
              flexes: const [2, 1, 2, 2, 1],
              rows: [
                for (final r in g.rows) [
                  Text(r.proto, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                  Text('${r.n}', style: const TextStyle(fontSize: 12)),
                  Text(r.files, style: TextStyle(fontSize: 12, color: AppColors.dim)),
                  Text(r.last, style: TextStyle(fontSize: 12, color: AppColors.dim)),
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
