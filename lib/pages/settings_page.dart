import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:fabric_flutter/fabric_flutter.dart' as fab;
import 'package:flutter/material.dart';
import 'package:hotkey_manager/hotkey_manager.dart' show HotKey, HotKeyRecorder;
import 'package:shared_preferences/shared_preferences.dart';

import '../data.dart' show protoOptions;
import '../hotkeys.dart' show hotkeyLabel;
import '../icons.dart';
import '../logger.dart'
    show
        logDirPrefKey,
        logEnabledPrefKey,
        SizeRotatingStorage,
        SizeRotatingLogReader;
import '../main.dart' show AppState, globalHotkeys;
import 'log_viewer_page.dart';
import 'policy_views.dart' show GateChainView, PipelineStepsView;
import '../theme.dart';
import '../widgets.dart';

/// 设置页：卡片分节（通用 / 启动 / 提醒 / 文件 / 日志 / 快捷键 / 连接与发现）
/// 开关收口在 AppState —— "接受传入连接"与首页是同一状态，天然同步
class SettingsPage extends StatefulWidget {
  final AppState state;
  const SettingsPage({super.key, required this.state});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  String lang = '简体中文'; // 语言选择（本地态演示）
  String relayAddr = ''; // relay 中继地址（空 = 使用内置公共中继）

  /// 次级说明文字样式（set-row .d）—— AppColors 为运行时取色，须为实例 getter
  TextStyle get _dStyle => TextStyle(fontSize: 11, color: AppColors.dim, height: 1.5);

  @override
  void initState() {
    super.initState();
    _loadRelayAddr();
  }

  /// 加载 relay 地址（基座未加载时留空，UI 显示"未设置"）
  Future<void> _loadRelayAddr() async {
    if (widget.state.demoMode) return;
    try {
      final addr = await fab.getRelayAddr();
      if (mounted) setState(() => relayAddr = addr);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const PageHeader('设置', sub: '应用自身设置（基座配置映射 fabric.toml / allow.toml / tokens.toml）'),
        const SizedBox(height: 14),
        _card('brush', '通用', [
          _setRow('主题', Text('浅色 / 深色 / 跟随系统（切换立即生效，深色下全套界面取色联动）', style: _dStyle),
              _themeSeg(state)),
          _setRow('语言', Text('界面显示语言', style: _dStyle),
              AppSelect<String>(
                value: lang,
                items: const [('简体中文', '简体中文'), ('English', 'English')],
                onChanged: (v) {
                  state.logger.user('lang.set', fields: {'lang': v ?? lang});
                  setState(() => lang = v ?? lang);
                },
              ), last: true),
        ]),
        const SizedBox(height: 14),
        _card('rocket', '启动', [
          _setRow('开机自启动', Text('登录系统后自动启动并最小化到托盘', style: _dStyle),
              AppSwitch(on: state.autoStart, onChanged: (v) { state.autoStart = v; state.logger.user('autostart.set', fields: {'on': v}); state.commit(); }),
              last: true),
        ]),
        const SizedBox(height: 14),
        _card('bell', '提醒', [
          _setRow('设备上下线提醒', Text('好友/最近设备上线或离线时弹出系统通知', style: _dStyle),
              AppSwitch(on: state.notify, onChanged: (v) { state.notify = v; state.logger.user('notify.set', fields: {'on': v}); state.commit(); }),
              last: true),
        ]),
        const SizedBox(height: 14),
        _card('folder', '文件', [
          _setRow('默认接受文件目录',
              // 批次②决议 2：展示基座实际接收目录（启动时恢复用户上一次选择）
              _dCode(state.recvDirPath, ' · 传输的文件自动保存至此，可按设备建子目录'),
              ActButton('更改', onTap: () => _pickRecvDir(context, state)), last: true),
        ]),
        const SizedBox(height: 14),
        _card('term', '日志', [
          _setRow('记录开关', Text('关闭后不再写入新的日志行（开关与目录设置重启后保留）',
              style: _dStyle),
              AppSwitch(on: state.logger.enabled, onChanged: (v) => _toggleLog(state, v))),
          // 查看日志（spec 2026-12-08）：应用内倒序查看界面，基座未加载也可用
          _setRow('查看日志', Text('应用内倒序查看日志（最新在最上，含历史滚动文件）',
              style: _dStyle),
              ActButton('查看', onTap: () => _viewLogs(context, state))),
          _setRow('保存目录',
              // 日志分区②：展示当前生效目录（启动装配恢复用户上一次选择）
              _dCode(state.logDirPath, ' · 单文件 5MB 滚动，保留最近 5 个'),
              ActButton('更改', onTap: () => _pickLogDir(context, state))),
          _setRow('打开目录', Text('在系统文件管理器中查看日志文件（macOS 访达 / Windows 资源管理器）',
              style: _dStyle),
              ActButton('打开', onTap: () => _openLogDir(context, state))),
          _setRow('清空日志', Text('删除目录下全部日志文件，操作不可撤销', style: _dStyle),
              ActButton('清空', onTap: () => _clearLogs(context, state)), last: true),
        ]),
        const SizedBox(height: 14),
        _card('chev', '快捷键', [
          AppTable(
            headers: const ['快捷键', '功能', ''],
            flexes: const [1, 3, 1],
            rows: [
              // ticket 07：全局快捷键（应用后台生效）——呼出主窗，可查看/修改/持久化
              [
                _code(hotkeyLabel(globalHotkeys.reveal)),
                Text('显示主窗口（应用在后台时按下生效）', style: const TextStyle(fontSize: 12)),
                ActButton('修改', onTap: () => _editRevealHotkey(context)),
              ],
              // 应用内固定行为，无修改入口
              for (final (k, d) in const [
                ('1 - 6', '切换页面：首页 / 传输 / 设备 / 分组 / 统计 / 设置'),
                ('Esc', '断开当前会话 / 关闭对话框'),
                ('Enter', '发送消息（传输页输入框内）'),
              ])
                [
                  _code(k),
                  Text(d, style: const TextStyle(fontSize: 12)),
                  const Text(''),
                ],
            ],
          ),
        ]),
        const SizedBox(height: 14),
        _card('antenna', '连接与发现（基座）', [
          _setRow('接受传入连接', Text('首页"本机代码"卡的开关与此同步（同一开关）', style: _dStyle),
              AppSwitch(on: state.allowConn, onChanged: (v) { state.allowConn = v; state.logger.user('allowConn.set', fields: {'on': v, 'page': 'settings'}); state.commit(); })),
          _setRow('局域网自动发现',
              _dCode('[discovery].mdns', ' —— 默认开启（不通时自动落公共 DHT / 打洞 / 中继），显式关闭并重启后生效'),
              AppSwitch(on: state.discover, onChanged: (v) => state.setDiscover(v))),
          _setRow('中继服务器',
              _dCode('relay_addrs', relayAddr.isEmpty ? ' —— 未设置（使用内置公共中继，重启后生效）' : ' —— $relayAddr（重启后生效）'),
              ActButton('设置', onTap: () => _editRelayAddr(context, state)), last: true),
        ]),
        const SizedBox(height: 14),
        // 安全策略分区（FR-D1 四层总开关 + FR-E2 审计链）
        _card('shield', '安全策略', [
          // L0 全局总开关（紧急切断 / 恢复开放）
          _setRow('L0 全局总开关',
              Text(state.policy?.l0On ?? true
                  ? '当前开放 · 点击紧急切断全部会话（重启后保持关闭）'
                  : '当前已切断 · 全部会话已关闭，点击恢复开放',
                  style: _dStyle),
              ActButton(state.policy?.l0On ?? true ? '紧急切断' : '恢复开放',
                  kind: state.policy?.l0On ?? true ? 'danger' : 'blue',
                  onTap: () => _toggleL0(context, state))),
          // L2 能力开关列表
          for (final (name, proto) in protoOptions)
            _setRow('L2 · $name',
                Text(proto, style: mono(10, color: AppColors.faint)),
                AppSwitch(
                  on: state.policy?.capOn(proto) ?? true,
                  onChanged: (v) => _toggleL2(context, state, proto, v),
                )),
          // 审计链校验
          _setRow('审计链完整性',
              Text('SHA-256 哈希链 · append-only JSONL（~/.fabric/swallowdesk/audit.jsonl）', style: _dStyle),
              ActButton('校验', onTap: () => _verifyAudit(context, state))),
          _setRow('审计条目数',
              Text('${state.policy?.auditLog.length ?? 0} 条', style: _dStyle),
              const Text(''), last: true),
        ]),
        const SizedBox(height: 14),
        // 开关链 5 步 + 管线 12 步可视化（FR-C1 / FR-C2）
        _card('list', '判定链可视化', [
          // 开关链示例（以首个注册协议演示）
          _setRow('开关链 5 步（FR-C1）',
              Text('L0 → 登记检查 → L1 → L2 → L3', style: _dStyle),
              const Text('')),
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: GateChainView(
              result: state.policy?.gateRun('/peercap/chat/1.0.0'),
            ),
          ),
          // 管线 12 步（当前态：未执行 / 仪表展示）
          _setRow('管线 12 步（FR-C2）',
              Text('解码 → 验签 → ... → 审计放行', style: _dStyle),
              const Text(''), last: true),
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: PipelineStepsView(),
          ),
        ]),
      ]),
    );
  }

  /// 白卡 + 卡头（icon + 标题）
  Widget _card(String icon, String title, List<Widget> children) => PanelCard(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            LineIcon(icon, size: 16, color: AppColors.fg),
            const SizedBox(width: 8),
            Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
          ]),
          const SizedBox(height: 4),
          ...children,
        ]),
      );

  /// 设置行（set-row：label 200px + 说明 + 右侧控件；底线分隔，last 无线）
  Widget _setRow(String t, Widget d, Widget act, {bool last = false}) => Container(
        padding: const EdgeInsets.symmetric(vertical: 13),
        decoration: last ? null : BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.line))),
        child: Row(children: [
          SizedBox(width: 200, child: Text(t, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
          const SizedBox(width: 12),
          Expanded(child: d),
          const SizedBox(width: 12),
          act,
        ]),
      );

  /// 说明文字中的 code 片段（mono 10px + panel2 底）
  Widget _dCode(String code, String rest) => Text.rich(TextSpan(children: [
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: BoxDecoration(color: AppColors.panel2, borderRadius: BorderRadius.circular(4)),
            child: Text(code, style: mono(10, color: AppColors.dim)),
          ),
        ),
        if (rest.isNotEmpty) TextSpan(text: rest, style: _dStyle),
      ]));

  /// 快捷键表内的 code 单元格
  Widget _code(String k) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(color: AppColors.panel2, borderRadius: BorderRadius.circular(4)),
        child: Text(k, style: mono(10, color: AppColors.dim)),
      );

  /// 主题三选胶囊组（seg：浅色 / 深色 / 跟随系统；写 state.theme 全局生效）
  Widget _themeSeg(AppState state) => Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(color: AppColors.panel, borderRadius: BorderRadius.circular(9),
            border: Border.all(color: AppColors.line)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          for (final (lb, v) in const [('浅色', 0), ('深色', 1), ('跟随系统', 2)])
            GestureDetector(
              onTap: () { setState(() => state.theme = v); state.logger.user('theme.set', fields: {'theme': v}); state.commit(); },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: state.theme == v ? AppColors.accentBg : Colors.transparent,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(lb, style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: state.theme == v ? FontWeight.w700 : FontWeight.w500,
                  color: state.theme == v ? AppColors.accent : AppColors.dim,
                )),
              ),
            ),
        ]),
      );

  /// 接收目录更改（批次②决议 2）：file_selector 选目录 → 基座运行期生效 +
  /// shared_preferences 持久化；demoMode：基座未加载拦截提示
  Future<void> _pickRecvDir(BuildContext context, AppState state) async {
    if (state.demoMode) return showAppToast(context, '基座未加载，无法连接基座服务');
    final dir = await getDirectoryPath();
    if (dir == null) return;
    await state.changeRecvDir(dir);
  }

  // ---- 日志分区五项（spec 设置分区）：变更即时持久化，重启由启动装配恢复 ----

  /// ⓪ 查看日志：应用内倒序查看界面（demoMode 不拦，日志是应用自身能力）；
  /// 打开查看界面本身记录在案（spec 日志域 log.view）
  Future<void> _viewLogs(BuildContext context, AppState state) async {
    state.logger.user('log.view');
    if (!context.mounted) return;
    await Navigator.push(context, MaterialPageRoute(builder: (_) => LogViewerPage(state: state)));
  }

  /// ① 记录开关：切 AppLogger.enabled（关闭后 log/user 直接 no-op）+ 持久化。
  /// 记录前置于切开关（spec 日志域 log.enabled.set：关闭后仍能留下「关闭」这一动作）
  Future<void> _toggleLog(AppState state, bool on) async {
    state.logger.user('log.enabled.set', fields: {'on': on});
    state.logger.enabled = on;
    state.commit();
    final sp = await SharedPreferences.getInstance();
    await sp.setBool(logEnabledPrefKey, on);
  }

  /// ② 保存目录：file_selector 选目录（复用接收目录的目录选择器交互）→
  /// 切换存储实现 + 读取面（新目录从空开始）+ 持久化
  Future<void> _pickLogDir(BuildContext context, AppState state) async {
    final dir = await getDirectoryPath();
    if (dir == null || dir == state.logDirPath) return;
    state.logger.flush(); // 旧目录先收敛在途行，避免丢尾
    state.logger.storage = SizeRotatingStorage(dir: dir);
    state.logReader = SizeRotatingLogReader(dir: dir); // 读取面与写入面同步切换
    state.logDirPath = dir;
    state.logger.user('log.dir.set', fields: {'dir': dir});
    state.commit();
    final sp = await SharedPreferences.getInstance();
    await sp.setString(logDirPrefKey, dir);
    if (context.mounted) showAppToast(context, '日志目录已更改');
  }

  /// ③ 打开目录：macOS `open` / Windows `explorer`；目录不存在先创建
  Future<void> _openLogDir(BuildContext context, AppState state) async {
    state.logger.user('log.openDir');
    try {
      await Directory(state.logDirPath).create(recursive: true);
      final cmd = Platform.isWindows ? 'explorer' : 'open';
      await Process.run(cmd, [state.logDirPath]);
    } catch (e) {
      state.logger.warn('log', '打开日志目录失败：$e');
      if (context.mounted) showAppToast(context, '打开日志目录失败：$e');
    }
  }

  /// ④ 清空日志：确认后先 flush 收敛队列再清全部文件（开关/目录设置保留）
  Future<void> _clearLogs(BuildContext context, AppState state) async {
    final ok = await showAppDialog<bool>(
      context,
      builder: (dctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const DlgHead('清空日志', desc: '删除日志目录下全部日志文件（含滚动历史），操作不可撤销。'),
          const SizedBox(height: 16),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            ActButton('取消', onTap: () => Navigator.pop(dctx, false)),
            const SizedBox(width: 8),
            ActButton('清空', onTap: () => Navigator.pop(dctx, true)),
          ]),
        ],
      ),
    );
    if (ok != true) return;
    state.logger.flush();
    state.logger.user('log.clear'); // 清空动作记录在案（查看界面清空同 action）
    state.logger.storage.clear();
    if (context.mounted) showAppToast(context, '日志已清空');
  }

  /// 修改呼出主窗快捷键（ticket 07）：HotKeyRecorder 录制新组合 → 保存即
  /// rebind 注册生效并持久化；注册失败（组合冲突）toast 提示，原绑定回滚不丢失。
  /// 热键注册是应用自身能力不依赖基座，demoMode 不拦。
  Future<void> _editRevealHotkey(BuildContext context) async {
    HotKey? recorded;
    final saved = await showAppDialog<bool>(
      context,
      builder: (dctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const DlgHead('修改快捷键',
              desc: '点击下方输入框，按下新组合键后保存（保存即注册生效）。与其他应用占用冲突时保存会失败并提示。'),
          const SizedBox(height: 16),
          HotKeyRecorder(
            initalHotKey: globalHotkeys.reveal,
            onHotKeyRecorded: (hk) => recorded = hk,
          ),
          const SizedBox(height: 16),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            ActButton('取消', onTap: () => Navigator.pop(dctx, false)),
            const SizedBox(width: 8),
            ActButton('保存', onTap: () => Navigator.pop(dctx, true)),
          ]),
        ],
      ),
    );
    if (saved != true || recorded == null) return;
    try {
      await globalHotkeys.rebind(recorded!);
      if (context.mounted) showAppToast(context, '快捷键已更新');
      setState(() {}); // 刷新表行绑定显示
    } catch (_) {
      if (context.mounted) showAppToast(context, '注册失败，可能与其他应用的快捷键冲突');
    }
  }

  /// 编辑 relay 中继地址（对话框输入 → 校验落盘 → 重启生效）。
  /// 空串 = 清除自建配置，回落内置公共中继列表。基座未加载时提示。
  Future<void> _editRelayAddr(BuildContext context, AppState state) async {
    if (state.demoMode) return showAppToast(context, '基座未加载，无法修改中继配置');
    final ctrl = TextEditingController(text: relayAddr);
    final saved = await showAppDialog<bool>(
      context,
      builder: (dctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const DlgHead('中继服务器',
              desc: '自建 relay 的 multiaddr 地址（须含 /p2p/<PeerId> 段），如：\n/ip4/1.2.3.4/udp/4001/quic-v1/p2p/12D3KooW...\n\n留空 = 使用内置公共中继（无需设置即可用）。保存后重启应用生效。'),
          const SizedBox(height: 16),
          TextField(
            controller: ctrl,
            style: const TextStyle(fontSize: 13),
            decoration: const InputDecoration(
              hintText: '/ip4/服务器IP/udp/4001/quic-v1/p2p/12D3KooW...',
              isDense: true,
            ),
          ),
          const SizedBox(height: 16),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            ActButton('取消', onTap: () => Navigator.pop(dctx, false)),
            const SizedBox(width: 8),
            ActButton('保存', onTap: () => Navigator.pop(dctx, true)),
          ]),
        ],
      ),
    );
    if (saved != true) return;
    final addr = ctrl.text.trim();
    try {
      await fab.setRelayAddr(addr: addr);
      if (mounted) setState(() => relayAddr = addr);
      if (context.mounted) {
        showAppToast(context, addr.isEmpty ? '已清除，将使用内置公共中继（重启生效）' : '中继地址已保存（重启生效）');
      }
    } catch (e) {
      if (context.mounted) showAppToast(context, '保存失败：$e');
    }
  }

  // ---- 安全策略分区方法（FR-D1 / FR-E2）----

  /// L0 紧急切断 / 恢复开放
  Future<void> _toggleL0(BuildContext context, AppState state) async {
    final p = state.policy;
    if (p == null) return showAppToast(context, '基座未加载，策略引擎不可用');
    if (p.l0On) {
      // 紧急切断：二次确认
      final ok = await showAppDialog<bool>(context, builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const DlgHead('紧急切断',
              desc: '切断后全部活跃会话立即关闭（chat/rc/cast/clip/fs），重启后保持关闭状态。',
              deny: '此操作不可自动恢复——恢复需手动在设置页点击"恢复开放"。'),
          DlgActs(
            onCancel: () => Navigator.pop(ctx, false),
            okLabel: '确认切断',
            onOk: () => Navigator.pop(ctx, true),
          ),
        ],
      ));
      if (ok != true) return;
      await p.panicStop();
    } else {
      await p.restoreOpen();
    }
    state.commit();
    if (context.mounted) {
      showAppToast(context, p.l0On ? '总开关已恢复开放' : '已紧急切断 · 全部会话已关闭');
    }
  }

  /// L2 能力开关切换
  Future<void> _toggleL2(BuildContext context, AppState state, String proto, bool on) async {
    final p = state.policy;
    if (p == null) return;
    await p.setCap(proto, on);
    state.commit();
    if (context.mounted) {
      final name = protoOptions.where((e) => e.$2 == proto).first.$1;
      showAppToast(context, '$name 已${on ? "开启" : "关闭"}');
    }
  }

  /// 审计链完整性校验（FR-E2 / AC-12）
  void _verifyAudit(BuildContext context, AppState state) {
    final p = state.policy;
    if (p == null) return showAppToast(context, '基座未加载，策略引擎不可用');
    final (ok, breakSeq) = p.verifyChain();
    if (ok) {
      showAppToast(context, '链完整性校验通过：全部 hash 链接一致（${p.auditLog.length} 条）');
    } else {
      showAppToast(context, '链完整性校验失败：断点序号 #$breakSeq');
    }
    state.logger.user('audit.verify', fields: {'ok': ok, 'seq': breakSeq});
  }
}
