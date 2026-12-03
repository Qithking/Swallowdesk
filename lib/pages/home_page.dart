import 'package:flutter/material.dart' hide Badge;
import 'package:flutter/services.dart';

import '../data.dart';
import '../icons.dart';
import '../main.dart' show AppState, RecentEntry;
import '../theme.dart';
import '../widgets.dart';

/// 首页：本机设备代码 + 连接其他设备合并卡（ToDesk 形态）+ 最近连接
class HomePage extends StatefulWidget {
  final AppState state;
  const HomePage({super.key, required this.state});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final idCtl = TextEditingController();
  final pwdCtl = TextEditingController();
  // 口令区 UI 状态（2026-12-03 UI）：0=临时口令 1=固定口令；showPwd=明文可见（默认掩码）
  int pwdKind = 0;
  bool showPwd = false;

  // 最近连接头像色板（shortId 首字节散列取色，视觉稳定）
  static const _avc = ['#5b8def', '#40c98a', '#e2a23f', '#a98cf2', '#e55c5c', '#7d5bd6'];

  // 页面方法内直接访问全局状态（字段在 widget.state）
  AppState get state => widget.state;

  @override
  void dispose() {
    idCtl.dispose();
    pwdCtl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _connCard(context),
        const SizedBox(height: 22),
        SectionHeader('最近连接', note: '凭对端口令 AUTH 准入 · 默认拒绝'),
        const SizedBox(height: 8),
        _recentList(context),
      ]),
    );
  }

  /// 合并卡（2026-12-03 UI：上下布局——上段本机设备代码+口令 / 下段连接他机）
  Widget _connCard(BuildContext context) {
    return Container(
      decoration: BoxDecoration(color: AppColors.panel, borderRadius: BorderRadius.circular(16), boxShadow: shadow),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _paneMe(context),
          Container(height: 1, color: AppColors.line),
          _paneConnect(context),
        ],
      ),
    );
  }

  Widget _paneHead(String icon, String title) {
    return Row(children: [
      LineIcon(icon, size: 17, color: AppColors.accent),
      const SizedBox(width: 8),
      Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.dim, letterSpacing: .3)),
    ]);
  }

  /// 上段：标题行（本机设备代码 +（别名）+ 别名设置/复制图标）/ 设备代码行 /
  /// 口令区（下拉切换+掩码显示+眼睛查看）/ 接受传入连接（2026-12-03 二轮）
  Widget _paneMe(BuildContext context) {
    final sid = formatSid(state.shortId);
    final alias = state.localAlias[state.shortId];
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 18, 22, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // 标题行：别名与别名设置/复制图标放在“本机设备代码”标题之后
        // （2026-12-03 二轮：别名从设备代码行移出；未设置时灰字占位提示）
        Row(children: [
          _paneHead('monitor', '本机设备代码'),
          const SizedBox(width: 10),
          Flexible(
            child: Text('（${alias ?? '未设置别名'}）',
                style: TextStyle(fontSize: 13, color: AppColors.faint),
                maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          _iconBtn(Icons.edit_outlined, '设置别名', onTap: () => _editAlias(context)),
          _iconBtn(Icons.copy_outlined, '复制设备代码', onTap: () => copyText(context, state.shortId, '设备代码已复制')),
        ]),
        const SizedBox(height: 14),
        // 设备代码行：27px 等宽 4-4 分段（3、4 段主蓝强调）；
        // 别名随连接广播给其他设备（identify 广播，重启生效）
        Text.rich(
          TextSpan(children: [
            for (var i = 0; i < 4; i++)
              TextSpan(
                text: i < 3 ? '${sid.substring(i * 5, i * 5 + 4)}-' : sid.substring(15),
                style: mono(27, w: FontWeight.w700, color: i == 1 || i == 2 ? AppColors.accent : AppColors.fg)
                    .copyWith(letterSpacing: 2.5, height: 1.15),
              ),
          ]),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 12),
        // 口令区（2026-12-03 UI）：下拉切换临时/固定口令，默认掩码显示，
        // 眼睛切换明文；临时=刷新+复制，固定=设置+复制（参考 AnyDesk 形态）
        _pwdRow(context),
        const SizedBox(height: 12),
        // 接受传入连接开关（基座语义：默认拒绝，开关 = 允许 AUTH 请求进来）
        Row(children: [
          Text('接受传入连接', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.dim)),
          const SizedBox(width: 10),
          AppSwitch(on: state.allowConn, onChanged: (v) {
            state.allowConn = v;
            state.commit();
          }),
          const SizedBox(width: 10),
          Expanded(child: Text(state.allowConn ? '关闭后本机拒绝一切 AUTH 请求' : '本机当前拒绝一切传入连接（默认拒绝）',
              style: TextStyle(fontSize: 11, color: AppColors.faint))),
        ]),
      ]),
    );
  }

  /// 口令区：AppSelect 下拉（临时/固定）+ 掩码显示 + 眼睛查看 + 选中项操作钮。
  /// 明文可见性：临时口令内存始终有值；固定口令明文仅本会话设置时暂存
  /// （state.fixedPlain），重启后仅显示掩码，查看/复制给提示
  Widget _pwdRow(BuildContext context) {
    final fixed = pwdKind == 1;
    final unset = fixed && state.fixedPwd == null; // 固定口令未设置
    final plain = !fixed
        ? (state.demoMode ? tempPwd : (state.tokenPlain ?? ''))
        : (state.fixedPlain ?? '');
    final known = plain.isNotEmpty; // 明文是否可获取（临时恒可 / 固定需本会话设置过）
    final hiddenTip = unset ? '固定口令未设置，请先设置' : '固定口令明文仅在设置时可见，可重新设置';
    return Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      AppSelect<int>(
        value: pwdKind,
        items: const [(0, '临时口令'), (1, '固定口令')],
        onChanged: (v) => setState(() { pwdKind = v ?? 0; showPwd = false; }),
        border: false, // 2026-12-03 二轮：下拉无边框
      ),
      // 口令显示：默认掩码（前后 2 位明文 + 中间 4 星遮挡），点眼睛切换明文；
      // 未设置时灰字占位；明文不可得（固定口令重启后）显示全星占位
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(color: AppColors.accentBg, borderRadius: BorderRadius.circular(9)),
        child: Text(
          unset ? '未设置' : (known ? (showPwd ? plain : maskPwd(plain)) : '********'),
          style: unset
              ? TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.faint)
              : mono(16, w: FontWeight.w600, color: AppColors.accent)
                  .copyWith(letterSpacing: showPwd && known ? 1.5 : 2),
        ),
      ),
      _iconBtn(
        showPwd ? Icons.visibility_off_outlined : Icons.visibility_outlined,
        showPwd ? '隐藏口令' : '查看口令',
        onTap: !known ? () => showAppToast(context, hiddenTip) : () => setState(() => showPwd = !showPwd),
      ),
      // 随选中项的操作：临时=刷新+复制；固定=设置+复制（固定无刷新）
      if (!fixed) _iconBtn(Icons.refresh_outlined, '刷新临时口令', onTap: () => _rotateToken(context)),
      if (fixed) _iconBtn(Icons.key_outlined, '设置固定口令', onTap: state.demoMode ? null : () => _editFixedPwd(context)),
      _iconBtn(Icons.copy_outlined, '复制口令', onTap: () {
        if (!known) return showAppToast(context, hiddenTip);
        copyText(context, plain, fixed ? '固定口令已复制' : '临时口令已复制');
      }),
    ]);
  }

  /// 纯图标操作钮（2026-12-03 UI：替代带文字按钮，AnyDesk 图标行形态；
  /// 自带 tooltip，onTap 为 null 时置灰禁用）
  Widget _iconBtn(IconData icon, String tip, {required VoidCallback? onTap}) {
    return IconButton(
      onPressed: onTap,
      tooltip: tip,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
      iconSize: 17,
      icon: Icon(icon, color: onTap == null ? AppColors.faint : AppColors.dim),
    );
  }

  /// 设置本机设备别名（2026-12-03）：1~32 字符校验，空串 = 清除；
  /// 持久化 shared_preferences，广播依赖 identify（重启生效，u10 接通）
  Future<void> _editAlias(BuildContext context) async {
    final ctl = TextEditingController(text: state.localAlias[state.shortId] ?? '');
    final ok = await showAppDialog<bool>(context, builder: (ctx) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const DlgHead('设置设备别名',
            desc: '别名将随连接广播给其他设备，对端优先显示别名（设置后重启生效）。'),
        DlgField('设备别名', DlgInput(ctl, hint: '1~32 个字符，留空清除')),
        DlgActs(
          onCancel: () => Navigator.pop(ctx, false),
          okLabel: '保存',
          onOk: () => Navigator.pop(ctx, true),
        ),
      ],
    ));
    if (ok != true) return;
    final a = ctl.text.trim();
    if (a.length > 32) {
      if (context.mounted) showAppToast(context, '别名过长（最多 32 字符）');
      return;
    }
    await state.setAlias(state.shortId, a);
    if (context.mounted) {
      showAppToast(context, a.isEmpty ? '别名已清除' : '别名已保存，重启后广播给其他设备');
    }
  }

  /// 设置固定口令（2026-12-03 接通基座能力）：用户自设明文 1~64 字符，
  /// 覆盖既有固定口令（临时口令/组口令不受影响）；明文不落盘不回显
  Future<void> _editFixedPwd(BuildContext context) async {
    final ctl = TextEditingController();
    final ok = await showAppDialog<bool>(context, builder: (ctx) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const DlgHead('设置固定口令',
            desc: '覆盖既有固定口令，永久有效且不受临时口令轮换影响（明文仅本次输入可见）。'),
        DlgField('固定口令', DlgInput(ctl, hint: '1~64 个字符', obscure: true)),
        DlgActs(
          onCancel: () => Navigator.pop(ctx, false),
          okLabel: '保存',
          onOk: () => Navigator.pop(ctx, true),
        ),
      ],
    ));
    if (ok != true) return;
    final a = ctl.text.trim();
    if (a.isEmpty || a.length > 64) {
      if (context.mounted) showAppToast(context, '口令须为 1~64 个字符');
      return;
    }
    try {
      await state.repo.tokenFixedSet('固定口令', a);
      state.fixedPwd = 'set'; // 仅存"已设置"标记，明文不落盘
      state.fixedPlain = a; // 本会话暂存明文（2026-12-03 UI：供查看/复制，重启后不可见）
      state.commit();
      if (context.mounted) showAppToast(context, '固定口令已保存，新连接将使用固定口令验证');
    } catch (e) {
      if (context.mounted) showAppToast(context, '固定口令设置失败：$e');
    }
  }

  /// 下段：连接他机（设备代码 + 口令 → 校验 → AUTH；对端由 mDNS 自动发现，无需地址）
  Widget _paneConnect(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 16, 22, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _paneHead('link', '连接其他设备'),
        const SizedBox(height: 14),
        _cnInput(idCtl, hint: '对方设备代码 xxxx-xxxx-xxxx-xxxx', obscure: false),
        const SizedBox(height: 12),
        Text('对端口令（明文仅签发时可见）', style: TextStyle(fontSize: 11, color: AppColors.faint)),
        const SizedBox(height: 6),
        _cnInput(pwdCtl, hint: '口令', obscure: true),
        const SizedBox(height: 14),
        MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: state.connectBusy ? null : () => _directConnect(context, idCtl.text, pwdCtl.text),
            child: Container(
              width: double.infinity,
              margin: const EdgeInsets.only(top: 14),
              padding: const EdgeInsets.symmetric(vertical: 12),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AppColors.accent,
                borderRadius: BorderRadius.circular(12),
                boxShadow: [BoxShadow(color: onColor(AppColors.accent, .3), offset: const Offset(0, 6), blurRadius: 16)],
              ),
              child: const Text('连接', style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _cnInput(TextEditingController ctl, {required String hint, required bool obscure}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: AppColors.panel2,
        border: Border.all(color: AppColors.line2, width: 1.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: TextField(
        controller: ctl,
        obscureText: obscure,
        style: mono(16, color: AppColors.fg).copyWith(letterSpacing: 1.5),
        decoration: InputDecoration(
          border: InputBorder.none,
          isDense: true,
          hintText: hint,
          hintStyle: TextStyle(fontSize: 14, color: AppColors.faint, letterSpacing: 0, fontFamily: '-apple-system'),
        ),
      ),
    );
  }

  /// 刷新临时口令（批次③步骤1 接真）：调基座轮换，旧临时口令全部撤销；
  /// 演示模式沿用原型提示
  Future<void> _rotateToken(BuildContext context) async {
    if (state.demoMode) return showAppToast(context, '临时口令由基座签发（原型固定演示值）');
    try {
      final tk = await state.repo.tempTokenRotate('swallowdesk', 3600);
      if (!context.mounted) return;
      state.tokenPlain = tk.plaintext;
      state.tokenId = tk.token.id;
      state.commit();
      showAppToast(context, '临时口令已轮换 · 旧口令全部失效（已准入设备不受影响）');
    } catch (e) {
      if (!context.mounted) return;
      showAppToast(context, '轮换失败：$e');
    }
  }

  /// 直连校验（批次③ AC-2 接真；设备代码 id 为唯一对接凭证，地址由基座 mDNS 自动发现）：
  /// 格式/必填/自连；演示模式沿用原型假校验
  void _directConnect(BuildContext context, String rawId, String pwd) {
    if (state.demoMode) return _demoConnect(context, rawId, pwd);
    final id = rawId.trim().replaceAll('-', '');
    if (rawId.trim().isEmpty) return showAppToast(context, '请输入对方设备代码');
    if (!rawId.contains('-')) return showAppToast(context, '设备代码格式为 xxxx-xxxx-xxxx-xxxx');
    if (pwd.isEmpty) return showAppToast(context, '请输入对端口令');
    if (id == state.shortId) return showAppToast(context, '不能连接自己');
    _runConnect(context, id, pwd);
  }

  /// 演示模式连接（原型行为保留：假校验 + AUTH 模拟）
  void _demoConnect(BuildContext context, String rawId, String pwd) {
    final id = rawId.trim().replaceAll('-', '');
    if (rawId.trim().isEmpty) return showAppToast(context, '请输入对方设备代码');
    if (!rawId.contains('-')) return showAppToast(context, '设备代码格式为 xxxx-xxxx-xxxx-xxxx');
    if (pwd.isEmpty) return showAppToast(context, '请输入对端口令');
    if (id == state.shortId) return showAppToast(context, '不能连接自己');
    final p = peerBy(id);
    if (p == null) return showAppToast(context, '设备代码不存在');
    if (!p.online) return showAppToast(context, '该设备当前离线');
    _openConnect(context, p.shortId, prePwd: pwd);
  }

  /// 发起 AUTH 连接（批次③步骤2 接真 / AC-2；设备代码 id 为唯一对接凭证，mDNS 自动发现）：
  /// 错误段位 AUTH-001 口令被拒 / NET-001 未发现或不可达；成功写最近连接
  Future<void> _runConnect(BuildContext context, String shortId, String token) async {
    if (state.connectBusy) return showAppToast(context, '已有连接请求进行中');
    state.connectBusy = true;
    state.commit();
    try {
      await state.repo.connect(shortId, token, 15);
      if (!context.mounted) return;
      await state.addRecent(RecentEntry(
          shortId: shortId, ts: DateTime.now().millisecondsSinceEpoch ~/ 1000));
      state.commit();
      showAppToast(context, 'AUTH 通过 · ${formatSid(shortId)} 已准入（会话窗口属后续切片）');
    } catch (e) {
      if (!context.mounted) return;
      showAppToast(context, '连接失败：$e');
    } finally {
      state.connectBusy = false;
      state.commit();
    }
  }

  /// 最近连接列表（批次③接真）：Fabric 模式读持久化记录；演示模式沿用原型假数据
  Widget _recentList(BuildContext context) {
    if (state.demoMode) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(color: AppColors.panel, borderRadius: BorderRadius.circular(14), boxShadow: shadow),
        child: Column(children: [
          for (final rc in recents) ...[
            _demoRecentRow(context, rc.id, rc.t),
            if (rc != recents.last) Divider(height: 1, color: AppColors.line.withValues(alpha: .6)),
          ],
        ]),
      );
    }
    if (state.recents.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 18),
        decoration: BoxDecoration(color: AppColors.panel, borderRadius: BorderRadius.circular(14), boxShadow: shadow),
        child: Text('暂无最近连接 · 凭对端口令发起 AUTH 后记录（本地保留最近 10 条）',
            textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: AppColors.faint)),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(color: AppColors.panel, borderRadius: BorderRadius.circular(14), boxShadow: shadow),
      child: Column(children: [
        for (final rc in state.recents) ...[
          _recentRow(context, rc),
          if (rc != state.recents.last) Divider(height: 1, color: AppColors.line.withValues(alpha: .6)),
        ],
      ]),
    );
  }

  /// 演示模式最近连接行（原原型 peerBy 版本保留）
  Widget _demoRecentRow(BuildContext context, String id, String t) {
    final p = peerBy(id);
    if (p == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Avatar(p.name, p.avc),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(p.name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Row(children: [
              Text(formatSid(p.shortId), style: mono(11, color: AppColors.faint)),
              CopySidBtn(p.shortId),
              Expanded(child: Text('· $t', style: mono(11, color: AppColors.faint), maxLines: 1, overflow: TextOverflow.ellipsis)),
            ]),          ]),
        ),
        if (p.via != null) Badge(p.via!, kind: p.via == 'RELAY' ? 'relay' : 'ok') else const Badge('离线', kind: 'offb'),
        const SizedBox(width: 10),
        ActButton('连接', kind: 'blue', icon: 'link', onTap: p.online ? () => _openConnect(context, p.shortId) : null),
      ]),
    );
  }

  /// 最近连接行（批次③接真）：别名优先 + 实时在线态 + 复用连接入口；
  /// 两行布局：别名在上、设备代码在下（2026-12-03 二轮），代码后缀复制图标
  Widget _recentRow(BuildContext context, RecentEntry rc) {
    final online = state.peerOnline(rc.shortId, false);
    final alias = state.aliasOf(null, rc.shortId);
    final hasAlias = alias != rc.shortId;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Avatar(hasAlias ? alias : rc.shortId, _avc[int.parse(rc.shortId.substring(0, 2), radix: 16) % _avc.length]),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            // 行1：有别名显示别名；无别名即设备代码，后跟复制图标（2026-12-03 二轮）
            Row(children: [
              Flexible(child: Text(hasAlias ? alias : formatSid(rc.shortId),
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  maxLines: 1, overflow: TextOverflow.ellipsis)),
              if (!hasAlias) CopySidBtn(rc.shortId),
            ]),
            const SizedBox(height: 2),
            Row(children: [
              // 有别名时设备代码独占下行；无别名时上一行已是代码，此处只显示时间
              if (hasAlias) ...[
                Text(formatSid(rc.shortId), style: mono(11, color: AppColors.faint)),
                CopySidBtn(rc.shortId),
              ],
              Expanded(
                child: Text(_recentTime(rc.ts),
                    style: mono(11, color: AppColors.faint), maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ]),
          ]),
        ),
        Badge(online ? '在线' : '离线', kind: online ? 'ok' : 'offb'),
        const SizedBox(width: 10),
        ActButton('连接', kind: 'blue', icon: 'link', onTap: () => _openConnect(context, rc.shortId)),
      ]),
    );
  }

  /// 最近时间标注（今天/昨天/日期）
  String _recentTime(int ts) {
    final d = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
    final now = DateTime.now();
    final hm = '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    final days = DateTime(now.year, now.month, now.day)
        .difference(DateTime(d.year, d.month, d.day))
        .inDays;
    return switch (days) {
      0 => '今天 $hm',
      1 => '昨天 $hm',
      _ => '${d.month}/${d.day} $hm',
    };
  }

  /// 连接对话框（批次③ AC-2 接真；设备代码 id 为唯一对接凭证，无需地址）：
  /// 目标设备 + 口令 → AUTH；最近连接行复用入口（预填设备代码）
  Future<void> _openConnect(BuildContext context, String preId, {String prePwd = ''}) async {
    final idCtl = TextEditingController(text: preId.isEmpty ? '' : formatSid(preId));
    final pwdCtl = TextEditingController(text: prePwd);
    int kind = 0;
    final res = await showAppDialog<(String, String)>(
      context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const DlgHead('发起连接',
              desc: '口令认证（AUTH）→ Gate 白名单准入 → 建立加密子流。未登记的一切资源请求默认拒绝。'),
          DlgField('目标设备', DlgInput(idCtl, hint: '对方设备代码 xxxx-xxxx-xxxx-xxxx')),
          DlgField('对端口令', DlgInput(pwdCtl, hint: '对方签发的口令（明文仅签发时可见）', obscure: true)),
          Text('会话类型', style: TextStyle(fontSize: 11, color: AppColors.faint)),
          const SizedBox(height: 6),
          Row(children: [
            for (var i = 0; i < 3; i++)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: _KindBtn(['屏幕控制', '文件传输', 'SSH 端口'][i], on: kind == i, onTap: () => setD(() => kind = i)),
              ),
          ]),
          const SizedBox(height: 16),
          DlgActs(
            onCancel: () => Navigator.pop(ctx),
            okLabel: '连接',
            onOk: () {
              final id = idCtl.text.replaceAll('-', '').trim();
              if (id.isEmpty) return showAppToast(ctx, '请输入对方设备代码');
              if (pwdCtl.text.isEmpty) return showAppToast(ctx, '请输入对端口令');
              Navigator.pop(ctx, (id, pwdCtl.text));
            },
          ),
        ]),
      ),
    );
    if (res == null || !context.mounted) return;
    if (state.demoMode) {
      // 演示模式：AUTH 模拟（原型行为保留，会话窗口属后续切片）
      showAppToast(context, 'AUTH 认证中…');
      Future.delayed(const Duration(milliseconds: 1100), () {
        if (context.mounted) showAppToast(context, 'AUTH 通过 · 会话窗口属后续切片（原型已含会话形态）');
      });
      return;
    }
    await _runConnect(context, res.$1, res.$2);
  }
}

/// 连接对话框会话类型按钮（kind segmented）
class _KindBtn extends StatelessWidget {
  final String label;
  final bool on;
  final VoidCallback onTap;
  const _KindBtn(this.label, {required this.on, required this.onTap});
  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            color: on ? AppColors.accentBg : AppColors.panel2,
            border: Border.all(color: on ? AppColors.accent : AppColors.line2),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Text(label, style: TextStyle(fontSize: 12, fontWeight: on ? FontWeight.w700 : FontWeight.w500, color: on ? AppColors.accent : AppColors.dim)),
        ),
      ),
    );
  }
}
