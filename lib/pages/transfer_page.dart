import 'dart:async' show StreamSubscription, Timer;
import 'dart:io' show Directory, File, Platform;

import 'package:audioplayers/audioplayers.dart';
import 'package:fabric_flutter/fabric_flutter.dart' as fab;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart' hide Badge;
import 'package:flutter/services.dart';
import 'package:record/record.dart';

import '../data.dart';
import '../icons.dart';
import '../main.dart' show AppState;
import '../theme.dart';
import '../widgets.dart';
import 'cast_watch_window.dart';

/// 传输页：微信式三栏布局（会话列表 + 聊天主区），满高贴边。
/// 消息支持 文字 / 表情 / 语音 / 文件（进度模拟）/ 剪贴板同步。
class TransferPage extends StatefulWidget {
  final AppState state;
  final String current;
  const TransferPage({super.key, required this.state, required this.current});
  @override
  State<TransferPage> createState() => _TransferPageState();
}

class _TransferPageState extends State<TransferPage> {
  final inputCtl = TextEditingController();
  final flowCtl = ScrollController();
  late String target = widget.current;

  // ticket 06 语音消息：录音采集（record）+ 本地播放（audioplayers）
  final AudioPlayer _player = AudioPlayer();
  StreamSubscription? _playerSub;
  String? _playingPath; // 正在播放的气泡文件路径（再点暂停/播完复位）
  AudioRecorder? _recorder;
  StreamSubscription? _ampSub;
  Timer? _recTimer;
  bool _recording = false;
  bool _recCancel = false; // 上滑取消态
  int _recSecs = 0;
  List<double> _recWave = []; // 全量振幅采样 0-9（发送时降采样 ≤32 随元帧透传）
  String? _recPath; // 录音输出文件（dataDir/voice-out/）
  String? _recTarget; // 录音绑定会话快照（录音中切会话不串发）

  @override
  void initState() {
    super.initState();
    // 播放完成自动复位播放态（手动暂停路径各自复位，不依赖此订阅）
    _playerSub = _player.onPlayerStateChanged.listen((s) {
      if (s == PlayerState.completed && mounted && _playingPath != null) {
        setState(() => _playingPath = null);
      }
    });
  }

  @override
  void dispose() {
    inputCtl.dispose();
    flowCtl.dispose();
    _recTimer?.cancel();
    _ampSub?.cancel();
    _playerSub?.cancel();
    _player.dispose();
    _recorder?.dispose();
    super.dispose();
  }

  /// 会话清单（批次⑦接真）：Fabric 模式 = 实时对端 + 我的分组 + 连接分组；
  /// demo 无演示会话（决议 5），返回空走空态
  List<String> _convKeys() {
    final st = widget.state;
    if (st.demoMode) return const <String>[];
    final keys = [for (final p in st.peers) p.shortId];
    if (st.myGroup != null) keys.add('g:${st.myGroup!.id}');
    // 连接分组快照 null（G 不可达）也保留键位，元信息按离线呈现
    keys.addAll([for (final gid in st.joinedGroups.keys) 'g:$gid']);
    return keys;
  }

  /// 会话元信息（批次⑦接真）：Fabric 模式从真实快照构造。
  /// 基座无对端名称/组名承载 → 设备名=短 id 分组格式、组名=组 id（不造数据）
  ({String name, String avc, bool online, String sub}) _metaOf(String key) {
    final st = widget.state;
    if (key.startsWith('g:')) {
      final gid = key.substring(2);
      const gavc = '#7d5bd6';
      if (st.myGroup?.id == gid) {
        return (name: '组 ${formatSid(gid)}', avc: gavc, online: true, sub: '分组 · ${st.myGroup!.members.length} 成员');
      }
      final jv = st.joinedGroups[gid];
      return jv != null
          ? (name: '组 ${formatSid(gid)}', avc: gavc, online: true, sub: '分组 · ${jv.members.length} 成员')
          : (name: '组 ${formatSid(gid)}', avc: gavc, online: false, sub: '分组 · G 不可达');
    }
    for (final p in st.peers) {
      if (p.shortId == key) {
        return (
          // 设备名优先别名（2026-12-03 二轮），无别名回退分组格式短 id
          name: st.aliasOf(null, key),
          avc: '#5b8df0',
          online: true,
          sub: '${p.direction == 'out' ? '出站' : '入站'} · ${p.viaRelay ? '经中继' : '直连'}',
        );
      }
    }
    return (name: '未知设备', avc: '#999999', online: false, sub: '');
  }

  @override
  Widget build(BuildContext context) {
    // 空态：会话清单为空（demoMode 基座未加载 / Fabric 无对端无分组）→ 右栏提示
    if (_convKeys().isEmpty) {
      final hint = widget.state.demoMode ? '基座未加载，无法连接基座服务' : '连接对端或加入分组后可发起传输';
      return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _buildSide(context),
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: AppColors.panel,
              // 分隔线由左栏 border right 统一提供，右区不再叠加（避免双线，2026-12-03）
            ),
            alignment: Alignment.center,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              LineIcon('inbox', size: 28, color: AppColors.faint),
              const SizedBox(height: 10),
              Text('暂无会话', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.dim)),
              const SizedBox(height: 4),
              Text(hint, style: TextStyle(fontSize: 11, color: AppColors.faint)),
            ]),
          ),
        ),
      ]);
    }
    final meta = _metaOf(target);
    // 批次②接真：在线态经 state.peerOnline（Fabric 查实时快照 / demo 沿用常量）
    final online = widget.state.peerOnline(target, meta.online);
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _buildSide(context),
      Expanded(
        child: Container(
          decoration: BoxDecoration(
            color: AppColors.panel,
            // 单分隔线口径：左栏 right border 为唯一分隔（2026-12-03）
          ),
          child: Column(children: [
            _buildHeader(context, meta),
            // 表情面板：Stack 叠放、悬浮于输入区上方（2026-12-03 二轮：
            // 不占布局高度；emoji 点选后自动关闭）
            Expanded(
              child: Stack(children: [
                Column(children: [
                  Expanded(child: _buildFlow(context, meta)),
                  _buildInput(context, online),
                ]),
                if (widget.state.emoOpen)
                  Positioned(left: 14, bottom: 136, child: _buildEmoPanel()),
              ]),
            ),
          ]),
        ),
      ),
    ]);
  }

  /// 左栏：搜索 + 会话列表（设备 + 分组群聊）
  Widget _buildSide(BuildContext context) {
    return Container(
      width: 248,
      decoration: BoxDecoration(
        color: AppColors.panel,
        border: Border(right: BorderSide(color: AppColors.line)),
      ),
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 12, 10, 8),
          child: Container(
            // 搜索框加高 + 边框描边（2026-12-03 UI 优化：原高度太小且无边框视觉单薄）
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: AppColors.panel2,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.line2, width: 1.5),
            ),
            child: Row(children: [
              LineIcon('search', size: 13, color: AppColors.faint),
              const SizedBox(width: 6),
              Expanded(
                child: TextField(
                  style: const TextStyle(fontSize: 12.5),
                  decoration: const InputDecoration(
                    hintText: '搜索会话',
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(vertical: 11),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ]),
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            children: [for (final key in _convKeys()) _chatItem(context, key)],
          ),
        ),
      ]),
    );
  }

  Widget _chatItem(BuildContext context, String key) {
    final meta = _metaOf(key);
    final msgs = widget.state.liveMsgs[key] ?? const [];
    final sel = key == target;
    final last = msgs.isEmpty ? null : msgs.last;
    final preview = switch (last?.k) {
      'file' => last!.name ?? '',
      'voice' => '[语音]',
      'emo' => last!.emo ?? '',
      null => '',
      _ => last!.tx ?? '',
    };
    final t = last?.t ?? '';
    final isGroup = key.startsWith('g:');
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () {
          setState(() => target = key);
          widget.state.chatTarget = key;
          widget.state.emoOpen = false;
          widget.state.ensureHistory(key); // 批次②决议 3：懒装载本地历史
        },
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 1, horizontal: 2),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(color: sel ? AppColors.chatSel : Colors.transparent, borderRadius: BorderRadius.circular(10)),
          child: Row(children: [
            Avatar(meta.name, meta.avc, radius: 8),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  if (isGroup) ...[const Badge('群', kind: 'purple'), const SizedBox(width: 5)],
                  Expanded(child: Text(meta.name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600), maxLines: 1, overflow: TextOverflow.ellipsis)),
                  Text(t, style: mono(10, color: AppColors.faint)),
                ]),
                // 设备会话：别名在上、设备代码在下（2026-12-03 二轮），代码后缀复制图标
                if (!isGroup)
                  Row(children: [
                    Text(formatSid(key), style: mono(10.5, color: AppColors.faint)),
                    CopySidBtn(key),
                  ]),
                const SizedBox(height: 3),
                Row(children: [
                  Expanded(
                    child: Text(preview, style: TextStyle(fontSize: 11, color: AppColors.faint), maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                  const SizedBox(width: 4),
                  Container(width: 7, height: 7, decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    // 批次②接真：会话列表在线点（peerOnline 查实时快照）
                    color: widget.state.peerOnline(key, meta.online) ? AppColors.ok : AppColors.offDot,
                  )),
                ]),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  /// 会话头：名称 + 徽章 + 等宽 sid
  Widget _buildHeader(BuildContext context, meta) {
    // 批次②接真：头部在线徽章（peerOnline 查实时快照）
    final online = widget.state.peerOnline(target, meta.online);
    final isGroup = target.startsWith('g:');
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: AppColors.panel,
        border: Border(bottom: BorderSide(color: AppColors.line)),
      ),
      child: Row(children: [
        Flexible(child: Text(meta.name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis)),
        const SizedBox(width: 8),
        Badge(isGroup ? 'GROUP' : (online ? '在线' : '离线'), kind: isGroup ? 'purple' : (online ? 'ok' : 'offb')),
        const SizedBox(width: 6),
        // RELAY 徽标（批次⑦接真）：Fabric 设备按 via_relay 快照，分组会话不显示
        if (!target.startsWith('g:') && widget.state.peers.any((p) => p.shortId == target && p.viaRelay))
          Badge('RELAY', kind: 'relay'),
        const Spacer(),
        // 右侧设备标识：别名(设备代码) + 复制图标；分组会话显示组 id（G 节点设备代码）
        Flexible(
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(
              child: Text(
                target.startsWith('g:') ? formatSid(target.substring(2)) : widget.state.devLabelOf(null, target),
                style: mono(10.5, color: AppColors.faint),
                maxLines: 1, overflow: TextOverflow.ellipsis,
              ),
            ),
            CopySidBtn(target.startsWith('g:') ? target.substring(2) : target),
          ]),
        ),
      ]),
    );
  }

  /// 消息流（气泡：sys/file/clip/voice/emo/text）；批次②接真：数据源 = liveMsgs
  Widget _buildFlow(BuildContext context, meta) {
    // 批次②决议 3：会话历史懒装载（幂等，_histLoaded 去重）
    widget.state.ensureHistory(target);
    final msgs = widget.state.liveMsgs[target] ?? const [];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (flowCtl.hasClients) flowCtl.jumpTo(flowCtl.position.maxScrollExtent);
    });
    return Container(
      color: AppColors.chatFlow,
      child: Column(children: [
        Expanded(
          child: ListView.builder(
            controller: flowCtl,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
            itemCount: msgs.length,
            itemBuilder: (context, i) => _msgRow(context, msgs[i], meta),
          ),
        ),
      ]),
    );
  }

  Widget _msgRow(BuildContext context, ChatMsg m, meta) {
    if (m.k == 'sys') {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Center(child: Text('· · ${m.tx} · ·', style: mono(10, color: AppColors.faint))),
      );
    }
    final out = m.dir == 'out';
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: out ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          if (!out && (m.who != null || target.startsWith('g:')))
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 3),
              child: Text(m.who ?? meta.name, style: TextStyle(fontSize: 10, color: AppColors.faint)),
            ),
          Row(
            mainAxisAlignment: out ? MainAxisAlignment.end : MainAxisAlignment.start,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (m.t != null)
                Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: Text(m.t!, style: mono(9.5, color: AppColors.faint))),
              // Flexible：窄窗时气泡（文字/剪贴板卡 380px 上限）可收缩
              Flexible(child: _bubble(context, m, out)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _bubble(BuildContext context, ChatMsg m, bool out) {
    final bg = out ? AppColors.accent : AppColors.panel;
    final fg = out ? Colors.white : AppColors.fg;
    final sub = out ? Colors.white.withValues(alpha: .75) : AppColors.faint;
    Widget inner;
    switch (m.k) {
      case 'emo':
        inner = Text(m.emo!, style: const TextStyle(fontSize: 22));
      case 'text':
        inner = ConstrainedBox(constraints: const BoxConstraints(maxWidth: 380), child: Text(m.tx!, style: TextStyle(fontSize: 13, color: fg, height: 1.45)));
      case 'clip':
        inner = ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(m.dir == 'out' ? Icons.copy_rounded : Icons.paste_rounded, size: 12, color: sub),
              const SizedBox(width: 4),
              Text(m.dir == 'out' ? '剪贴板同步到对方' : '收到对方剪贴板同步', style: TextStyle(fontSize: 10, color: sub)),
            ]),
            const SizedBox(height: 4),
            Text(m.tx!, style: TextStyle(fontSize: 13, color: fg, height: 1.45)),
          ]),
        );
      case 'voice':
        // ticket 06：点击播放/暂停（_playingPath 定位当前项；文件缺失 toast 引导）
        final playing = _playingPath != null && _playingPath == m.path;
        inner = GestureDetector(
          onTap: () => _playVoice(m),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 26, height: 26,
              decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: playing ? AppColors.accent : sub)),
              child: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 16, color: playing ? AppColors.accent : fg),
            ),
            const SizedBox(width: 8),
            Text('${m.sec}″', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: fg)),
            const SizedBox(width: 8),
            _wave(m.wave!, playing ? AppColors.accent : fg),
          ]),
        );
      case 'file':
        inner = SizedBox(
          width: 300,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              LineIcon('file', size: 20, color: out ? Colors.white : AppColors.accent),
              const SizedBox(width: 8),
              Expanded(child: Text(m.name!, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: fg), maxLines: 1, overflow: TextOverflow.ellipsis)),
              Text(m.size!, style: mono(10, color: sub)),
            ]),
            const SizedBox(height: 8),
            // 进度条：in 灰底蓝条 / out 白色半透明底白条
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: m.done! ? 1 : (m.pct! / 100),
                minHeight: 4,
                backgroundColor: out ? Colors.white.withValues(alpha: .35) : const Color(0x1a1c2430),
                valueColor: AlwaysStoppedAnimation(out ? Colors.white : AppColors.accent),
              ),
            ),
            const SizedBox(height: 5),
            // 批次②接真：完成 / 中断（断点续传待命）/ 进行中三态
            Text(
                m.done!
                    ? (m.pct == 100 ? '已完成' : '已中断 · 断点续传待命')
                    : '传输中 ${m.pct}%',
                style: TextStyle(fontSize: 10, color: sub)),
          ]),
        );
      default:
        inner = Text(m.tx ?? '', style: TextStyle(fontSize: 13, color: fg));
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      constraints: const BoxConstraints(maxWidth: 420),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        boxShadow: shadow,
      ),
      child: inner,
    );
  }

  Widget _wave(List<double> hs, Color c) {
    return Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
      for (final h in hs)
        Container(
          width: 2.5,
          height: (h * 18).clamp(3, 18),
          margin: const EdgeInsets.symmetric(horizontal: 1),
          decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(999)),
        ),
    ]);
  }

  /// 输入区：工具行（表情/文件/语音/共享）+ 多行输入 + 发送；离线时禁用。
  /// 2026-12-03 UI：工具图标换 Material 标准图标（原自绘 LineIcon 渲染模糊偏大）；
  /// 表情面板移出本方法——悬浮于输入区上方（2026-12-03 二轮：Stack 叠放不占高度）
  Widget _buildInput(BuildContext context, bool online) {
    final st = widget.state;
    return Container(
      decoration: BoxDecoration(
        color: AppColors.panel,
        border: Border(top: BorderSide(color: AppColors.line)),
      ),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(children: [
        Row(children: [
          _tool(Icons.emoji_emotions_outlined, on: st.emoOpen, enabled: online,
              onTap: () => setState(() => st.emoOpen = !st.emoOpen)),
          const SizedBox(width: 6),
          _tool(Icons.attach_file, enabled: online, onTap: _sendFile),
          const SizedBox(width: 6),
          // 按住录音：pointer down 开始 / 上滑取消 / 松手发送（Listener 直收指针事件）
          _micTool(online),
          // 批次③：屏幕共享工具（P2P 会话专属）。
          // monitor = 共享本机屏幕（on 态再点即停止）；eye = 观看对端屏幕
          if (!target.startsWith('g:')) ...[
            const SizedBox(width: 6),
            _tool(Icons.screen_share_outlined, on: st.castSharing, enabled: online, onTap: _toggleCast),
            const SizedBox(width: 6),
            _tool(Icons.visibility_outlined, enabled: online, onTap: _watchPeer),
          ],
          const Spacer(),
          if (!online) const Badge('离线 · 不可用', kind: 'offb'),
        ]),
        // 录音提示条：录制中计时 + 实时波形；上滑变取消态（红色）
        if (_recording) ...[const SizedBox(height: 6), _recBar()],
        const SizedBox(height: 6),
        TextField(
          controller: inputCtl,
          enabled: online,
          maxLines: 2,
          style: const TextStyle(fontSize: 13, height: 1.45),
          decoration: InputDecoration(
            border: InputBorder.none,
            isDense: true,
            hintText: '输入消息，Enter 发送 · 支持剪贴板同步',
            hintStyle: TextStyle(fontSize: 12, color: AppColors.faint),
          ),
          onSubmitted: (_) => _send(context),
        ),
        Row(children: [
          const Spacer(),
          // Flexible：窄窗时提示文字省略号，防溢出
          Flexible(child: Text(online ? 'Enter 发送 · 文件走断点续传 · 剪贴板自动同步' : '设备离线，会话暂不可用',
              style: TextStyle(fontSize: 10, color: AppColors.faint), maxLines: 1, overflow: TextOverflow.ellipsis)),
          const SizedBox(width: 10),
          MouseRegion(
            cursor: online ? SystemMouseCursors.click : MouseCursor.defer,
            child: GestureDetector(
              onTap: online ? () => _send(context) : null,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 7),
                decoration: BoxDecoration(
                  color: online ? AppColors.accent : AppColors.offDot,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text('发送', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Colors.white)),
              ),
            ),
          ),
        ]),
      ]),
    );
  }

  /// 表情面板（2026-12-03 二轮）：悬浮于输入区上方（Stack Positioned 叠放，
  /// 不占布局高度）；点选 emoji 插入输入框并自动关闭面板
  Widget _buildEmoPanel() {
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: AppColors.panel2,
        border: Border.all(color: AppColors.line),
        borderRadius: BorderRadius.circular(12),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: .12), offset: const Offset(0, 4), blurRadius: 12)],
      ),
      child: Wrap(
        spacing: 4, runSpacing: 4,
        children: [
          for (final e in emos)
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () {
                  // 插入输入框 + 自动关闭面板（2026-12-03 二轮交互口径）
                  inputCtl.text = inputCtl.text + e;
                  inputCtl.selection = TextSelection.collapsed(offset: inputCtl.text.length);
                  setState(() => widget.state.emoOpen = false);
                },
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Text(e, style: const TextStyle(fontSize: 19)),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 工具按钮：Material 标准图标 16px，28px 命中区（原自绘 17px/30px 渲染模糊）
  Widget _tool(IconData icon, {bool on = false, required bool enabled, VoidCallback? onTap}) {
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      child: GestureDetector(
        onTap: enabled ? onTap : null,
        child: Container(
          width: 28, height: 28,
          decoration: BoxDecoration(
            color: on && enabled ? AppColors.accentBg : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Icon(icon, size: 16, color: enabled ? (on ? AppColors.accent : AppColors.dim) : AppColors.offDot),
        ),
      ),
    );
  }

  /// 发送文件（批次② AC-3）：file_selector 选择 → 气泡先建 → sendFile await 收敛。
  /// fsSend 阻塞至传输完成才返回，进度/完成经事件流回填（jobId 首事件绑定）
  Future<void> _sendFile() async {
    final st = widget.state;
    final file = await openFile();
    if (file == null || !mounted) return;
    final path = file.path;
    final name = path.split('/').last;
    try {
      // 文件记录点只记元数据（文件名 + 字节数），文件内容严禁入日志
      final bytes = await File(path).length();
      await st.addLiveMsg(
          target,
          ChatMsg(
              k: 'file', dir: 'out', name: name, size: fmtBytes(bytes), pct: 0, done: false, t: _now()));
      st.logger.user('file.send', fields: {'peer': target, 'name': name, 'bytes': bytes});
      await st.repo.sendFile(target, path);
      // sendFile 返回 = 传输收敛（进度/失败经事件流回填气泡）
      st.logger.user('file.send.done', fields: {'peer': target, 'name': name});
    } catch (e) {
      // 拨号失败 / 对端软限拒绝等无事件路径：气泡标记中断 + 原因提示
      st.logger.warn('fs', '发送失败：$e', fields: {'peer': target, 'name': name});
      if (!mounted) return;
      showAppToast(context, '发送失败：$e');
      final msgs = st.msgsOf(target);
      for (var i = msgs.length - 1; i >= 0; i--) {
        final m = msgs[i];
        if (m.k == 'file' && m.dir == 'out' && m.name == name && m.done == false) {
          msgs[i] = m.copyWith(done: true);
          break;
        }
      }
      st.commit();
      st.saveHistory(target);
    }
  }

  /// 录音按钮：按住录音手势（Listener 直收指针事件，不经手势竞技场——
  /// down 开始录音后 move/up 仍派发给 down 时命中链上的本按钮）。
  /// 录音中图标高亮；disabled 样式与 _tool 对齐
  Widget _micTool(bool enabled) {
    return Listener(
      onPointerDown: enabled && !_recording ? (e) => _startRec() : null,
      onPointerMove: _recording
          ? (e) {
              // 上滑超 60px 进入取消态（localPosition 相对按钮，向上为负）
              if (e.localPosition.dy < -60 && !_recCancel) setState(() => _recCancel = true);
            }
          : null,
      onPointerUp: _recording ? (e) => _finishRec() : null,
      onPointerCancel: _recording ? (e) => _finishRec() : null,
      child: Container(
        width: 28, height: 28,
        decoration: BoxDecoration(
          color: _recording ? AppColors.accentBg : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Icon(
          Icons.mic_none,
          size: 16,
          color: _recording ? AppColors.accent : (enabled ? AppColors.dim : AppColors.offDot),
        ),
      ),
    );
  }

  /// 录音提示条：录制状态 + 计时 + 实时波形（降采样视图 ≤32 根）
  Widget _recBar() {
    final c = _recCancel ? Colors.red.shade700 : AppColors.accent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: _recCancel ? Colors.red.withValues(alpha: .08) : AppColors.accentBg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(children: [
        Icon(_recCancel ? Icons.cancel_outlined : Icons.fiber_manual_record, size: 12, color: c),
        const SizedBox(width: 8),
        Text(_recCancel ? '松手取消录音' : '松手发送 · 上滑取消',
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: c)),
        const Spacer(),
        _wave(_recWave.isEmpty ? [0] : _downsample(_recWave, 32), c),
        const SizedBox(width: 10),
        Text('$_recSecs″', style: mono(11, color: c)),
      ]),
    );
  }

  /// 开始录音（按住 mic）：权限检查 → wav 16k mono 落盘 voice-out/ →
  /// 1s 计时（60s 上限自动发送）+ 250ms 振幅采样（dB -60..0 → 0-9）
  Future<void> _startRec() async {
    if (_recording) return;
    final st = widget.state;
    final rec = AudioRecorder();
    // 麦克风权限：macOS 首次弹系统授权框；拒绝则提示去系统设置
    if (!await rec.hasPermission()) {
      await rec.dispose();
      if (mounted) showAppToast(context, '未获麦克风权限，请在系统设置中允许');
      return;
    }
    // 录音输出须持久化（历史气泡存 path，重启后播放有效）：dataDir/voice-out/
    String dir;
    try {
      dir = '${await st.repo.dataDir()}${Platform.pathSeparator}voice-out';
    } catch (e) {
      await rec.dispose();
      if (mounted) showAppToast(context, '基座未加载，无法录音');
      return;
    }
    try {
      await Directory(dir).create(recursive: true);
      final out =
          '$dir${Platform.pathSeparator}voice-${DateTime.now().millisecondsSinceEpoch}.wav';
      await rec.start(
          const RecordConfig(encoder: AudioEncoder.wav, sampleRate: 16000, numChannels: 1),
          path: out);
      _recPath = out;
    } catch (e) {
      await rec.dispose();
      if (mounted) showAppToast(context, '录音启动失败：$e');
      return;
    }
    if (!mounted) {
      await rec.stop();
      await rec.dispose();
      return;
    }
    _recorder = rec;
    _recTarget = target;
    _recSecs = 0;
    _recWave = [];
    _recCancel = false;
    _recording = true;
    // 振幅采样流（~250ms）→ 0-9 归一化（只累计，不逐帧 setState 全量列表拷贝）
    _ampSub = rec.onAmplitudeChanged(const Duration(milliseconds: 250)).listen((a) {
      if (!mounted) return;
      final lvl = ((a.current.clamp(-60.0, 0.0) + 60) / 60 * 9.99).floor().clamp(0, 9).toDouble();
      setState(() => _recWave = [..._recWave, lvl]);
    });
    _recTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      setState(() => _recSecs++);
      if (_recSecs >= 60) _finishRec(); // 60s 上限：自动按已录内容发送
    });
    setState(() {});
  }

  /// 结束录音（松手）：cancel 态 / <1s 丢弃；否则发送。
  /// 会话用 _recTarget 快照（录音中切换会话不串发）；失败 toast 对齐 _send 口径
  Future<void> _finishRec() async {
    final rec = _recorder;
    final path = _recPath;
    final tgt = _recTarget ?? target;
    final cancel = _recCancel;
    final secs = _recSecs;
    final wave = _recWave;
    _recorder = null;
    _recPath = null;
    _recTarget = null;
    _recTimer?.cancel();
    _recTimer = null;
    await _ampSub?.cancel();
    _ampSub = null;
    if (!mounted) {
      try { await rec?.stop(); await rec?.dispose(); } catch (_) {}
      return;
    }
    setState(() {
      _recording = false;
      _recCancel = false;
    });
    if (rec == null || path == null) return;
    String p = path;
    try { p = await rec.stop() ?? path; } catch (_) {}
    try { await rec.dispose(); } catch (_) {}
    // 取消 / 过短（<1s）丢弃并清理录音文件
    if (cancel || secs < 1) {
      try { final f = File(p); if (await f.exists()) await f.delete(); } catch (_) {}
      return;
    }
    final st = widget.state;
    try {
      // 发送端本地直落 out 气泡（chat_send_voice 不回显，同 _send 口径）
      await st.addLiveMsg(tgt,
          ChatMsg(k: 'voice', dir: 'out', sec: secs, wave: wave, path: p, t: _now()));
      st.logger.user('msg.voice.send', fields: {'peer': tgt, 'secs': secs});
      await st.repo.sendChatVoice(tgt, p, secs, [for (final w in wave) w.round()]);
    } catch (e) {
      st.logger.warn('chat', '语音发送失败：$e', fields: {'peer': tgt});
      if (mounted) showAppToast(context, '发送失败：$e');
    }
  }

  /// 播放/暂停语音气泡：单 AudioPlayer 实例，_playingPath 定位当前项；
  /// 文件缺失（对端未发/本地清理）toast 引导，不造占位数据
  Future<void> _playVoice(ChatMsg m) async {
    final path = m.path;
    if (path == null || !await File(path).exists()) {
      if (mounted) showAppToast(context, '语音文件不存在或已清理');
      return;
    }
    if (_playingPath == path) {
      // 再点暂停 → 复位
      await _player.stop();
      if (mounted) setState(() => _playingPath = null);
      return;
    }
    try {
      await _player.stop();
      if (!mounted) return;
      setState(() => _playingPath = path);
      await _player.play(DeviceFileSource(path));
      // 播完由 onPlayerStateChanged 订阅复位；此处兜底（异常中断未发 completed）
      if (mounted && _playingPath == path) setState(() => _playingPath = null);
    } catch (_) {
      if (mounted) {
        setState(() => _playingPath = null);
        showAppToast(context, '播放失败');
      }
    }
  }

  /// 波形降采样（协议 wave ≤32 项；均匀取点）
  List<double> _downsample(List<double> w, int n) {
    if (w.length <= n) return w;
    return [for (var i = 0; i < n; i++) w[(i * w.length / n).floor()]];
  }

  /// 屏幕共享开关（批次③ AC-4 / 决议 4）：未共享 → 档位选择弹窗 → castProvide；
  /// 共享中 → castStop（双端停止：既有观众会话退出，ViewerLeft 经事件桥 toast）
  Future<void> _toggleCast() async {
    final st = widget.state;
    if (st.castSharing) {
      try {
        await st.repo.castStop();
        // 屏幕共享记录点（spec：起止可追溯）
        st.logger.user('cast.stop');
        st.castSharing = false;
        st.commit();
      } catch (e) {
        st.logger.warn('cast', '停止共享失败：$e');
        if (mounted) showAppToast(context, '停止共享失败：$e');
      }
      return;
    }
    // 档位三档（决议 1）+ 多屏选屏：确认后才开启采集（macOS 首次触发 TCC 屏幕录制授权）
    final picked = await showAppDialog<(int, int?)>(context, builder: (_) => const _CastTierDlg());
    if (picked == null || !mounted) return;
    final (tier, screenId) = picked;
    try {
      await st.repo.castProvide(tier, screenId: screenId);
      st.logger.user('cast.start', fields: {'tier': tier, 'screen': screenId});
      if (!mounted) return; // 跨 async gap：采集开启后页面可能已卸载
      st.castSharing = true;
      st.commit();
      showAppToast(context, '屏幕共享已开启 · 观众接入将弹窗提示');
    } catch (e) {
      st.logger.warn('cast', '共享失败：$e', fields: {'tier': tier});
      if (mounted) showAppToast(context, '共享失败：$e');
    }
  }

  /// 观看对端屏幕（批次③ AC-4）：castWatch → 渲染窗（帧流 Image.memory + raf 节流）。
  /// Gate allow 直接可看（决议 4：无请求-同意信令）；渲染窗内部处理停止/断流关窗
  Future<void> _watchPeer() async {
    final st = widget.state;
    try {
      await st.repo.castWatch(target);
      // 屏幕共享观看记录点：只记对端设备代码
      st.logger.user('cast.watch', fields: {'peer': target});
    } catch (e) {
      st.logger.warn('cast', '观看失败：$e', fields: {'peer': target});
      if (mounted) showAppToast(context, '观看失败：$e');
      return;
    }
    if (!mounted) return;
    await openWatchWindow(context, st, target);
  }

  Future<void> _send(BuildContext context) async {
    final st = widget.state;
    final v = inputCtl.text.trim();
    if (v.isEmpty) return showAppToast(context, '输入内容为空');
    inputCtl.clear();
    setState(() => st.emoOpen = false);
    try {
      await st.repo.sendChat(target, v);
      // 会话收发记录点（spec：只记元数据，消息正文严禁入日志）
      st.logger.user('msg.send', fields: {'peer': target});
      // 本地直落 out 气泡（chat_send 不回显，发送端不经事件流）
      await st.addLiveMsg(target, ChatMsg(k: 'text', dir: 'out', tx: v, t: _now()));
    } catch (e) {
      st.logger.warn('chat', '消息发送失败：$e', fields: {'peer': target});
      if (context.mounted) showAppToast(context, '发送失败：$e');
    }
  }

  String _now() {
    final n = DateTime.now();
    return '${n.hour.toString().padLeft(2, '0')}:${n.minute.toString().padLeft(2, '0')}';
  }
}

/// 档位 + 选屏弹窗（决议 1 三档：0=480p@10 / 1=720p@15 / 2=1080p@15；
/// 多屏时追加"共享屏幕"下拉——单屏/枚举失败隐藏字段）
class _CastTierDlg extends StatefulWidget {
  const _CastTierDlg();
  @override
  State<_CastTierDlg> createState() => _CastTierDlgState();
}

class _CastTierDlgState extends State<_CastTierDlg> {
  int tier = 1; // 默认 720p@15（决议 1）
  int? screenId; // 目标显示器 id（repo.castScreens 返回；null=第一台）
  List<fab.ScreenDto> screens = const [];
  String? screensErr; // 枚举失败提示（不阻塞档位选择，提交时按 null 兜底）

  @override
  void initState() {
    super.initState();
    fab.castScreens().then((v) {
      if (!mounted) return;
      setState(() {
        screens = v;
        // 多屏默认主屏（无主屏标记取第一台）
        if (v.length > 1) screenId = v.firstWhere((s) => s.primary, orElse: () => v.first).id;
      });
    }).catchError((Object e) => mounted ? setState(() => screensErr = '$e') : null);
  }

  @override
  Widget build(BuildContext context) {
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      DlgHead('开启屏幕共享',
          desc: '本机画面将以所选档位实时推流；持有 Gate allow 的设备可直接观看（无请求-同意信令）。观众接入/断开会弹窗提示。'),
      DlgField(
          '画面档位',
          AppSelect<int>(
            value: tier,
            items: const [
              (0, '流畅 480p @10fps'),
              (1, '均衡 720p @15fps'),
              (2, '清晰 1080p @15fps'),
            ],
            onChanged: (v) => setState(() => tier = v ?? 1),
          )),
      // 多屏选屏（单屏不显示；显示器断开时采集循环 fail-fast 经 ProviderError 上抛）
      if (screens.length > 1)
        DlgField(
            '共享屏幕',
            AppSelect<int>(
              // screenId 默认主屏已置位；枚举刷新后指向已移除显示器时兜底第一台
              value: screenId ?? screens.first.id,
              items: [
                for (final s in screens)
                  (s.id, '${s.primary ? '主屏 · ' : ''}${s.name} ${s.width}×${s.height}'),
              ],
              onChanged: (v) => setState(() => screenId = v),
            )),
      if (screensErr != null)
        Padding(padding: const EdgeInsets.only(top: 4), child: Text('屏幕枚举失败（按默认显示器共享）：$screensErr',
            style: Theme.of(context).textTheme.bodySmall)),
      const SizedBox(height: 8),
      DlgActs(
        onCancel: () => Navigator.pop(context),
        okLabel: '开始共享',
        onOk: () => Navigator.pop(context, (tier, screenId)),
      ),
    ]);
  }
}
