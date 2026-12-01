import 'package:flutter/material.dart' hide Badge;

import '../data.dart';
import '../icons.dart';
import '../main.dart' show AppState;
import '../theme.dart';
import '../widgets.dart';

/// 设备页：双子页签
/// 我的设备（源端）：树 = 我开通的权限 → 被连接设备（操作：添加/续期/回收）
/// 连接设备（消费端）：树 = 已连接设备 → 对端授权我的权限（操作：会话/使用）
class DevicePage extends StatelessWidget {
  final AppState state;
  const DevicePage({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final mine = state.dtab == 0;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const PageHeader('设备', sub: '本机作为源端 / 消费端的双视角权限视图 · 局域网发现默认关'),
        const SizedBox(height: 14),
        PageTabs(tabs: const ['我的设备', '连接设备'], current: state.dtab, onChanged: (i) { state.dtab = i; state.commit(); }),
        const SizedBox(height: 4),
        if (mine) ...[
          const SizedBox(height: 16),
          SectionHeader('我开通的权限（树：权限 → 连接设备）',
              note: '使用有效期 × 共享有效期 双倒计时 · 续期 = 重置墙钟起点',
              trailing: [PrimaryBtn('添加权限', icon: 'plus', onTap: () => _openGrant(context))]),
          const SizedBox(height: 8),
          _buildTreeMine(context),
          const SizedBox(height: 10),
          Text('回收 = 条目下线 + 断开在建会话 · 到点硬断（使用有效期）· 条目自动回收（共享有效期）',
              style: const TextStyle(fontSize: 11, color: AppColors.faint, height: 1.6)),
        ] else ...[
          const SizedBox(height: 16),
          SectionHeader('我连接的设备（树：设备 → 使用权限）',
              note: '使用中权限有倒计时，到点硬断',
              trailing: [GhostBtn('重新发现', icon: 'antenna', onTap: () => showAppToast(context, '发现服务默认关闭，可用基座 CLI 登记点查询'))]),
          const SizedBox(height: 8),
          _buildTreeGrants(context),
        ],
      ]),
    );
  }

  // ================= 我的设备（源端树） =================
  Widget _buildTreeMine(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(color: AppColors.panel, borderRadius: BorderRadius.circular(14), boxShadow: shadow),
      child: Column(children: [
        if (myShares.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 30),
            child: Text('尚无开放权限 —— 点击右上角"添加权限"（Gate 默认拒绝未登记请求）',
                style: const TextStyle(fontSize: 12, color: AppColors.faint)),
          ),
        for (final s in myShares) ...[
          _lvl1(
            context,
            icon: protoIcon(s.proto),
            iconKind: 'accent',
            title: '${s.proto} → ${s.children.length} 台设备',
            desc: 'code ${s.protoName} · target ${s.target} · 共享 ${s.sttl}',
            count: s.children.fold(0, (a, c) => a + c.used),
            countLabel: '被用次数',
            open: state.openShares.contains(s.proto),
            onToggle: () { _toggleShare(s.proto); },
            ops: [
              ActButton('续期', onTap: () => showAppToast(context, '续期成功：使用有效期墙钟已重置')),
              ActButton('回收', kind: 'danger', onTap: () => _revokeShare(context, s)),
            ],
          ),
          if (state.openShares.contains(s.proto))
            for (final c in s.children) ...[
              _lvl2(
                context,
                icon: 'monitor',
                iconKind: 'grey',
                title: c.peer,
                desc: '使用 ${c.uttl} · 被用 ${c.used} 次',
                pct: c.pct,
                ops: [
                  ActButton('续期', onTap: () => showAppToast(context, '续期成功：墙钟重置（${c.peer}）')),
                  ActButton('回收', kind: 'danger', onTap: () => _revokeChild(context, s, c)),
                ],
              ),
            ],
        ],
      ]),
    );
  }

  // ================= 连接设备（消费端树） =================
  Widget _buildTreeGrants(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(color: AppColors.panel, borderRadius: BorderRadius.circular(14), boxShadow: shadow),
      child: Column(children: [
        for (final g in myGrants) ...[
          _lvl1(
            context,
            icon: 'monitor',
            iconKind: 'grey',
            title: g.peer,
            desc: 'code ${formatSid(g.pid)} · ${peerBy(g.pid)?.platform ?? ''} · ${g.children.length} 项可用权限',
            count: g.children.fold(0, (a, c) => a + c.used),
            countLabel: '我的次数',
            badge: (g.status == 'online' ? '在线' : '离线', g.status == 'online' ? 'ok' : 'offb'),
            open: state.openGrants.contains(g.pid),
            onToggle: () { _toggleGrant(g.pid); },
            ops: [
              if (g.status == 'online')
                ActButton('会话', kind: 'blue', onTap: () => showAppToast(context, '发起会话 —— 会话窗口属后续切片')),
            ],
          ),
          if (state.openGrants.contains(g.pid))
            for (final c in g.children) ...[
              _lvl2(
                context,
                icon: protoIcon(c.proto),
                iconKind: 'purple',
                title: c.proto,
                desc: '使用 ${c.uttl} · 我用 ${c.used} 次 · 最近 ${c.last}',
                pct: c.pct,
                ops: [ActButton('使用', kind: 'blue', onTap: () => showAppToast(context, '使用 ${c.proto} —— 会话窗口属后续切片'))],
              ),
            ],
        ],
      ]),
    );
  }

  /// 一级行（panel2 圆角容器）：图标 + 名称/描述 + 计数 + 操作
  Widget _lvl1(
    BuildContext context, {
    required String icon,
    required String iconKind,
    required String title,
    required String desc,
    required int count,
    required String countLabel,
    bool open = false,
    VoidCallback? onToggle,
    List<Widget> ops = const [],
    (String, String)? badge,
  }) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: AppColors.panel2, borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: onToggle,
            child: AnimatedRotation(
              turns: open ? .25 : 0,
              duration: const Duration(milliseconds: 120),
              child: const LineIcon('chev', size: 15, color: AppColors.faint),
            ),
          ),
        ),
        const SizedBox(width: 10),
        _iconBox(icon, iconKind, 36),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(child: Text(title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis)),
              if (badge != null) ...[const SizedBox(width: 8), Badge(badge.$1, kind: badge.$2)],
            ]),
            const SizedBox(height: 3),
            Text(desc, style: const TextStyle(fontSize: 11, color: AppColors.dim), maxLines: 1, overflow: TextOverflow.ellipsis),
          ]),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 62,
          child: Column(children: [
            Text('$count', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            Text(countLabel, style: const TextStyle(fontSize: 9, color: AppColors.faint)),
          ]),
        ),
        const SizedBox(width: 8),
        Row(children: ops),
      ]),
    );
  }

  /// 二级行（缩进子项）：含使用进度条（>60% 转警告色）
  Widget _lvl2(
    BuildContext context, {
    required String icon,
    required String iconKind,
    required String title,
    required String desc,
    required int pct,
    required List<Widget> ops,
  }) {
    return Container(
      margin: const EdgeInsets.only(left: 44, top: 2, bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Row(children: [
        _iconBox(icon, iconKind, 32),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text(desc, style: const TextStyle(fontSize: 11, color: AppColors.dim)),
          ]),
        ),
        MiniBar(pct, warn: pct > 60),
        const SizedBox(width: 12),
        Row(children: ops),
      ]),
    );
  }

  Widget _iconBox(String icon, String kind, double size) {
    final (bg, fg) = switch (kind) {
      'accent' => (AppColors.accentBg, AppColors.accent),
      'purple' => (onColor(AppColors.purple, .10), AppColors.purple),
      _ => (AppColors.panel, AppColors.dim),
    };
    return Container(
      width: size, height: size,
      decoration: BoxDecoration(color: bg, border: kind == 'grey' ? Border.all(color: AppColors.line) : null, borderRadius: BorderRadius.circular(10)),
      child: Center(child: LineIcon(icon, size: size * .5, color: fg)),
    );
  }

  void _toggleShare(String key) { state.openShares.contains(key) ? state.openShares.remove(key) : state.openShares.add(key); state.commit(); }
  void _toggleGrant(String key) { state.openGrants.contains(key) ? state.openGrants.remove(key) : state.openGrants.add(key); state.commit(); }

  void _revokeShare(BuildContext context, Share s) {
    myShares.remove(s);
    state.commit();
    showAppToast(context, '已回收 ${s.proto}（条目下线 + 断开在建会话）');
  }

  void _revokeChild(BuildContext context, Share s, ShareChild c) {
    final i = myShares.indexOf(s);
    myShares[i] = Share(
      proto: s.proto, protoName: s.protoName, target: s.target, sttl: s.sttl, spct: s.spct,
      children: s.children.where((x) => x != c).toList(),
    );
    state.commit();
    showAppToast(context, '已回收对 ${c.peer} 的使用授权');
  }

  /// 开放权限对话框（移植原型 dlg）：授权对象 / 协议 / target / 双有效期
  Future<void> _openGrant(BuildContext context) async {
    String peer = peers.first.shortId;
    int protoIdx = 0;
    final targetCtl = TextEditingController(text: '本机屏幕');
    String uttl = '未设置（不过期）';
    String sttl = '未设置（不过期）';
    final res = await showAppDialog<(String, String, String, String, String)>(
      context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const DlgHead('开放权限',
              desc: '经 Gate 白名单准入 · 默认拒绝：未登记的一切共享请求均被拒',
              deny: '双有效期口径：使用有效期限定"该对端可使用多久"（到点断开在建会话）；共享有效期限定"条目多久后自动回收"。不设置 = 不过期。'),
          DlgField('授权对象（设备或分组）', AppSelect<String>(
            value: peer,
            items: [
              for (final p in peers) (p.shortId, p.name),
              for (final g in groups) ('g:${g.id}', '分组 · ${g.name}'),
            ],
            onChanged: (v) => setD(() => peer = v!),
          )),
          DlgField('协议（proto）', AppSelect<int>(
            value: protoIdx,
            items: [for (var i = 0; i < protoOptions.length; i++) (i, '${protoOptions[i].$1} ${protoOptions[i].$2}')],
            onChanged: (v) => setD(() => protoIdx = v!),
          )),
          DlgField('资源目标 target（单星通配）', DlgInput(targetCtl, hint: '如 127.0.0.1:22 或 本机屏幕')),
          Row(children: [
            Expanded(child: DlgField('使用有效期（限该对端）', AppSelect<String>(
              value: uttl,
              items: const [('未设置（不过期）', '未设置（不过期）'), ('30 分钟', '30 分钟'), ('2 小时', '2 小时'), ('8 小时', '8 小时'), ('24 小时', '24 小时')],
              onChanged: (v) => setD(() => uttl = v!),
            ))),
            const SizedBox(width: 10),
            Expanded(child: DlgField('共享有效期（条目级）', AppSelect<String>(
              value: sttl,
              items: const [('未设置（不过期）', '未设置（不过期）'), ('24 小时', '24 小时'), ('7 天', '7 天'), ('30 天', '30 天')],
              onChanged: (v) => setD(() => sttl = v!),
            ))),
          ]),
          DlgActs(
            onCancel: () => Navigator.pop(ctx),
            okLabel: '确认开放',
            onOk: () {
              if (targetCtl.text.trim().isEmpty) return showAppToast(ctx, '请填写资源目标 target');
              Navigator.pop(ctx, (peer, protoOptions[protoIdx].$1, protoOptions[protoIdx].$2, uttl, sttl));
            },
          ),
        ]),
      ),
    );
    if (res == null) return;
    final (peerId, protoName, protoCode, u, s) = res;
    final isGroup = peerId.startsWith('g:');
    final target = isGroup ? '分组 · ${groups.where((g) => 'g:${g.id}' == peerId).first.name}（分组共享）' : targetCtl.text;
    myShares.insert(0, Share(
      proto: protoName, protoName: protoCode, target: target,
      sttl: s == '未设置（不过期）' ? '不过期' : '$s · 刚生效', spct: 0,
      children: [ShareChild(peer: isGroup ? '分组 · ${groups.where((g) => 'g:${g.id}' == peerId).first.name} · 刚入组' : peerBy(peerId)!.name, pid: isGroup ? null : peerId, uttl: u, pct: 0, used: 0)],
    ));
    state.dtab = 0;
    state.commit();
    showAppToast(context, '已开放 $protoName → $target（Gate 白名单已登记）');
  }
}
