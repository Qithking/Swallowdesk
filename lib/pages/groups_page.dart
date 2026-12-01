import 'package:flutter/material.dart' hide Badge;

import '../data.dart';
import '../icons.dart';
import '../main.dart' show AppState;
import '../theme.dart';
import '../widgets.dart';

/// 分组页：双子页签（虚拟云端分组 G：组 id 入组 · 创建者即管理员）
/// 我的分组 = 我创建（邀请/管理）；连接分组 = 我加入（我共享的权限打标签，可退出）
class GroupsPage extends StatelessWidget {
  final AppState state;
  const GroupsPage({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final mine = state.gtab == 0;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const PageHeader('分组', sub: '虚拟云端分组 G：组 id = G 节点 PeerId（ShortId 形态）· 组口令入组 · 流量点对点直达不经 G 中转 · 创建者即管理员'),
        const SizedBox(height: 14),
        PageTabs(tabs: const ['我的分组', '连接分组'], current: state.gtab,
            onChanged: (i) { state.gtab = i; state.commit(); }),
        const SizedBox(height: 4),
        for (final g in groups.where((g) => g.isOwner == mine)) ...[
          _gcard(context, g, mine: mine),
          const SizedBox(height: 14),
        ],
        const SizedBox(height: 6),
        // 页脚主行动：我创建 → 创建分组；我加入 → 凭 id 入组
        mine
            ? PrimaryBtn('创建分组', icon: 'users',
                onTap: () => showAppToast(context, '创建分组：生成组 id（G 节点 PeerId）+ 随机组口令（原型演示）'))
            : GhostBtn('凭 id 入组', icon: 'key',
                onTap: () => showAppToast(context, '凭组 id + 组口令入组（原型演示）')),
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
          const LineIcon('users', size: 16, color: AppColors.fg),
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
        child: Text(t, style: const TextStyle(fontSize: 11, color: AppColors.faint)),
      );

  /// 成员 chip：在线状态点 + 名称（"我"用 accent 高亮样式）
  Widget _chip(String m) {
    final isMe = m == Me.name;
    var online = isMe;
    if (!online) {
      for (final p in peers) {
        if (p.name == m) { online = p.online; break; }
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
        Text(isMe ? '$m（我）' : m, style: TextStyle(
          fontSize: 11,
          fontWeight: isMe ? FontWeight.w600 : FontWeight.w400,
          color: isMe ? AppColors.accent : AppColors.dim,
        )),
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
        Text(pp.proto, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.fg)),
        const SizedBox(width: 5),
        Text('来自 ${pp.from}', style: const TextStyle(fontSize: 10, color: AppColors.dim)),
        if (mineTag) ...[
          const SizedBox(width: 6),
          const Badge('我共享的', kind: 'relay'),
        ],
      ]),
    );
  }
}
