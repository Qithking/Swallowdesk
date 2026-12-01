import 'package:flutter/material.dart' hide Badge;
import 'package:flutter/services.dart';

import '../data.dart';
import '../icons.dart';
import '../main.dart' show AppState;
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
      Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.dim, letterSpacing: .3)),
    ]);
  }

  /// 左栏：本机设备代码 / 临时口令 / 固定口令 / 接受传入连接
  Widget _paneMe(BuildContext context) {
    final sid = formatSid(Me.shortId);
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
            child: Text(tempPwd, style: mono(16, w: FontWeight.w600, color: AppColors.accent).copyWith(letterSpacing: 1.5)),
          ),
          _IconAct(icon: 'refresh', label: '刷新', onTap: () => showAppToast(context, '临时口令由基座签发（原型固定演示值）')),
          _IconAct(icon: 'copy', label: '复制', onTap: () => copyText(context, Me.shortId, '设备代码已复制')),
        ]),
        const SizedBox(height: 12),
        // 固定口令行：状态 pill + 设置/清除
        Container(
          padding: const EdgeInsets.only(top: 12),
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: AppColors.line)),
          ),
          child: Row(children: [
            const Text('固定口令', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.dim)),
            const SizedBox(width: 10),
            if (state.fixedPwd != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(color: AppColors.panel2, border: Border.all(color: AppColors.line), borderRadius: BorderRadius.circular(7)),
                child: Text(state.fixedPwd!, style: mono(12, w: FontWeight.w600).copyWith(letterSpacing: 1)),
              )
            else
              const Badge('未设置', kind: 'offb'),
            const Spacer(),
            _IconAct(icon: 'key', label: state.fixedPwd != null ? '修改' : '设置', onTap: () => _openFixed(context)),
            if (state.fixedPwd != null) ...[
              const SizedBox(width: 6),
              _IconAct(icon: 'power', label: '清除', onTap: () {
                state.fixedPwd = null;
                state.commit();
                showAppToast(context, '固定口令已清除（tokens.toml 条目已回收）');
              }),
            ],
          ]),
        ),
        const SizedBox(height: 10),
        // 接受传入连接开关（基座语义：默认拒绝，开关 = 允许 AUTH 请求进来）
        Row(children: [
          const Text('接受传入连接', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.dim)),
          const SizedBox(width: 10),
          AppSwitch(on: state.allowConn, onChanged: (v) {
            state.allowConn = v;
            state.commit();
          }),
          const SizedBox(width: 10),
          Expanded(child: Text(state.allowConn ? '关闭后本机拒绝一切 AUTH 请求' : '本机当前拒绝一切传入连接（默认拒绝）',
              style: const TextStyle(fontSize: 11, color: AppColors.faint))),
        ]),
        const SizedBox(height: 12),
        Text('口令准入 · 双有效期 · 经 Gate 白名单放行；PeerId ${Me.peerId}', style: const TextStyle(fontSize: 11, color: AppColors.faint, height: 1.6)),
      ]),
    );
  }

  /// 右栏：连接他机（设备代码 + 口令 → 校验 → AUTH）
  Widget _paneConnect(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 18, 22, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _paneHead('link', '连接其他设备'),
        const SizedBox(height: 14),
        _cnInput(idCtl, hint: '对方设备代码 xxxx-xxxx-xxxx-xxxx', obscure: false),
        const SizedBox(height: 12),
        Text('对端口令（明文仅签发时可见）', style: const TextStyle(fontSize: 11, color: AppColors.faint)),
        const SizedBox(height: 6),
        _cnInput(pwdCtl, hint: '口令', obscure: true),
        const Spacer(),
        MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: () => _directConnect(context, idCtl.text, pwdCtl.text),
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
          hintStyle: const TextStyle(fontSize: 14, color: AppColors.faint, letterSpacing: 0, fontFamily: '-apple-system'),
        ),
      ),
    );
  }

  /// 直连校验（移植原型 directConnect）：格式/必填/自连/存在性/在线
  void _directConnect(BuildContext context, String rawId, String pwd) {
    final id = rawId.trim().replaceAll('-', '');
    if (rawId.trim().isEmpty) return showAppToast(context, '请输入对方设备代码');
    if (!rawId.contains('-')) return showAppToast(context, '设备代码格式为 xxxx-xxxx-xxxx-xxxx');
    if (pwd.isEmpty) return showAppToast(context, '请输入对端口令');
    if (id == Me.shortId) return showAppToast(context, '不能连接自己');
    final p = peerBy(id);
    if (p == null) return showAppToast(context, '设备代码不存在');
    if (!p.online) return showAppToast(context, '该设备当前离线');
    _openConnect(context, p.shortId, pwd);
  }

  /// 最近连接列表
  Widget _recentList(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(color: AppColors.panel, borderRadius: BorderRadius.circular(14), boxShadow: shadow),
      child: Column(children: [
        for (final rc in recents) ...[
          _recentRow(context, rc.id, rc.t),
          if (rc != recents.last) Divider(height: 1, color: AppColors.line.withValues(alpha: .6)),
        ],
      ]),
    );
  }

  Widget _recentRow(BuildContext context, String id, String t) {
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

  /// 连接对话框（AUTH 流程模拟）：目标设备 + 口令 + 会话类型
  Future<void> _openConnect(BuildContext context, String preId, String prePwd) async {
    final idCtl = TextEditingController(text: preId.isEmpty ? '' : formatSid(preId));
    final pwdCtl = TextEditingController(text: prePwd);
    int kind = 0;
    final res = await showAppDialog<(String, String)>(
      context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const DlgHead('发起连接',
              desc: '口令认证（AUTH）→ Gate 白名单准入 → 建立加密子流。未登记的一切资源请求默认拒绝。'),
          DlgField('目标设备', AppSelect<String>(
            value: preId,
            items: [for (final p in peers) (p.shortId, '${p.name}（${formatSid(p.shortId)}）${p.online ? '' : ' · 离线'}')],
            onChanged: (v) => setD(() => idCtl.text = v ?? ''),
          )),
          DlgField('对端口令', DlgInput(pwdCtl, hint: '对方签发的口令（明文仅签发时可见）', obscure: true)),
          const Text('会话类型', style: TextStyle(fontSize: 11, color: AppColors.faint)),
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
              final id = idCtl.text.replaceAll('-', '');
              final p = peerBy(id);
              if (pwdCtl.text.isEmpty) return showAppToast(ctx, '请输入对端口令');
              if (p == null || !p.online) return showAppToast(ctx, '设备不存在或已离线');
              Navigator.pop(ctx, (id, pwdCtl.text));
            },
          ),
        ]),
      ),
    );
    if (res == null || !context.mounted) return;
    // AUTH 模拟：1.1s 后给出结果（会话窗口属后续切片）
    showAppToast(context, 'AUTH 认证中…');
    Future.delayed(const Duration(milliseconds: 1100), () {
      if (context.mounted) showAppToast(context, 'AUTH 通过 · 会话窗口属后续切片（原型已含会话形态）');
    });
  }

  /// 固定口令对话框：备注名 + 生成口令 + 确认启用
  Future<void> _openFixed(BuildContext context) async {
    final nameCtl = TextEditingController();
    String pwd = state.fixedPwd ?? genPwd();
    final res = await showAppDialog<String>(
      context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const DlgHead('设置固定口令',
              desc: '固定口令长期有效、重启不变，适合常用设备反复连接；临时口令仍可继续使用，两者任一通过即放行（AUTH）。',
              deny: '明文仅本次展示 —— 确认后请立即复制保存（真实实现落盘 tokens.toml 哈希条目）。'),
          DlgField('备注名（可选）', DlgInput(nameCtl, hint: '如 家里笔记本', onChanged: (_) => setD(() {}))),
          Row(children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(color: AppColors.accentBg, borderRadius: BorderRadius.circular(9)),
              child: Text(pwd, style: mono(16, w: FontWeight.w600, color: AppColors.accent).copyWith(letterSpacing: 1.5)),
            ),
            const SizedBox(width: 10),
            _IconAct(icon: 'refresh', label: '重新生成', onTap: () => setD(() => pwd = genPwd())),
            const Spacer(),
            _IconAct(icon: 'copy', label: '复制', onTap: () => copyText(context, pwd, '固定口令已复制（明文仅本次展示）')),
          ]),
          const SizedBox(height: 16),
          DlgActs(
            onCancel: () => Navigator.pop(ctx),
            okLabel: '确认启用',
            onOk: () => Navigator.pop(ctx, pwd),
          ),
        ]),
      ),
    );
    if (res != null) {
      state.fixedPwd = res;
      state.commit();
      showAppToast(context, '固定口令已启用（明文仅本次展示）');
    }
  }
}

/// 带图标的小操作按钮（hp-btn 风格）
class _IconAct extends StatelessWidget {
  final String icon, label;
  final VoidCallback onTap;
  const _IconAct({required this.icon, required this.label, required this.onTap});
  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: AppColors.panel,
            border: Border.all(color: AppColors.line2),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            LineIcon(icon, size: 13, color: AppColors.dim),
            const SizedBox(width: 5),
            Text(label, style: const TextStyle(fontSize: 12, color: AppColors.dim)),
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
