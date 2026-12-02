import 'dart:async';

import 'package:flutter/material.dart' hide Badge;
import 'package:flutter/services.dart';

import '../data.dart';
import '../icons.dart';
import '../main.dart' show AppState;
import '../theme.dart';
import '../widgets.dart';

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
  Timer? _ticker;
  int fileIdx = 0; // 发送文件池轮换游标
  late String target = widget.current;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(milliseconds: 900), (_) => _tickFiles());
  }

  @override
  void dispose() {
    _ticker?.cancel();
    inputCtl.dispose();
    flowCtl.dispose();
    super.dispose();
  }

  /// 文件气泡进度推进（局部刷新，避免整页重绘导致输入丢失）
  void _tickFiles() {
    var changed = false;
    for (final msgs in chatMsgs.values) {
      for (var i = 0; i < msgs.length; i++) {
        final m = msgs[i];
        if (m.k == 'file' && m.dir == 'out' && m.done == false) {
          final np = (m.pct! + 7).clamp(0, 100);
          msgs[i] = ChatMsg(k: m.k, dir: m.dir, name: m.name, size: m.size, pct: np, done: np >= 100, t: m.t);
          changed = true;
        }
      }
    }
    if (changed && mounted) setState(() {});
  }

  /// 会话清单（批次⑦接真）：demo 沿用假消息键序；Fabric 模式 = 实时对端 + 我的分组 + 连接分组
  List<String> _convKeys() {
    final st = widget.state;
    if (st.demoMode) return chatMsgs.keys.toList();
    final keys = [for (final p in st.peers) p.shortId];
    if (st.myGroup != null) keys.add('g:${st.myGroup!.id}');
    // 连接分组快照 null（G 不可达）也保留键位，元信息按离线呈现
    keys.addAll([for (final gid in st.joinedGroups.keys) 'g:$gid']);
    return keys;
  }

  /// 会话元信息（批次⑦接真）：demo 沿用 chatPeerMeta；Fabric 模式从真实快照构造。
  /// 基座无对端名称/组名承载 → 设备名=短 id 分组格式、组名=组 id（不造数据）
  ({String name, String avc, bool online, String sub}) _metaOf(String key) {
    final st = widget.state;
    if (st.demoMode) return chatPeerMeta(key);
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
          name: formatSid(key),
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
    // Fabric 空态：真实会话清单为空（无对端无分组）→ 右栏提示
    if (!widget.state.demoMode && _convKeys().isEmpty) {
      return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _buildSide(context),
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: AppColors.panel,
              border: Border(left: BorderSide(color: AppColors.line)),
            ),
            alignment: Alignment.center,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              LineIcon('inbox', size: 28, color: AppColors.faint),
              const SizedBox(height: 10),
              Text('暂无会话', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.dim)),
              const SizedBox(height: 4),
              Text('连接对端或加入分组后可发起传输', style: TextStyle(fontSize: 11, color: AppColors.faint)),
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
            border: Border(left: BorderSide(color: AppColors.line)),
          ),
          child: Column(children: [
            _buildHeader(context, meta),
            Expanded(child: _buildFlow(context, meta)),
            _buildInput(context, online),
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
          padding: const EdgeInsets.all(10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(color: AppColors.panel2, borderRadius: BorderRadius.circular(8)),
            child: Row(children: [
              LineIcon('search', size: 13, color: AppColors.faint),
              const SizedBox(width: 6),
              Expanded(
                child: TextField(
                  style: const TextStyle(fontSize: 12),
                  decoration: const InputDecoration(
                    hintText: '搜索会话',
                    border: InputBorder.none,
                    isDense: true,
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
    final msgs = chatMsgs[key] ?? const [];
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
                const SizedBox(height: 3),
                Row(children: [
                  Expanded(
                    child: Text(preview, style: TextStyle(fontSize: 11, color: AppColors.faint), maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                  const SizedBox(width: 4),
                  Container(width: 7, height: 7, decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    // 批次②接真：会话列表在线点（demo 沿用演示常量）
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
    // 批次②接真：头部在线徽章（demo 沿用演示常量）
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
        // RELAY 徽标（批次⑦接真）：demo 沿用原型恒显；Fabric 设备按 via_relay 快照，分组会话不显示
        if (widget.state.demoMode || (!target.startsWith('g:') && widget.state.peers.any((p) => p.shortId == target && p.viaRelay)))
          Badge('RELAY', kind: 'relay'),
        const Spacer(),
        Flexible(child: Text(target.startsWith('g:') ? target.substring(2) : target, style: mono(10.5, color: AppColors.faint), maxLines: 1, overflow: TextOverflow.ellipsis)),
      ]),
    );
  }

  /// 消息流（气泡：sys/file/clip/voice/emo/text）
  Widget _buildFlow(BuildContext context, meta) {
    final msgs = chatMsgs[target] ?? const [];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (flowCtl.hasClients) flowCtl.jumpTo(flowCtl.position.maxScrollExtent);
    });
    return Container(
      color: AppColors.chatFlow,
      child: Column(children: [
        // 演示断层一标注（AC-7）：消息面尚未接通基座，气泡内容为原型假数据
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(color: AppColors.panel, border: Border(bottom: BorderSide(color: AppColors.line))),
          child: Row(children: [
            const Badge('演示', kind: 'offb'),
            const SizedBox(width: 6),
            Expanded(child: Text('消息收发为原型演示数据（尚未接通基座消息面）', style: TextStyle(fontSize: 10.5, color: AppColors.faint), maxLines: 1, overflow: TextOverflow.ellipsis)),
          ]),
        ),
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
        inner = Row(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 26, height: 26,
            decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: sub)),
            child: Icon(Icons.play_arrow_rounded, size: 16, color: fg),
          ),
          const SizedBox(width: 8),
          Text('${m.sec}″', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: fg)),
          const SizedBox(width: 8),
          _wave(m.wave!, fg),
        ]);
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
            Text(m.done! ? '已完成' : '传输中 ${m.pct}% · 断点续传待命', style: TextStyle(fontSize: 10, color: sub)),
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

  /// 输入区：工具行（表情/文件/语音）+ 多行输入 + 发送；离线时禁用
  Widget _buildInput(BuildContext context, bool online) {
    final st = widget.state;
    return Container(
      decoration: BoxDecoration(
        color: AppColors.panel,
        border: Border(top: BorderSide(color: AppColors.line)),
      ),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Column(children: [
            Row(children: [
              _tool('emo', on: st.emoOpen, enabled: online, onTap: () => setState(() => st.emoOpen = !st.emoOpen)),
              const SizedBox(width: 6),
              _tool('file', enabled: online, onTap: _sendFile),
              const SizedBox(width: 6),
              _tool('mic', enabled: online, onTap: _sendVoice),
              const Spacer(),
              if (!online) const Badge('离线 · 不可用', kind: 'offb'),
            ]),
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
          // 表情面板：悬浮于输入区上方，连续点选不关闭
          if (st.emoOpen)
            Positioned(
              right: 14,
              bottom: 108,
              child: Container(
                width: 260,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.panel,
                  border: Border.all(color: AppColors.line),
                  borderRadius: BorderRadius.circular(14),
                  boxShadow: shadowH,
                ),
                child: Wrap(
                  spacing: 4, runSpacing: 4,
                  children: [
                    for (final e in emos)
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: () {
                            // 连续点选不关闭面板（原型交互口径）
                            inputCtl.text = inputCtl.text + e;
                            inputCtl.selection = TextSelection.collapsed(offset: inputCtl.text.length);
                          },
                          child: Padding(
                            padding: const EdgeInsets.all(6),
                            child: Text(e, style: const TextStyle(fontSize: 19)),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _tool(String icon, {bool on = false, required bool enabled, VoidCallback? onTap}) {
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      child: GestureDetector(
        onTap: enabled ? onTap : null,
        child: Container(
          width: 30, height: 30,
          decoration: BoxDecoration(
            color: on && enabled ? AppColors.accentBg : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: LineIcon(icon, size: 17, color: enabled ? (on ? AppColors.accent : AppColors.dim) : AppColors.offDot),
        ),
      ),
    );
  }

  /// 发送文件（假池轮取）+ 语音（随机波形）
  void _sendFile() {
    final f = filePool[fileIdx++ % filePool.length];
    _append(ChatMsg(k: 'file', dir: 'out', name: f.$1, size: f.$2, pct: 8, done: false, t: _now()));
  }

  void _sendVoice() {
    final wave = [for (var i = 0; i < 14; i++) 0.3 + (i * 37 % 60) / 100];
    _append(ChatMsg(k: 'voice', dir: 'out', sec: 3 + fileIdx % 7, wave: wave, t: _now()));
  }

  void _send(BuildContext context) {
    final v = inputCtl.text.trim();
    if (v.isEmpty) return showAppToast(context, '输入内容为空');
    _append(ChatMsg(k: 'text', dir: 'out', tx: v, t: _now()));
    inputCtl.clear();
    setState(() => widget.state.emoOpen = false);
  }

  void _append(ChatMsg m) {
    chatMsgs.putIfAbsent(target, () => []).add(m);
    setState(() {});
  }

  String _now() {
    final n = DateTime.now();
    return '${n.hour.toString().padLeft(2, '0')}:${n.minute.toString().padLeft(2, '0')}';
  }
}
