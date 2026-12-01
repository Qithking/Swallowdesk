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
  final addrCtl = TextEditingController();
  final pwdCtl = TextEditingController();

  // 最近连接头像色板（shortId 首字节散列取色，视觉稳定）
  static const _avc = ['#5b8def', '#40c98a', '#e2a23f', '#a98cf2', '#e55c5c', '#7d5bd6'];

  // 页面方法内直接访问全局状态（字段在 widget.state）
  AppState get state => widget.state;

  @override
  void dispose() {
    idCtl.dispose();
    addrCtl.dispose();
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

  /// 合并卡：左 = 本机设备代码（27px 等宽 4-4 分组）｜右 = 连接他机
  Widget _connCard(BuildContext context) {
    return Container(
      decoration: BoxDecoration(color: AppColors.panel, borderRadius: BorderRadius.circular(16), boxShadow: shadow),
      child: IntrinsicHeight(
        // IntrinsicHeight：行高取两栏最大本征高度（原型 grid 单行等高），否则 stretch 在无界高度下崩溃
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(flex: 112, child: _paneMe(context)),
            Container(width: 1, color: AppColors.line),
            Expanded(flex: 100, child: _paneConnect(context)),
          ],
        ),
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

  /// 左栏：本机设备代码 / 临时口令 / 固定口令 / 接受传入连接
  Widget _paneMe(BuildContext context) {
    final sid = formatSid(state.shortId);
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 18, 22, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _paneHead('monitor', '本机设备代码'),
        const SizedBox(height: 14),
        // 设备代码：每段中 3、4 段用主蓝强调（与原型 .seg 一致）
        Text.rich(TextSpan(children: [
          for (var i = 0; i < 4; i++)
            TextSpan(
              text: i < 3 ? '${sid.substring(i * 5, i * 5 + 4)}-' : sid.substring(15),
              style: mono(27, w: FontWeight.w700, color: i == 1 || i == 2 ? AppColors.accent : AppColors.fg)
                  .copyWith(letterSpacing: 2.5, height: 1.15),
            ),
        ])),
        const SizedBox(height: 12),
        // 口令行：Wrap 允许窄窗折行（原型 .hpwd flex-wrap）
        Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(color: AppColors.accentBg, borderRadius: BorderRadius.circular(9)),
            child: Text(state.demoMode ? tempPwd : (state.tokenPlain ?? '——'),
                style: mono(16, w: FontWeight.w600, color: AppColors.accent).copyWith(letterSpacing: 1.5)),
          ),
          _IconAct(icon: 'refresh', label: '刷新', onTap: () => _rotateToken(context)),
          _IconAct(icon: 'copy', label: '复制',
              onTap: () => copyText(context, state.demoMode ? tempPwd : (state.tokenPlain ?? ''), '临时口令已复制')),
        ]),
        const SizedBox(height: 12),
        // 固定口令行（批次③置灰：用户自设固定口令属演示断层二，待基座能力开放）
        Container(
          padding: const EdgeInsets.only(top: 12),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: AppColors.line)),
          ),
          child: Row(children: [
            Text('固定口令', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.dim)),
            const SizedBox(width: 10),
            const Badge('待基座能力', kind: 'offb'),
            const Spacer(),
            _IconAct(icon: 'key', label: '设置', onTap: null),
          ]),
        ),
        const SizedBox(height: 10),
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
        const SizedBox(height: 12),
        Text('口令准入 · 双有效期 · 经 Gate 白名单放行；PeerId ${state.peerId}', style: TextStyle(fontSize: 11, color: AppColors.faint, height: 1.6)),
      ]),
    );
  }

  /// 右栏：连接他机（设备代码 + 对端地址 + 口令 → 校验 → AUTH）
  Widget _paneConnect(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 18, 22, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _paneHead('link', '连接其他设备'),
        const SizedBox(height: 14),
        _cnInput(idCtl, hint: '对方设备代码 xxxx-xxxx-xxxx-xxxx', obscure: false),
        const SizedBox(height: 12),
        Text('对端地址（对端在其传输页可复制监听地址）', style: TextStyle(fontSize: 11, color: AppColors.faint)),
        const SizedBox(height: 6),
        _cnInput(addrCtl, hint: '完整 multiaddr（含 /p2p/<PeerId> 段）', obscure: false),
        const SizedBox(height: 12),
        Text('对端口令（明文仅签发时可见）', style: TextStyle(fontSize: 11, color: AppColors.faint)),
        const SizedBox(height: 6),
        _cnInput(pwdCtl, hint: '口令', obscure: true),
        const Spacer(),
        MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: state.connectBusy ? null : () => _directConnect(context, idCtl.text, addrCtl.text, pwdCtl.text),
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

  /// 直连校验（批次③ AC-2 接真）：格式/必填/自连；演示模式沿用原型假校验
  void _directConnect(BuildContext context, String rawId, String rawAddr, String pwd) {
    if (state.demoMode) return _demoConnect(context, rawId, pwd);
    final id = rawId.trim().replaceAll('-', '');
    if (rawId.trim().isEmpty) return showAppToast(context, '请输入对方设备代码');
    if (!rawId.contains('-')) return showAppToast(context, '设备代码格式为 xxxx-xxxx-xxxx-xxxx');
    if (rawAddr.trim().isEmpty) return showAppToast(context, '请输入对端地址');
    if (!rawAddr.contains('/p2p/')) {
      return showAppToast(context, '对端地址须含 /p2p/<PeerId> 段（对端可在其传输页复制）');
    }
    if (pwd.isEmpty) return showAppToast(context, '请输入对端口令');
    if (id == state.shortId) return showAppToast(context, '不能连接自己');
    _runConnect(context, id, rawAddr.trim(), pwd);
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
    _openConnect(context, p.shortId, '', prePwd: pwd);
  }

  /// 发起 AUTH 连接（批次③步骤2 接真 / AC-2）：绑定层 connect 事件驱动等待；
  /// 错误段位 AUTH-001 口令被拒 / NET-001 对端不可达；成功写最近连接
  Future<void> _runConnect(BuildContext context, String shortId, String addr, String token) async {
    if (state.connectBusy) return showAppToast(context, '已有连接请求进行中');
    state.connectBusy = true;
    state.commit();
    try {
      await state.repo.connect(shortId, addr, token, 10);
      if (!context.mounted) return;
      await state.addRecent(RecentEntry(
          shortId: shortId, addr: addr, ts: DateTime.now().millisecondsSinceEpoch ~/ 1000));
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
            Text('${formatSid(p.shortId)} · $t', style: mono(11, color: AppColors.faint)),
          ]),
        ),
        if (p.via != null) Badge(p.via!, kind: p.via == 'RELAY' ? 'relay' : 'ok') else const Badge('离线', kind: 'offb'),
        const SizedBox(width: 10),
        ActButton('连接', kind: 'blue', icon: 'link', onTap: p.online ? () => _openConnect(context, p.shortId, '') : null),
      ]),
    );
  }

  /// 最近连接行（批次③接真）：shortId + addr + 实时在线态 + 复用连接入口
  Widget _recentRow(BuildContext context, RecentEntry rc) {
    final online = state.peerOnline(rc.shortId, false);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Avatar(rc.shortId, _avc[int.parse(rc.shortId.substring(0, 2), radix: 16) % _avc.length]),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(formatSid(rc.shortId), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text('${rc.addr} · ${_recentTime(rc.ts)}',
                style: mono(11, color: AppColors.faint), maxLines: 1, overflow: TextOverflow.ellipsis),
          ]),
        ),
        Badge(online ? '在线' : '离线', kind: online ? 'ok' : 'offb'),
        const SizedBox(width: 10),
        ActButton('连接', kind: 'blue', icon: 'link', onTap: () => _openConnect(context, rc.shortId, rc.addr)),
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

  /// 连接对话框（批次③ AC-2 接真）：目标设备 + 对端地址 + 口令 → AUTH；
  /// 最近连接行复用入口（预填设备代码与地址）；会话类型属会话窗口切片，此处保留原型形态
  Future<void> _openConnect(BuildContext context, String preId, String preAddr, {String prePwd = ''}) async {
    final idCtl = TextEditingController(text: preId.isEmpty ? '' : formatSid(preId));
    final addrCtl = TextEditingController(text: preAddr);
    final pwdCtl = TextEditingController(text: prePwd);
    int kind = 0;
    final res = await showAppDialog<(String, String, String)>(
      context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const DlgHead('发起连接',
              desc: '口令认证（AUTH）→ Gate 白名单准入 → 建立加密子流。未登记的一切资源请求默认拒绝。'),
          DlgField('目标设备', DlgInput(idCtl, hint: '对方设备代码 xxxx-xxxx-xxxx-xxxx')),
          DlgField('对端地址', DlgInput(addrCtl, hint: '完整 multiaddr，含 /p2p/<完整PeerId> 段')),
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
              if (!state.demoMode) {
                if (addrCtl.text.trim().isEmpty) return showAppToast(ctx, '请输入对端地址');
                if (!addrCtl.text.contains('/p2p/')) return showAppToast(ctx, '对端地址须含 /p2p/<PeerId> 段');
              }
              if (pwdCtl.text.isEmpty) return showAppToast(ctx, '请输入对端口令');
              Navigator.pop(ctx, (id, addrCtl.text.trim(), pwdCtl.text));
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
    await _runConnect(context, res.$1, res.$2, res.$3);
  }
}

/// 带图标的小操作按钮（hp-btn 风格；onTap 为 null 时置灰禁用）
class _IconAct extends StatelessWidget {
  final String icon, label;
  final VoidCallback? onTap;
  const _IconAct({required this.icon, required this.label, required this.onTap});
  @override
  Widget build(BuildContext context) {
    final off = onTap == null;
    return MouseRegion(
      cursor: off ? SystemMouseCursors.basic : SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: off ? AppColors.panel2 : AppColors.panel,
            border: Border.all(color: off ? AppColors.line : AppColors.line2),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            LineIcon(icon, size: 13, color: off ? AppColors.faint : AppColors.dim),
            const SizedBox(width: 5),
            Text(label, style: TextStyle(fontSize: 12, color: off ? AppColors.faint : AppColors.dim)),
          ]),
        ),
      ),
    );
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
