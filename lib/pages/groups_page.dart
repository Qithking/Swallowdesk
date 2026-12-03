import 'package:flutter/material.dart' hide Badge;

import '../data.dart';
import '../icons.dart';
import '../main.dart' show AppState;
import '../repository.dart' show GroupEntryView, GroupMemberView, GroupView;
import '../theme.dart';
import '../widgets.dart';

/// 分组页：双子页签（虚拟云端分组 G：组 id 入组 · 创建者即管理员）
/// 我的分组 = 我创建（邀请/管理）；连接分组 = 我加入（我共享的权限打标签，可退出）
/// 批次⑤：基座模式走真实组域视图（R4：组名基座无承载 → 展示组 id；成员/条目无名字
/// → 短 id；我共享的 = owner == 本端 peerId；G 离线 → 快照不可达标注，不造数据）
class GroupsPage extends StatelessWidget {
  final AppState state;
  const GroupsPage({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final mine = state.gtab == 0;
    if (state.demoMode) return _demoBody(context, mine);
    return _realBody(context, mine);
  }

  // ================= 原型分支（demoMode：沿用演示常量，行为不变） =================

  Widget _demoBody(BuildContext context, bool mine) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const PageHeader('分组', sub: '虚拟云端分组 G：组 id = G 节点 PeerId（ShortId 形态）· 组口令入组 · 流量点对点直达不经 G 中转 · 创建者即管理员'),
        const SizedBox(height: 14),
        // 2026-12-03 UI：主行动按钮移至页签右侧，随页签切换显示（我的分组→创建分组 / 连接分组→加入分组）
        Row(children: [
          PageTabs(tabs: const ['我的分组', '连接分组'], current: state.gtab,
              onChanged: (i) { state.gtab = i; state.commit(); }),
          const Spacer(),
          if (mine)
            PrimaryBtn('创建分组', icon: 'users',
                onTap: () => showAppToast(context, '创建分组：生成组 id（G 节点 PeerId）+ 随机组口令（原型演示）'))
          else
            GhostBtn('加入分组', icon: 'key',
                onTap: () => showAppToast(context, '凭组 id + 组口令入组（原型演示）')),
        ]),
        // tab 与分组列表间距对齐设备/统计页节奏（16，2026-12-03 UI 统一）
        const SizedBox(height: 16),
        for (final g in groups.where((g) => g.isOwner == mine)) ...[
          _gcard(context, g, mine: mine),
          const SizedBox(height: 14),
        ],
      ]),
    );
  }

  /// 分组卡（gcard：卡头 / 接入设备 chips / 共享的权限 pills）
  Widget _gcard(BuildContext context, Group g, {required bool mine}) {
    return PanelCard(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // 卡头：users 图标 + 名称 + 身份徽章 + 成员数 + 组 id + 操作
        Row(children: [
          LineIcon('users', size: 16, color: AppColors.fg),
          const SizedBox(width: 8),
          Flexible(child: Text(g.name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
              maxLines: 1, overflow: TextOverflow.ellipsis)),
          const SizedBox(width: 8),
          Badge(g.isOwner ? '我创建 · 管理员' : '成员', kind: g.isOwner ? 'relay' : 'purple'),
          const SizedBox(width: 6),
          Badge('${g.members.length} 成员'),
          const Spacer(),
          Flexible(child: Text('组 id（G 节点 ShortId）${formatSid(g.id)}',
              style: mono(10, color: AppColors.faint), maxLines: 1, overflow: TextOverflow.ellipsis)),
          // 组 id 即 G 节点设备代码，提供复制入口（demo 沿用同交互）
          CopySidBtn(g.id),
          const SizedBox(width: 8),
          if (mine)
            ActButton('邀请成员', kind: 'blue', icon: 'plus',
                onTap: () => showAppToast(context, '邀请成员：分享组 id + 组口令（原型演示）'))
          else
            ActButton('退出分组', kind: 'danger',
                onTap: () => showAppToast(context, '退出分组：本机条目整批回收（原型演示）')),
          if (mine) ...[
            const SizedBox(width: 6),
            ActButton('管理', onTap: () => showAppToast(context, '管理分组：登记权限 / 移除成员（原型演示）')),
          ],
        ]),
        // 接入设备 chips（"我"高亮；在线绿点 / 离线灰点）
        _gsec('接入设备（${g.members.length}）'),
        Wrap(spacing: 6, runSpacing: 6, children: [for (final m in g.members) _chip(m)]),
        // 共享的权限池 pills（连接分组中"我共享的"打 relay 标签）
        _gsec('共享的权限（${g.perms.length}）'),
        Wrap(spacing: 8, runSpacing: 6, children: [for (final pp in g.perms) _perm(pp, mine: mine, g: g)]),
      ]),
    );
  }

  Widget _gsec(String t) => Padding(
        padding: const EdgeInsets.only(top: 10, bottom: 6),
        child: Text(t, style: TextStyle(fontSize: 11, color: AppColors.faint)),
      );

  /// 成员 chip：在线状态点 + 别名(设备代码) + 复制图标（2026-12-03 二轮；
  /// demo 数据 peers 表按 name 反查 shortId，查不到时仅显示别名）
  Widget _chip(String m) {
    final isMe = m == Me.name;
    var online = isMe;
    String? sid;
    if (!online) {
      for (final p in peers) {
        if (p.name == m) {
          online = p.online;
          sid = p.shortId;
          break;
        }
      }
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: isMe ? AppColors.accentBg : AppColors.panel2,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: isMe ? onColor(AppColors.accent, .30) : AppColors.line),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 6, height: 6,
            decoration: BoxDecoration(shape: BoxShape.circle, color: online ? AppColors.ok : AppColors.offDot)),
        const SizedBox(width: 6),
        Text(isMe ? '$m（我）' : (sid != null ? aliasSidLabel(m, sid) : m), style: TextStyle(
          fontSize: 11,
          fontWeight: isMe ? FontWeight.w600 : FontWeight.w400,
          color: isMe ? AppColors.accent : AppColors.dim,
        )),
        if (sid != null) CopySidBtn(sid),
      ]),
    );
  }

  /// 权限 pill：协议图标 + 协议名 + 来自谁（连接分组中我共享进组的加"我共享的"徽章）
  Widget _perm(GroupPerm pp, {required bool mine, required Group g}) {
    final mineTag = !mine && g.minePerms.contains(pp.proto);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(color: AppColors.panel2, borderRadius: BorderRadius.circular(7),
          border: Border.all(color: AppColors.line)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        LineIcon(protoIcon(pp.proto), size: 13, color: AppColors.dim),
        const SizedBox(width: 5),
        Text(pp.proto, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.fg)),
        const SizedBox(width: 5),
        Text('来自 ${pp.from}', style: TextStyle(fontSize: 10, color: AppColors.dim)),
        if (mineTag) ...[
          const SizedBox(width: 6),
          const Badge('我共享的', kind: 'relay'),
        ],
      ]),
    );
  }

  // ================= 真实分支（基座模式：组域视图 + 组口令动作） =================

  Widget _realBody(BuildContext context, bool mine) {
    final my = state.myGroup;
    final joined = state.joinedGroups;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const PageHeader('分组', sub: '虚拟云端分组 G：组 id = G 节点 PeerId（ShortId 形态）· 组口令入组 · 流量点对点直达不经 G 中转 · 创建者即管理员'),
        const SizedBox(height: 14),
        // 2026-12-03 UI：主行动按钮移至页签右侧，随页签切换显示（同 demo 分支口径）
        Row(children: [
          PageTabs(tabs: const ['我的分组', '连接分组'], current: state.gtab,
              onChanged: (i) { state.gtab = i; state.commit(); }),
          const Spacer(),
          if (mine)
            PrimaryBtn('创建分组', icon: 'users', onTap: () => _createGroup(context))
          else
            GhostBtn('加入分组', icon: 'key', onTap: () => _joinDialog(context)),
        ]),
        // 同上：tab 与列表间距统一（2026-12-03）
        const SizedBox(height: 16),
        if (mine) ...[
          // 我的分组：未创建 → 空态；已创建 → G 面权威视图
          if (my == null)
            _emptyCard('尚未创建分组', '创建分组即本机承载 G 节点（管理员）· 组 id = 本机设备代码')
          else ...[
            _realCard(context, my, mine: true),
            const SizedBox(height: 14),
          ],
        ] else ...[
          if (joined.isEmpty)
            _emptyCard('尚未加入任何分组', '凭组 id + 组口令入组 · AUTH 通过即自动入组（4.7.3）')
          else ...[
            for (final e in joined.entries) ...[
              e.value == null
                  // G 离线：快照不可得，只展示组 id + 离线标注（R4 不造数据）
                  ? _offlineCard(e.key)
                  : _realCard(context, e.value!, mine: false),
              const SizedBox(height: 14),
            ],
          ],
        ],
      ]),
    );
  }

  /// 空态卡（未创建 / 未加入）
  Widget _emptyCard(String title, String desc) {
    return PanelCard(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 22),
      child: Center(child: Column(children: [
        LineIcon('users', size: 22, color: AppColors.offDot),
        const SizedBox(height: 10),
        Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.dim)),
        const SizedBox(height: 6),
        Text(desc, style: TextStyle(fontSize: 11, color: AppColors.faint)),
      ])),
    );
  }

  /// G 离线卡（快照不可得：仅组 id + 标注）
  Widget _offlineCard(String gid) {
    return PanelCard(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          LineIcon('users', size: 16, color: AppColors.faint),
          const SizedBox(width: 8),
          Text('分组 ${formatSid(gid)}', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
          const SizedBox(width: 8),
          Badge('G 离线', kind: 'warn'),
          const Spacer(),
          Text('快照不可达（成员/权限显示未设置）', style: TextStyle(fontSize: 10, color: AppColors.faint)),
        ]),
        const SizedBox(height: 8),
        Text('接入设备 未设置 · 共享的权限 未设置', style: TextStyle(fontSize: 11, color: AppColors.faint)),
      ]),
    );
  }

  /// 真实分组卡：卡头（组 id + 角色徽章 + 成员数 + 动作）/ 设备 chips / 权限 pills
  Widget _realCard(BuildContext context, GroupView g, {required bool mine}) {
    // owner 短 id 映射（成员表内反查；"来自 xxx"展示用，别名优先）
    String ownerShort(String owner) {
      for (final m in g.members) {
        if (m.peerId == owner) return state.devLabelOf(m.peerId, m.shortId);
      }
      return formatSid(owner);
    }

    return PanelCard(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          LineIcon('users', size: 16, color: AppColors.fg),
          const SizedBox(width: 8),
          Flexible(child: Text('分组 ${formatSid(g.id)}',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
              maxLines: 1, overflow: TextOverflow.ellipsis)),
          const SizedBox(width: 8),
          Badge(mine ? '我创建 · 管理员' : '成员', kind: mine ? 'relay' : 'purple'),
          const SizedBox(width: 6),
          Badge('${g.members.length} 成员'),
          const Spacer(),
          Flexible(child: Text('组 id（G 节点 ShortId）${formatSid(g.id)}',
              style: mono(10, color: AppColors.faint), maxLines: 1, overflow: TextOverflow.ellipsis)),
          // 组 id 即 G 节点设备代码，提供复制入口（2026-12-03 二轮）
          CopySidBtn(g.id),
          const SizedBox(width: 8),
          if (mine) ...[
            ActButton('邀请成员', kind: 'blue', icon: 'plus', onTap: () => _inviteDialog(context)),
            const SizedBox(width: 6),
            ActButton('管理', onTap: () => _manageDialog(context, g)),
          ] else
            ActButton('退出分组', kind: 'danger', onTap: () => _leaveDialog(context, g.id)),
        ]),
        // 接入设备 chips：短 id（无名字不造数据）· 在线态与 peers 快照比对
        _gsec('接入设备（${g.members.length}）'),
        Wrap(spacing: 6, runSpacing: 6, children: [for (final m in g.members) _chipReal(m, adminView: mine)]),
        // 共享的权限池 pills：proto + target + 来自 owner 短 id（我共享的打标签）
        _gsec('共享的权限（${g.entries.length}）'),
        Wrap(spacing: 8, runSpacing: 6, children: [
          for (final e in g.entries) _permReal(e, ownerShort: ownerShort(e.owner)),
        ]),
      ]),
    );
  }

  /// 真实成员 chip：短 id + 在线态点（管理员视角可点选移除 → 管理面板）
  Widget _chipReal(GroupMemberView m, {required bool adminView}) {
    final isMe = m.peerId == state.peerId;
    final online = isMe || state.peers.any((p) => p.peerId == m.peerId);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: isMe ? AppColors.accentBg : AppColors.panel2,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: isMe ? onColor(AppColors.accent, .30) : AppColors.line),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 6, height: 6,
            decoration: BoxDecoration(shape: BoxShape.circle, color: online ? AppColors.ok : AppColors.offDot)),
        const SizedBox(width: 6),
        Text(isMe ? '${state.devLabelOf(m.peerId, m.shortId)}（我）' : state.devLabelOf(m.peerId, m.shortId), style: TextStyle(
          fontSize: 11,
          fontWeight: isMe ? FontWeight.w600 : FontWeight.w400,
          color: isMe ? AppColors.accent : AppColors.dim,
        )),
        // 设备代码复制入口（2026-12-03 二轮）
        CopySidBtn(m.shortId),
        if (m.role == 'admin') ...[
          const SizedBox(width: 4),
          const Badge('管理员', kind: 'purple'),
        ],
      ]),
    );
  }

  /// 真实权限 pill：proto + target + 来自 owner；owner == 本端 → "我共享的"徽章
  Widget _permReal(GroupEntryView e, {required String ownerShort}) {
    final mineTag = e.owner == state.peerId;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(color: AppColors.panel2, borderRadius: BorderRadius.circular(7),
          border: Border.all(color: AppColors.line)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        LineIcon(protoIcon(e.proto), size: 13, color: AppColors.dim),
        const SizedBox(width: 5),
        Text(e.proto, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.fg)),
        const SizedBox(width: 5),
        Text('→ ${e.target}', style: TextStyle(fontSize: 10, color: AppColors.dim)),
        const SizedBox(width: 5),
        Text('来自 ${mineTag ? '我' : ownerShort}', style: TextStyle(fontSize: 10, color: AppColors.dim)),
        if (mineTag) ...[
          const SizedBox(width: 6),
          const Badge('我共享的', kind: 'relay'),
        ],
      ]),
    );
  }

  // ---- 动作：创建 / 邀请 / 入组 / 退出 / 管理（成功后重拉分组域） ----

  void _fail(BuildContext context, String what, Object e) =>
      showAppToast(context, '$what失败：$e');

  /// 创建分组 = 签发组口令（明文一次性）→ 缓存 + 弹邀请框
  Future<void> _createGroup(BuildContext context) async {
    try {
      final r = await state.repo.groupCreate();
      state.groupTokenPlain = r.plaintext;
      await state.refreshGroups();
      if (context.mounted) _inviteDialog(context);
    } catch (e) {
      if (context.mounted) _fail(context, '创建分组', e);
    }
  }

  /// 邀请成员：组 id + 组口令明文展示（明文仅签发/轮换响应可见；缺失提示轮换）
  Future<void> _inviteDialog(BuildContext context) async {
    final gid = state.myGroup?.id ?? state.shortId;
    final plain = state.groupTokenPlain;
    await showAppDialog<void>(context, builder: (ctx) => Column(mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start, children: [
      const DlgHead('邀请成员',
          desc: '将组 id + 组口令发给同网段设备，对方在"连接分组 → 凭 id 入组"完成入组',
          deny: '组口令明文仅在创建/轮换时展示一次，关闭后不可再取；泄露风险高时请立即轮换'),
      _kvRow('组 id', formatSid(gid), copy: gid),
      _kvRow('组口令', plain ?? '（明文不可再取，请轮换口令后重新邀请）'),
      const SizedBox(height: 6),
      DlgActs(
        onCancel: () => Navigator.pop(ctx),
        okLabel: '轮换口令',
        onOk: () async {
          Navigator.pop(ctx);
          try {
            final r = await state.repo.groupRotate();
            state.groupTokenPlain = r.plaintext;
            if (context.mounted) _inviteDialog(context); // 轮换后重新展示新明文
          } catch (e) {
            if (context.mounted) _fail(context, '轮换口令', e);
          }
        },
      ),
    ]));
  }

  /// 键值行（邀请/信息展示）
  /// 键值行（邀请/信息展示）；copy 非空时行尾加复制图标（组 id = 设备代码）
  Widget _kvRow(String k, String v, {String? copy}) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 56, child: Text(k, style: TextStyle(fontSize: 11, color: AppColors.faint))),
          Expanded(child: Text(v, style: mono(12.5, color: AppColors.fg))),
          if (copy != null) CopySidBtn(copy),
        ]),
      );

  /// 凭 id 入组：组 id + 组口令（addr 空 → 绑定层发现驱动，同网段 mDNS 命中即拨）
  Future<void> _joinDialog(BuildContext context) async {
    final gidCtl = TextEditingController();
    final tokCtl = TextEditingController();
    final res = await showAppDialog<(String, String)>(
      context,
      builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        const DlgHead('凭 id 入组',
            desc: '输入组管理员提供的组 id（设备代码）+ 组口令；G 节点须与本机同网段且在线',
            deny: 'AUTH 通过即自动入组（4.7.3）；组内流量点对点直达不经 G 中转'),
        DlgField('组 id（管理员设备代码）', DlgInput(gidCtl, hint: '16 位设备代码')),
        DlgField('组口令', DlgInput(tokCtl, hint: '管理员提供的组口令明文', obscure: true)),
        DlgActs(
          onCancel: () => Navigator.pop(ctx),
          okLabel: '入组',
          onOk: () {
            if (gidCtl.text.trim().isEmpty || tokCtl.text.trim().isEmpty) {
              showAppToast(ctx, '请填写组 id 与组口令');
              return;
            }
            Navigator.pop(ctx, (gidCtl.text.trim(), tokCtl.text.trim()));
          },
        ),
      ]),
    );
    if (res == null || !context.mounted) return;
    final (gid, token) = res;
    try {
      await state.repo.groupJoin(gid, '', token, 15);
      await state.refreshGroups();
      if (context.mounted) showAppToast(context, '已入组 ${formatSid(gid)}');
    } catch (e) {
      if (context.mounted) _fail(context, '入组', e);
    }
  }

  /// 退出分组：确认 → 成员面 leave（条目整批回收；重启不再恢复）
  Future<void> _leaveDialog(BuildContext context, String gid) async {
    final ok = await showAppDialog<bool>(
      context,
      builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        DlgHead('退出分组',
            desc: '退出 ${formatSid(gid)}：组内权限即刻失效，本机条目整批回收（G 侧成员表保留记录，管理员可移除）',
            deny: '管理员创建的组请在"我的分组"管理；此处仅退出加入的组'),
        DlgActs(
          onCancel: () => Navigator.pop(ctx),
          okLabel: '确认退出',
          onOk: () => Navigator.pop(ctx, true),
        ),
      ]),
    );
    if (ok != true || !context.mounted) return;
    try {
      await state.repo.groupLeave(gid);
      await state.refreshGroups();
      if (context.mounted) showAppToast(context, '已退出分组 ${formatSid(gid)}');
    } catch (e) {
      if (context.mounted) _fail(context, '退出分组', e);
    }
  }

  /// 管理面板：成员清单 + 移除（条目整批回收 + 断开其连接，4.7.4）
  Future<void> _manageDialog(BuildContext context, GroupView g) async {
    final victims = <String>{}; // 待移除短 id 集合
    await showAppDialog<void>(
      context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const DlgHead('管理分组',
              desc: '勾选要移除的成员（其组内权限条目整批回收，连接立即断开）',
              deny: '移除不可撤销：对方需凭新组口令重新入组'),
          for (final m in g.members)
            if (m.peerId != state.peerId)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(children: [
                  Container(width: 14, height: 14,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: AppColors.line2),
                        color: victims.contains(m.shortId) ? AppColors.accent : null,
                      ),
                      child: victims.contains(m.shortId)
                          ? const Icon(Icons.check, size: 11, color: Colors.white)
                          : null),
                  const SizedBox(width: 10),
                  // 成员设备：别名(设备代码) + 复制图标（2026-12-03 二轮）
                  Flexible(child: Text(state.devLabelOf(m.peerId, m.shortId), style: mono(12, color: AppColors.fg), maxLines: 1, overflow: TextOverflow.ellipsis)),
                  CopySidBtn(m.shortId),
                  const SizedBox(width: 8),
                  if (m.role == 'admin') const Badge('管理员', kind: 'purple'),
                  const Spacer(),
                  const SizedBox(width: 10),
                ]),
              ).gesture(() => setD(() => victims.contains(m.shortId)
                  ? victims.remove(m.shortId)
                  : victims.add(m.shortId))),
          DlgActs(
            onCancel: () => Navigator.pop(ctx),
            okLabel: '移除所选',
            onOk: () async {
              Navigator.pop(ctx);
              try {
                for (final s in victims) {
                  await state.repo.groupRemoveMember(g.id, s);
                }
                await state.refreshGroups();
                if (context.mounted) showAppToast(context, '已移除 ${victims.length} 名成员');
              } catch (e) {
                if (context.mounted) _fail(context, '移除成员', e);
              }
            },
          ),
        ]),
      ),
    );
  }
}

/// 点击手势扩展（管理面板勾选行）
extension _TapX on Widget {
  Widget gesture(VoidCallback onTap) => GestureDetector(onTap: onTap, child: this);
}
