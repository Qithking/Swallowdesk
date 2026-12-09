import 'package:flutter/material.dart' hide Badge;

import '../data.dart' show TokenKind;
import '../icons.dart';
import '../main.dart' show AppState, RecentEntry;
import '../policy.dart' show AuditDecision, AuditEvent;
import '../repository.dart' show FabricOpError;
import '../theme.dart';
import 'token_dialogs.dart' show showIssueTokenDialog;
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
  /// 口令区（下拉切换+掩码显示+眼睛查看）/ 接受传入连接（2026-12-03 二轮）。
  /// demoMode（基座未加载）：整体占位提示，设备代码/口令均由基座服务提供
  Widget _paneMe(BuildContext context) {
    if (state.demoMode) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(22, 18, 22, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _paneHead('monitor', '本机设备代码'),
          const SizedBox(height: 14),
          Text('基座未加载，无法连接基座服务',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.dim)),
          const SizedBox(height: 8),
          Text('基座动态库加载后此处显示本机设备代码与连接口令',
              style: TextStyle(fontSize: 11, color: AppColors.faint)),
        ]),
      );
    }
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
          _iconBtn(Icons.copy_outlined, '复制设备代码', onTap: () => copyText(context, formatSid(state.shortId), '设备代码已复制', action: 'sid.copy')),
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
            state.logger.user('allowConn.set', fields: {'on': v, 'page': 'home'});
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
    final plain = !fixed ? (state.tokenPlain ?? '') : (state.fixedPlain ?? '');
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
      if (fixed) _iconBtn(Icons.key_outlined, '设置固定口令', onTap: () => _editFixedPwd(context)),
      // FR-B3：签发口令入口（对特定对端签发能力令牌）
      _iconBtn(Icons.add_circle_outline, '签发口令', onTap: () => _showIssueToken(context)),
      _iconBtn(Icons.copy_outlined, '复制口令', onTap: () {
        if (!known) return showAppToast(context, hiddenTip);
        // 只记动作不记内容（spec 复制域：口令明文严禁入日志）
        copyText(context, plain, fixed ? '固定口令已复制' : '临时口令已复制', action: 'pwd.copy');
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
      // 口令记录点：只记动作成败，固定口令明文严禁入日志
      state.logger.user('fixedPwd.set', fields: {'ok': true});
      if (context.mounted) showAppToast(context, '固定口令已保存，新连接将使用固定口令验证');
    } catch (e) {
      state.logger.warn('auth', '固定口令设置失败：$e');
      if (context.mounted) showAppToast(context, '固定口令设置失败：$e');
    }
  }

  /// 签发口令（FR-B3）：打开签发对话框 → 填写表单 → 调基座签发 + 审计 GRANT。
  /// demoMode 拦截提示。已发现对端预填列表供选择。
  Future<void> _showIssueToken(BuildContext context) async {
    if (state.demoMode) return showAppToast(context, '基座未加载，无法连接基座服务');
    // 构造已发现对端列表（shortId → 显示名）
    final peers = [for (final p in state.peers) (p.shortId, state.devLabelOf(p.peerId, p.shortId))];
    final form = await showIssueTokenDialog(context, peers: peers);
    if (form == null || !context.mounted) return;
    // 签发 = 调基座授权（allowAdd 写权限树）+ 审计 GRANT
    try {
      final peerId = state.peers.firstWhere(
        (p) => p.shortId == form.peer,
        orElse: () => state.peers.first,
      ).peerId;
      await state.repo.allowAdd(
        peerId,
        form.proto,
        form.proto, // target 暂同 proto（v1 简化口径）
        form.kind == TokenKind.temp ? form.ttlSecs : 0,
        form.kind == TokenKind.temp ? form.ttlSecs : 0,
      );
      // 签发审计
      state.policy?.audit(
        decision: AuditDecision.allow,
        event: AuditEvent.grant,
        actor: form.peer,
        detail: '签发口令：${form.proto} · ${form.kind.name} · 确认=${form.confirm.name} · 配额=${form.quota}',
      );
      state.logger.user('token.issue', fields: {
        'peer': form.peer,
        'proto': form.proto,
        'kind': form.kind.name,
      });
      if (context.mounted) {
        showAppToast(context, '口令已签发 · 对端在线后将收到通知');
      }
      await state.refreshDeviceTree();
    } catch (e) {
      state.logger.warn('auth', '签发口令失败：$e');
      if (context.mounted) showAppToast(context, '签发口令失败：$e');
    }
  }

  /// 下段：连接他机（设备代码 + 口令 → 校验 → AUTH；对端由 mDNS 自动发现，无需地址）。
  /// demoMode（基座未加载）：输入区禁用 + 提示，连接按钮点击提示不发起
  Widget _paneConnect(BuildContext context) {
    final demo = state.demoMode;
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 16, 22, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _paneHead('link', '连接其他设备'),
        const SizedBox(height: 14),
        _cnInput(idCtl, hint: '对方设备代码 xxxx-xxxx-xxxx-xxxx', obscure: false, enabled: !demo,
            onChanged: (_) => formatSidCtl(idCtl)),
        const SizedBox(height: 12),
        Text('对端口令（明文仅签发时可见）', style: TextStyle(fontSize: 11, color: AppColors.faint)),
        const SizedBox(height: 6),
        _cnInput(pwdCtl, hint: '口令', obscure: true, enabled: !demo),
        // demoMode：基座未加载提示（输入区已禁用）
        if (demo) ...[
          const SizedBox(height: 10),
          Text('基座未加载，无法连接基座服务', style: TextStyle(fontSize: 12, color: AppColors.faint)),
        ],
        const SizedBox(height: 14),
        MouseRegion(
          // 2026-12-08 修复：连接期间按钮无任何视觉反馈，用户误以为点击无效；
          // busy 时文案切「连接中…」+ 按钮灰化 + 光标还原
          cursor: state.connectBusy ? MouseCursor.defer : SystemMouseCursors.click,
          child: GestureDetector(
            onTap: state.connectBusy
                ? null
                : () => demo
                    ? showAppToast(context, '基座未加载，无法连接基座服务')
                    : _directConnect(context, idCtl.text, pwdCtl.text),
            child: Container(
              width: double.infinity,
              margin: const EdgeInsets.only(top: 14),
              padding: const EdgeInsets.symmetric(vertical: 12),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: state.connectBusy ? AppColors.accent.withValues(alpha: .55) : AppColors.accent,
                borderRadius: BorderRadius.circular(12),
                boxShadow: [BoxShadow(color: onColor(AppColors.accent, .3), offset: const Offset(0, 6), blurRadius: 16)],
              ),
              child: Text(state.connectBusy ? '连接中…' : '连接',
                  style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _cnInput(TextEditingController ctl,
      {required String hint, required bool obscure, bool enabled = true, ValueChanged<String>? onChanged}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: AppColors.panel2,
        border: Border.all(color: AppColors.line2, width: 1.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: TextField(
        controller: ctl,
        enabled: enabled,
        obscureText: obscure,
        onChanged: onChanged,
        style: mono(16, color: AppColors.fg).copyWith(letterSpacing: 1.5),
        decoration: InputDecoration(
          border: InputBorder.none,
          isDense: true,
          hintText: hint,
          hintStyle: TextStyle(fontSize: 14, color: AppColors.faint, letterSpacing: 0, fontFamily: 'SwallowSans'),
        ),
      ),
    );
  }

  /// 刷新临时口令（批次③步骤1 接真）：调基座轮换，旧临时口令全部撤销；
  /// demoMode 拦截提示（正常情况下口令区占位已隐藏该入口，此处兜底）
  Future<void> _rotateToken(BuildContext context) async {
    if (state.demoMode) return showAppToast(context, '基座未加载，无法连接基座服务');
    try {
      final tk = await state.repo.tempTokenRotate('swallowdesk', 3600);
      if (!context.mounted) return;
      state.tokenPlain = tk.plaintext;
      state.tokenId = tk.token.id;
      state.commit();
      // 口令记录点：只记元数据，不记明文与口令 id（键名含 token 会被脱敏）
      state.logger.user('tempPwd.rotate', fields: {'ok': true});
      showAppToast(context, '临时口令已轮换 · 旧口令全部失效（已准入设备不受影响）');
    } catch (e) {
      state.logger.warn('auth', '临时口令轮换失败：$e');
      if (!context.mounted) return;
      showAppToast(context, '轮换失败：$e');
    }
  }

  /// 设备代码输入校验（直连面板与连接弹窗共用）：空/格式/自连；
  /// 返回归一化 id（基座 16 位小写 hex），非法时 toast 并返回 null。
  /// 2026-12-08 统一：显示、复制、输入一律带连字符分段，提交前仅剥离不其余改写。
  String? _sidInput(BuildContext context, String raw) {
    final id = normalizeSid(raw);
    if (id.isEmpty) { showAppToast(context, '请输入对方设备代码'); return null; }
    if (!isValidSid(id)) { showAppToast(context, '设备代码为 16 位十六进制（xxxx-xxxx-xxxx-xxxx）'); return null; }
    if (id == state.shortId) { showAppToast(context, '不能连接自己'); return null; }
    return id;
  }

  /// 直连校验（批次③ AC-2 接真；设备代码 id 为唯一对接凭证，地址由基座 mDNS 自动发现）：
  /// demoMode 拦截提示（连接按钮已先行提示，此处兜底）；格式/必填/自连校验与弹窗共用 [_sidInput]
  void _directConnect(BuildContext context, String rawId, String pwd) {
    if (state.demoMode) return showAppToast(context, '基座未加载，无法连接基座服务');
    final id = _sidInput(context, rawId);
    if (id == null) return;
    if (pwd.isEmpty) return showAppToast(context, '请输入对端口令');
    _runConnect(context, id, pwd);
  }

  /// 发起 AUTH 连接（批次③步骤2 接真 / AC-2；设备代码 id 为唯一对接凭证，mDNS 自动发现）：
  /// 错误段位 AUTH-001 口令被拒 / NET-001 未发现或不可达；成功写最近连接
  Future<void> _runConnect(BuildContext context, String shortId, String token) async {
    if (state.connectBusy) return showAppToast(context, '已有连接请求进行中');
    state.connectBusy = true;
    state.commit();
    try {
      await state.repo.connect(shortId, token, 15);
      // AUTH 连接记录点（spec user story 7）：只记设备代码与成败，口令明文不入日志
      state.logger.user('connect', fields: {'peer': shortId, 'ok': true});
      if (!context.mounted) return;
      await state.addRecent(RecentEntry(
          shortId: shortId, ts: DateTime.now().millisecondsSinceEpoch ~/ 1000));
      state.commit();
      showAppToast(context, 'AUTH 通过 · ${formatSid(shortId)} 已准入');
      // ticket 01：AUTH 成功后自动跳转会话窗并定位该设备
      state.openChatSession(shortId);
    } on FabricOpError catch (e) {
      // 段位 → Exception 映射（repository.dart）：段位入日志，toast 展示中文原文
      state.logger.warn('auth', '连接失败[${e.segment}] ${e.message}', fields: {'peer': shortId});
      if (!context.mounted) return;
      showAppToast(context, '连接失败：${e.message}');
    } finally {
      state.connectBusy = false;
      state.commit();
    }
  }

  /// 最近连接列表（批次③接真）：Fabric 模式读持久化记录；
  /// demoMode（基座未加载）显示空态，不读本地历史记录（避免误导）
  Widget _recentList(BuildContext context) {
    if (state.demoMode) {
      return _recentEmpty('基座未加载，无法连接基座服务');
    }
    if (state.recents.isEmpty) {
      return _recentEmpty('暂无最近连接 · 凭对端口令发起 AUTH 后记录（本地保留最近 10 条）');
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

  /// 最近连接空态容器（复用现有空态风格）
  Widget _recentEmpty(String text) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 18),
      decoration: BoxDecoration(color: AppColors.panel, borderRadius: BorderRadius.circular(14), boxShadow: shadow),
      child: Text(text, textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: AppColors.faint)),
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
  /// 目标设备 + 口令 → AUTH；最近连接行复用入口（预填设备代码）。
  /// demoMode（基座未加载）：入口拦截提示，不弹 AUTH 模拟
  Future<void> _openConnect(BuildContext context, String preId, {String prePwd = ''}) async {
    if (state.demoMode) return showAppToast(context, '基座未加载，无法连接基座服务');
    final idCtl = TextEditingController(text: preId.isEmpty ? '' : formatSid(preId));
    final pwdCtl = TextEditingController(text: prePwd);
    int kind = 0;
    final res = await showAppDialog<(String, String)>(
      context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const DlgHead('发起连接',
              desc: '口令认证（AUTH）→ Gate 白名单准入 → 建立加密子流。未登记的一切资源请求默认拒绝。'),
          DlgField('目标设备', DlgInput(idCtl, hint: '对方设备代码 xxxx-xxxx-xxxx-xxxx', onChanged: (_) => formatSidCtl(idCtl))),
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
              // 与直连面板同口径校验（空/16 位 hex/自连），避免弹窗绕过
              final id = _sidInput(ctx, idCtl.text);
              if (id == null) return;
              if (pwdCtl.text.isEmpty) return showAppToast(ctx, '请输入对端口令');
              Navigator.pop(ctx, (id, pwdCtl.text));
            },
          ),
        ]),
      ),
    );
    if (res == null || !context.mounted) return;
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
