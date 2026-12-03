import 'package:flutter/material.dart' hide Badge;

import '../data.dart';
import '../icons.dart';
import '../main.dart' show AppState;
import '../theme.dart';
import '../widgets.dart';
import 'cast_watch_window.dart';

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
              style: TextStyle(fontSize: 11, color: AppColors.faint, height: 1.6)),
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

  // ================= 批次④ AC-3：双树数据源与文案换算 =================
  // R4：UI 适配可得字段，取不到显示「未设置 / —」，不造数据。

  /// 源端树（Fabric → 基座双树映射为页面行形状；demoMode → 演示常量）
  List<Share> get _shareRows => state.demoMode
      ? myShares
      : [
          for (final s in state.shares)
            Share(
              proto: _protoName(s.proto), // 显示名（protoOptions 反查）
              protoName: s.proto, // 协议号 = 动作参数
              target: s.target,
              sttl: _fmtShareTtl(s.shareExpiresAt),
              spct: 0, // 共享剩余进度无运行态承载（pct 取 0，不造数据）
              children: [
                for (final c in s.children)
                  ShareChild(
                    peer: c.shortId, // 基座无设备友好名，展示设备代码
                    pid: c.peerId,
                    uttl: _fmtUsageTtl(c.usageTtl),
                    pct: 0, // 使用剩余倒计时为运行态，不暴露
                    used: c.used.toInt(),
                  ),
              ],
            ),
        ];

  /// 设备标题（2026-12-03 二轮）：别名(设备代码)。
  /// demo 数据 peer 字段直接为别名（原型口径），拼格式化 pid；
  /// 真实数据 peer 为 shortId，走 devLabelOf（别名优先，无别名回退代码）；
  /// pid 为空 = 分组虚拟子项（非设备），显示原样
  String _devTitle(String peer, String? pid) {
    if (pid == null || pid.isEmpty) return peer;
    return state.demoMode ? aliasSidLabel(peer, pid) : state.devLabelOf(pid, peer);
  }

  /// 消费端树（out 对端 + 本地记账；行 + desc 成对返回，两源 desc 口径不同）
  List<(Grant, String)> get _grantRows => state.demoMode
      ? [
          for (final g in myGrants)
            (
              g,
              'code ${formatSid(g.pid)} · ${peerBy(g.pid)?.platform ?? ''} · ${g.children.length} 项可用权限',
            ),
        ]
      : [
          for (final g in state.grants)
            (
              Grant(
                peer: g.shortId,
                pid: g.peerId,
                status: state.peers.any((p) => p.shortId == g.shortId) ? 'online' : 'offline',
                children: [
                  for (final c in g.children)
                    GrantChild(
                      proto: _protoName(c.proto),
                      uttl: '—', // 对端授权清单 v1 不可读，使用 TTL 无承载
                      pct: 0,
                      used: c.used.toInt(),
                      last: _fmtLastAt(c.lastAt),
                    ),
                ],
              ),
              'code ${g.shortId} · ${g.grant ?? '未登记授权'} · ${g.children.length} 项可用权限（本地记账）',
            ),
        ];

  /// 共享到期文案：null = 不过期；值 = 本地到期时间点（登记时固化的 Unix 秒）
  String _fmtShareTtl(BigInt? at) {
    if (at == null) return '不过期';
    final t = DateTime.fromMillisecondsSinceEpoch(at.toInt() * 1000);
    String p2(int v) => v.toString().padLeft(2, '0');
    return '${p2(t.month)}-${p2(t.day)} ${p2(t.hour)}:${p2(t.minute)} 到期';
  }

  /// 使用有效期文案：null = 未设置；值 = TTL 秒数换算（自首用起）
  String _fmtUsageTtl(BigInt? secs) {
    if (secs == null) return '未设置';
    final s = secs.toInt();
    return s >= 3600 ? '${s ~/ 3600} 小时 · 自首用起' : '${s ~/ 60} 分钟 · 自首用起';
  }

  /// 最近使用文案：Unix 秒 → 本地时间点（仅本地记账事实）
  String _fmtLastAt(BigInt secs) {
    final t = DateTime.fromMillisecondsSinceEpoch(secs.toInt() * 1000);
    String p2(int v) => v.toString().padLeft(2, '0');
    return '${p2(t.month)}-${p2(t.day)} ${p2(t.hour)}:${p2(t.minute)}';
  }

  /// 协议显示名：protoOptions 反查首个命中（同 code 多名取目录首个，查不到显示协议号本身）
  String _protoName(String code) {
    for (final (name, c) in protoOptions) {
      if (c == code) return name;
    }
    return code;
  }

  /// 对话框双 TTL 选项 → 秒（0 = 不过期不设置）
  static const _uttlSecs = {'未设置（不过期）': 0, '30 分钟': 1800, '2 小时': 7200, '8 小时': 28800, '24 小时': 86400};
  static const _sttlSecs = {'未设置（不过期）': 0, '24 小时': 86400, '7 天': 604800, '30 天': 2592000};

  /// 批次④：Fabric 动作统一执行（基座 API → 双树重拉 → toast；失败不崩页）
  Future<void> _run(BuildContext context, Future<void> Function() act, String okMsg) async {
    try {
      await act();
      await state.refreshDeviceTree();
      if (context.mounted) showAppToast(context, okMsg);
    } catch (e) {
      if (context.mounted) showAppToast(context, '操作失败：${'$e'.split('\n').first}');
    }
  }

  /// 续期（一级行 = 通配整组重置；demoMode 沿用演示行为）
  void _renewShare(BuildContext context, Share s) {
    if (state.demoMode) {
      showAppToast(context, '续期成功：使用有效期墙钟已重置');
      return;
    }
    _run(context, () => state.repo.allowRenew('*', s.protoName, s.target), '续期成功：同组全部对端墙钟已重置');
  }

  /// 续期（二级行 = 指定对端）
  void _renewChild(BuildContext context, Share s, ShareChild c) {
    if (state.demoMode) {
      showAppToast(context, '续期成功：墙钟重置（${c.peer}）');
      return;
    }
    _run(context, () => state.repo.allowRenew(c.pid!, s.protoName, s.target), '续期成功：墙钟已重置（${c.peer}）');
  }

  /// 观看对端屏幕（批次③ AC-4，设备页消费端 cast 行入口）：castWatch → 渲染窗。
  /// g.peer = 对端设备代码（Fabric 分支 Grant 构造口径）；照 transfer_page._watchPeer 模式
  Future<void> _watchScreen(BuildContext context, Grant g) async {
    try {
      await state.repo.castWatch(g.peer);
    } catch (e) {
      if (context.mounted) showAppToast(context, '观看失败：$e');
      return;
    }
    if (!context.mounted) return;
    await showAppDialog<void>(context, builder: (_) => CastWatchWindow(state: state, shortId: g.peer));
  }

  // ================= 我的设备（源端树） =================
  Widget _buildTreeMine(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(color: AppColors.panel, borderRadius: BorderRadius.circular(14), boxShadow: shadow),
      child: Column(children: [
        if (_shareRows.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 18),
            child: EmptyHint('尚无开放权限',
                sub: '点击右上角「添加权限」开放本机协议能力\n（Gate 默认拒绝未登记请求）'),
          ),
        for (final s in _shareRows) ...[
          _lvl1(
            context,
            icon: protoIcon(s.proto),
            iconKind: 'accent',
            title: '${s.proto} → ${s.children.length} 台设备',
            desc: 'code ${s.protoName} · target ${s.target} · 共享 ${s.sttl}',
            count: s.children.fold(0, (a, c) => a + c.used),
            countLabel: '被用次数',
            // 展开键 = 协议号×target 组合（同协议多 target 不撞键）
            open: state.openShares.contains('${s.protoName}|${s.target}'),
            onToggle: () { _toggleShare('${s.protoName}|${s.target}'); },
            ops: [
              ActButton('续期', onTap: () => _renewShare(context, s)),
              ActButton('回收', kind: 'danger', onTap: () => _revokeShare(context, s)),
            ],
          ),
          if (state.openShares.contains('${s.protoName}|${s.target}'))
            for (final c in s.children) ...[
              _lvl2(
                context,
                icon: 'monitor',
                iconKind: 'grey',
                // 别名(设备代码) + 复制图标（2026-12-03 二轮）
                title: _devTitle(c.peer, c.pid),
                copySid: c.pid,
                desc: '使用 ${c.uttl} · 被用 ${c.used} 次',
                pct: c.pct,
                ops: [
                  ActButton('续期', onTap: () => _renewChild(context, s, c)),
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
        if (_grantRows.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: state.demoMode
                ? const EmptyHint('—')
                : const EmptyHint('尚无连接的设备',
                    sub: '在首页凭对端设备代码连接后\n此处展示其开放的权限树'),
          ),
        for (final (g, desc) in _grantRows) ...[
          _lvl1(
            context,
            icon: 'monitor',
            iconKind: 'grey',
            // 别名(设备代码) + 复制图标（2026-12-03 二轮）
            title: _devTitle(g.peer, g.pid),
            copySid: g.pid,
            desc: desc,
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
                ops: [
                  // 批次③：cast 协议行接真（Fabric 观看该对端屏幕）；demoMode 与
                  // 其余 proto 保持占位（会话窗口属后续切片，决议 5 不造入口）
                  if (c.proto == _protoName('/peercap/cast/1.0.0') && !state.demoMode)
                    ActButton('观看屏幕', kind: 'blue', onTap: () => _watchScreen(context, g))
                  else
                    ActButton('使用', kind: 'blue', onTap: () => showAppToast(context, '使用 ${c.proto} —— 会话窗口属后续切片')),
                ],
              ),
            ],
        ],
      ]),
    );
  }

  /// 一级行（panel2 圆角容器）：图标 + 名称/描述 + 计数 + 操作；
  /// copySid 非空时标题后缀设备代码复制图标（2026-12-03 二轮）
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
    String? copySid,
  }) {
    return GestureDetector(
      // 整行点击展开/收起（2026-12-03 UI 优化：原仅 chev 图标可点，操作区窄难点准）
      onTap: onToggle,
      child: MouseRegion(
        cursor: onToggle == null ? MouseCursor.defer : SystemMouseCursors.click,
        child: Container(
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
                  child: LineIcon('chev', size: 15, color: AppColors.faint),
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
                  if (copySid != null) CopySidBtn(copySid),
                  if (badge != null) ...[const SizedBox(width: 8), Badge(badge.$1, kind: badge.$2)],
                ]),
                const SizedBox(height: 3),
                Text(desc, style: TextStyle(fontSize: 11, color: AppColors.dim), maxLines: 1, overflow: TextOverflow.ellipsis),
              ]),
            ),
            const SizedBox(width: 10),
            SizedBox(
              width: 62,
              child: Column(children: [
                Text('$count', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                Text(countLabel, style: TextStyle(fontSize: 9, color: AppColors.faint)),
              ]),
            ),
            // 按钮与计数块间距加大 + 按钮之间 8px 间隔（2026-12-03 布局优化）
            const SizedBox(width: 12),
            Row(children: [
              for (var i = 0; i < ops.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                ops[i],
              ],
            ]),
          ]),
        ),
      ),
    );
  }

  /// 二级行（缩进子项）：含使用进度条（>60% 转警告色）；
  /// copySid 非空时标题后缀设备代码复制图标（2026-12-03 二轮）
  Widget _lvl2(
    BuildContext context, {
    required String icon,
    required String iconKind,
    required String title,
    required String desc,
    required int pct,
    required List<Widget> ops,
    String? copySid,
  }) {
    return Container(
      margin: const EdgeInsets.only(left: 44, top: 2, bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Row(children: [
        _iconBox(icon, iconKind, 32),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(child: Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600), maxLines: 1, overflow: TextOverflow.ellipsis)),
              if (copySid != null) CopySidBtn(copySid),
            ]),
            const SizedBox(height: 2),
            Text(desc, style: TextStyle(fontSize: 11, color: AppColors.dim)),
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

  /// 回收（一级行 = 通配整组下线；demoMode 沿用演示常量内存行为）
  void _revokeShare(BuildContext context, Share s) {
    if (state.demoMode) {
      myShares.remove(s);
      state.commit();
      showAppToast(context, '已回收 ${s.proto}（条目下线 + 断开在建会话）');
      return;
    }
    _run(context, () => state.repo.allowRevoke('*', s.protoName, s.target), '已回收 ${s.proto}（整组下线 + 断开在建会话）');
  }

  /// 回收（二级行 = 指定对端条目下线）
  void _revokeChild(BuildContext context, Share s, ShareChild c) {
    if (state.demoMode) {
      final i = myShares.indexOf(s);
      myShares[i] = Share(
        proto: s.proto, protoName: s.protoName, target: s.target, sttl: s.sttl, spct: s.spct,
        children: s.children.where((x) => x != c).toList(),
      );
      state.commit();
      showAppToast(context, '已回收对 ${c.peer} 的使用授权');
      return;
    }
    _run(context, () => state.repo.allowRevoke(c.pid!, s.protoName, s.target), '已回收对 ${c.peer} 的使用授权');
  }

  /// 开放权限对话框（移植原型 dlg）：授权对象 / 协议 / target / 双有效期
  Future<void> _openGrant(BuildContext context) async {
    // 批次④：授权对象 Fabric → 快照对端（value=完整 PeerId，Gate 匹配口径；v1 无分组，
    // 分组共享属批次⑤）；demoMode → 演示常量 + 分组
    final demo = state.demoMode;
    final targets = demo
        ? [
            for (final p in peers) (p.shortId, p.name),
            for (final g in groups) ('g:${g.id}', '分组 · ${g.name}'),
          ]
        : [for (final p in state.peers) (p.peerId, p.shortId)];
    if (targets.isEmpty) {
      showAppToast(context, demo ? '演示数据异常' : '暂无已发现对端，先在首页连接设备');
      return;
    }
    String peer = targets.first.$1;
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
            items: [for (final t in targets) (t.$1, t.$2)],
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
              if (targetCtl.text.trim().isEmpty) {
                showAppToast(ctx, '请填写资源目标 target');
                return;
              }
              Navigator.pop(ctx, (peer, protoOptions[protoIdx].$1, protoOptions[protoIdx].$2, uttl, sttl));
            },
          ),
        ]),
      ),
    );
    if (res == null) return;
    if (!context.mounted) return; // 跨 async gap：对话框关闭后页面可能已卸载
    final (peerId, protoName, protoCode, u, s) = res;
    if (demo) {
      // 原型行为：演示常量内存插入（分组虚拟子项）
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
      return;
    }
    final target = targetCtl.text.trim();
    state.dtab = 0;
    state.commit();
    await _run(
      context,
      () => state.repo.allowAdd(peerId, protoCode, target, _uttlSecs[u]!, _sttlSecs[s]!),
      '已开放 $protoName → $target（Gate 白名单已登记）',
    );
  }
}
