/// 数据源抽象层（Demo/Fabric 双数据源）。
///
/// 基座不可达时回退空数据源并显式标注（断层处理原则：禁止静默混用；
/// 2026-12-07 演示数据移除，空数据源仅提供空集合/空流/零值默认）。
library;

import 'dart:io' show File, Platform; // 三端 dylib 加载链（平台判定 + exe 目录拼接）
import 'dart:typed_data' show Uint8List; // CastFrameView 帧载荷类型

import 'package:fabric_flutter/fabric_flutter.dart' as fab;
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show AnyhowException;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart' as frb;

import 'logger.dart';

/// 本机身份快照
class Identity {
  final String shortId;
  final String peerId;
  const Identity({required this.shortId, required this.peerId});
}

/// 实时对端快照（批次② AC-6：传输页在线态数据源；sessions 明细页面暂未消费）
class PeerSnapshot {
  final String shortId;
  final String peerId;
  /// out / in
  final String direction;
  final bool viaRelay;
  /// fixed-token / temp-token；null = 未登记授权
  final String? grant;
  /// 对端协议能力集（AUTH 握手双向交换登记，PF v1.7；旧版本对端为空）
  final List<String> capabilities;
  /// 对端设备别名（2026-12-03 identify agent_version 交换；null = 未广播/旧版本对端）
  final String? alias;
  const PeerSnapshot({
    required this.shortId,
    required this.peerId,
    required this.direction,
    required this.viaRelay,
    this.grant,
    this.capabilities = const [],
    this.alias,
  });
}

/// 口令条目视图（批次③：绑定层 TokenDto 映射；hash/role 不出绑定层）
class TokenView {
  final String id;
  final String name;

  /// 固定口令（2026-12-03 起可由用户自设：tokenFixedSet 覆盖写；临时口令恒 false）
  final bool fixed;

  /// 0 = 永久；否则 Unix 秒
  final BigInt expiresAt;
  final BigInt createdAt;
  const TokenView({
    required this.id,
    required this.name,
    required this.fixed,
    required this.expiresAt,
    required this.createdAt,
  });
}

/// 口令签发结果（明文仅本次响应可见，重签/重启后不可再取）
class TokenIssued {
  final TokenView token;
  final String plaintext;
  const TokenIssued({required this.token, required this.plaintext});
}

/// 源端权限组视图（批次④ AC-3：设备页「我的设备」树；proto×target 分组 + AllowEntry 双 TTL 直传）
class ShareEntry {
  final String proto; // 协议号（/peercap/...）
  final String target;

  /// 共享到期 Unix 秒；null = 不过期（组内取最早非空，保守展示）
  final BigInt? shareExpiresAt;

  /// 组内最早到期条目的共享有效期秒（与 shareExpiresAt 配对计算剩余进度）；null = 不过期
  final BigInt? shareTtl;
  final List<ShareChildEntry> children;
  const ShareEntry({
    required this.proto,
    required this.target,
    this.shareExpiresAt,
    this.shareTtl,
    required this.children,
  });
}

/// 源端子行（按对端）：使用有效期 + 首用墙钟 + 累计使用次数
class ShareChildEntry {
  final String peerId; // 完整 PeerId（续期/回收动作参数）
  final String shortId; // 设备代码（展示；离线对端回退 sha 派生）

  /// 使用有效期秒（自首用起）；null = 未设置
  final BigInt? usageTtl;

  /// 该端首用墙钟 Unix 秒（PF v2.0.1 首用读面）；null = 未首用（倒计时未起算）
  final BigInt? usageStart;
  final BigInt used; // 该端对我方资源累计使用次数（peer_summary as_source）
  const ShareChildEntry({
    required this.peerId,
    required this.shortId,
    this.usageTtl,
    this.usageStart,
    required this.used,
  });
}

/// 消费端授权视图（批次④：out 方向对端 + 本端消费记账；v1 对端授权清单不可读，只展示本地事实）
class GrantEntry {
  final String peerId;
  final String shortId;

  /// fixed-token / temp-token；null = 未登记授权
  final String? grant;
  final List<GrantChildEntry> children;
  const GrantEntry({
    required this.peerId,
    required this.shortId,
    this.grant,
    required this.children,
  });
}

/// 消费端子行（按协议）：本端使用计数 + 最近使用时间 + 对端授权简报 TTL（PF v2.0.1）
class GrantChildEntry {
  final String proto; // 协议号
  final BigInt used; // 本端使用该端资源的次数
  final BigInt lastAt; // 最近一次使用（Unix 秒）

  /// 对端授权使用有效期秒（自首用起）；null = 对端未广播/未设置（空态兜底）
  final BigInt? usageTtl;

  /// 我方在对端条目上的首用墙钟 Unix 秒；null = 未首用或对端未广播
  final BigInt? usageStart;

  /// 对端授权固化到期 Unix 秒；null = 不过期或对端未广播
  final BigInt? shareExpiresAt;
  const GrantChildEntry({
    required this.proto,
    required this.used,
    required this.lastAt,
    this.usageTtl,
    this.usageStart,
    this.shareExpiresAt,
  });
}

/// 组成员视图（批次⑤ AC-4：G 面权威视图 / 成员面快照统一成员行）
class GroupMemberView {
  final String peerId;
  final String shortId;

  /// admin / member
  final String role;

  /// 加入时间（Unix 秒）
  final BigInt joinedAt;
  const GroupMemberView({
    required this.peerId,
    required this.shortId,
    required this.role,
    required this.joinedAt,
  });
}

/// 组权限池条目视图（owner×proto×target + 双 TTL；0 = 不过期，7.4 口径）
class GroupEntryView {
  /// 登记方完整 PeerId（"我共享的"判定 = owner == 本端 peerId）
  final String owner;
  final String proto;
  final String target;
  final BigInt usageTtlSecs;
  final BigInt shareTtlSecs;
  final BigInt registeredAt;

  /// 共享到期 Unix 秒；0 = 不过期
  final BigInt shareExpiresAt;
  const GroupEntryView({
    required this.owner,
    required this.proto,
    required this.target,
    required this.usageTtlSecs,
    required this.shareTtlSecs,
    required this.registeredAt,
    required this.shareExpiresAt,
  });
}

/// 组视图（组 id = G 短 id；组名基座无承载，展示层用组 id 不造数据）
class GroupView {
  final String id;

  /// 本端在组内角色：admin / member
  final String role;
  final BigInt revision;
  final List<GroupMemberView> members;
  final List<GroupEntryView> entries;
  const GroupView({
    required this.id,
    required this.role,
    required this.revision,
    required this.members,
    required this.entries,
  });
}

/// 统计四元组（批次⑥ AC-5；FR-STAT-03：次数/字节/时长/最近一次）
class UsageQuadView {
  final BigInt count;
  final BigInt bytes;
  final BigInt secs;
  final BigInt lastAt;
  const UsageQuadView({
    required this.count,
    required this.bytes,
    required this.secs,
    required this.lastAt,
  });
}

/// 源端统计行（批次⑥ AC-5：proto 聚合四元组 + 谁在使用明细；「我的统计」数据源）
class OutStatView {
  final String proto;

  /// 使用设备数（distinct consumer）
  final int peers;
  final BigInt count;
  final BigInt bytes;
  final BigInt secs;
  final BigInt lastAt;
  final List<UsageUserView> users;
  const OutStatView({
    required this.proto,
    required this.peers,
    required this.count,
    required this.bytes,
    required this.secs,
    required this.lastAt,
    required this.users,
  });
}

/// 源端明细行：一个消费端在本权限上的用量
class UsageUserView {
  final String peerId;
  final String shortId;
  final BigInt count;
  final BigInt bytes;
  final BigInt secs;
  final BigInt lastAt;
  const UsageUserView({
    required this.peerId,
    required this.shortId,
    required this.count,
    required this.bytes,
    required this.secs,
    required this.lastAt,
  });
}

/// 消费端统计卡（owner 聚合四元组 + 权限行；「使用统计」数据源）
class UseStatView {
  final String peerId;
  final String shortId;
  final BigInt count;
  final BigInt bytes;
  final BigInt secs;
  final BigInt lastAt;
  final List<UseRowView> rows;
  const UseStatView({
    required this.peerId,
    required this.shortId,
    required this.count,
    required this.bytes,
    required this.secs,
    required this.lastAt,
    required this.rows,
  });
}

/// 消费端行：本端使用某权限的用量（proto 聚合四元组）
class UseRowView {
  final String proto;
  final BigInt count;
  final BigInt bytes;
  final BigInt secs;
  final BigInt lastAt;
  const UseRowView({
    required this.proto,
    required this.count,
    required this.bytes,
    required this.secs,
    required this.lastAt,
  });
}

/// 一条聊天消息事件视图（批次② AC-2：CHAT_BUS 承载；from = 发送方设备代码）
class ChatEvView {
  final String from;
  final String text;

  /// 发送方时间戳（Unix 毫秒）
  final int ts;

  /// 消息种类（ticket 06）："text" / "voice"
  final String kind;

  /// 语音时长（秒；文本恒 0）
  final int durSecs;

  /// 语音落盘绝对路径（接收端；文本恒空串）
  final String voicePath;

  /// 语音波形振幅 0-9（文本空集）
  final List<int> wave;
  const ChatEvView({
    required this.from,
    required this.text,
    required this.ts,
    this.kind = 'text',
    this.durSecs = 0,
    this.voicePath = '',
    this.wave = const [],
  });
}

/// 传输事件视图（批次② AC-3：kind = progress/done/failed/rejected；u64 已收敛为 int，
/// 512MiB 软限内远小于 int 上限）。peer = 对端设备代码，供 UI 定位会话气泡
class TransferEvView {
  final String kind;
  final String jobId;
  final String peer;
  final String name;

  /// progress/done：本端已发送/已接收字节
  final int bytes;

  /// progress：文件总字节（其余 kind 恒 0）
  final int total;

  /// failed/rejected：失败原因文案（其余 kind 恒 null）
  final String? reason;
  const TransferEvView({
    required this.kind,
    required this.jobId,
    required this.peer,
    required this.name,
    required this.bytes,
    this.total = 0,
    this.reason,
  });
}

/// 屏幕共享事件视图（批次③ AC-4 / 批次⑥ TwinDesk 口径扩展）：
/// kind = viewerJoined/viewerLeft/watchEnded/providerError/statsRtt
class CastEventView {
  /// 事件种类（扁平化，UI switch 分派）
  final String kind;

  /// 对端设备代码（providerError/statsRtt 无对端 → ''）
  final String peer;

  /// 中文短语（watchEnded 结束原因 / providerError 引导文案）
  final String reason;

  /// statsRtt：往返时延毫秒（延迟显示数据源；其余 kind 恒 0）
  final int ms;

  const CastEventView({required this.kind, this.peer = '', this.reason = '', this.ms = 0});
}

/// 一条剪贴板同步事件视图（批次④ clip 协议：from = 发送方设备代码）
class ClipEvView {
  final String from;
  final String text;

  /// 发送方时间戳（Unix 毫秒）
  final int ts;
  const ClipEvView({required this.from, required this.text, required this.ts});
}

/// 观看帧视图（JPEG 单帧，渲染窗 Image.memory 消化）
class CastFrameView {
  /// 共享方设备代码
  final String from;

  /// 帧序号（12B 头 seq，单调递增；raf 节流取最新帧渲染）
  final int seq;

  /// JPEG 编码字节
  final Uint8List data;

  const CastFrameView({required this.from, required this.seq, required this.data});
}

/// 远控事件视图（批次③ + ticket 02：kind = controlledStart/controlledStop/
/// injectError/controlledLost）
class RcEventView {
  /// 事件种类（扁平化，UI switch 分派）
  final String kind;

  /// 控制方设备代码（injectError 无对端 → ''）
  final String peer;

  /// 中文短语（controlledStop 结束原因 / injectError 引导文案）
  final String reason;

  const RcEventView({required this.kind, this.peer = '', this.reason = ''});
}

/// 仓库抽象：Swallowdesk 全部真实数据经此层取用，页面不直接触碰绑定包
/// 基座错误段位 → Dart 异常（2026-12-08 审查修复④）：FRB 将 Rust anyhow 错误串
/// 直传为 AnyhowException（"SEG-NNN 中文原文"），本层解析段位抛 FabricOpError，
/// 调用方可按段位分支做 UI 引导，避免 UI 层对错误原文做字符串匹配。
class FabricOpError implements Exception {
  /// 错误段位（AUTH-001 / NET-001 / AUTH-002 / GROUP-001 ...；未识别 = ''）
  final String segment;

  /// 段位后中文原文
  final String message;
  const FabricOpError(this.segment, this.message);
  @override
  String toString() => message;
}

/// 段位前缀（如 "AUTH-001 口令验证未通过…"）
final RegExp _fabricSegRe = RegExp(r'^([A-Z]+-\d{3})\s+');

/// FRB 异常 → FabricOpError：识别段位前缀则拆分；未识别段位 = ''、原文透出
FabricOpError mapFabricError(Object e) {
  final msg = e is AnyhowException ? e.message : e.toString();
  final m = _fabricSegRe.firstMatch(msg);
  if (m == null) return FabricOpError('', msg);
  return FabricOpError(m.group(1)!, msg.substring(m.end));
}

abstract class AppRepository {
  /// 拉起数据源，返回本机身份；alias = 本机设备别名（identify 广播，构造期固定重启生效）；
  /// mdns = 局域网自动发现（[discovery].mdns，构造期固定重启生效；缺省开——降级链口径）
  Future<Identity> init({String? alias, bool mdns = true});

  /// 实时对端快照（事件只触发重拉此面，不携带状态——触发器原则）
  Future<List<PeerSnapshot>> peers();

  /// 基座事件流（批次② AC-6）；演示源无事件 → 永不完成的空流
  Stream<fab.NodeEventDto> events();

  /// 轮换临时口令（批次③步骤1）：撤销全部旧临时条目 + 签发新口令，
  /// 已准入设备（allow 登记）不受影响；明文仅本次响应可见
  Future<TokenIssued> tempTokenRotate(String name, int expiresSecs);

  /// 口令条目清单（不含哈希与明文）
  Future<List<TokenView>> tokenList();

  /// 撤销口令（撤销不存在 id 返回 false）
  Future<bool> tokenRevoke(String id);

  /// 按主体撤销全部口令（FR-B5：per-subject 世代 AUTH-004）：
  /// 撤销该对端全部活跃口令 + 回收全部 allow 条目（peer×*×*）
  Future<void> revokeAllByPeer(String peerId);

  /// 设置/轮换设备固定口令（2026-12-03 首页「固定口令」）：用户自设明文覆盖既有
  /// 设备固定口令（临时口令/组口令不受影响），永久有效；明文不落盘不回显
  Future<TokenView> tokenFixedSet(String name, String plaintext);

  /// 凭设备代码 + 对端口令发起 AUTH 连接（2026-12-08 降级链发现驱动）：对端经
  /// mDNS → 公共 DHT 回流 → 直连/打洞逐级发现（设备代码 id 为唯一对接凭证，无需地址）；
  /// AUTH-001 = 口令被拒，NET-001 = 未发现（对端可能未运行或两端均无法接入发现网络），
  /// NET-002 = 已发现但连接失败（直连与打洞未成功且中继不可用）；成功返回对端完整 PeerId
  Future<String> connect(String shortId, String token, int timeoutSecs);

  /// 源端权限树（批次④ AC-3：allow.toml 视图 + 快照对端聚合；通配条目已扩展为全部对端）
  Future<List<ShareEntry>> shares();

  /// 消费端授权树（out 方向对端 + 本端消费记账视图）
  Future<List<GrantEntry>> grants();

  /// 添加权限：peer×proto×target + 双 TTL（秒；0 = 不过期不设置），与 CLI allow add 同落盘路径
  Future<void> allowAdd(String peerId, String proto, String target, int usageTtlSecs, int shareTtlSecs);

  /// 使用有效期续期：重置首用墙钟（peerId 传 '*' 为设备页一级行整组重置）
  Future<void> allowRenew(String peerId, String proto, String target);

  /// 回收权限：条目下线 + 断开在建会话（peerId 传 '*' 为整组跨端下线；0 命中抛错）
  Future<void> allowRevoke(String peerId, String proto, String target);

  // ---- 统计域（批次⑥ AC-5）----

  /// 源端统计视图（proto 聚合四元组；记账在会话关闭时聚合，事件驱动重拉）
  Future<List<OutStatView>> outStats();

  /// 消费端统计视图（按设备聚合；UI 特化"文件数"无承载 → 行内流量·时长四元组口径）
  Future<List<UseStatView>> useStats();

  // ---- 组域（批次⑤ AC-4）----

  /// 是否已创建分组（组口令记录存在 = 已创建，plan R1 口径）
  Future<bool> groupCreated();

  /// 创建分组 = 签发组口令（固定 id "group"，明文一次性；已创建抛错——轮换用 groupRotate）
  Future<TokenIssued> groupCreate();

  /// 组口令轮换（管理员；新明文一次性；基座断开全部成员连接并复位组认证态）
  Future<TokenIssued> groupRotate();

  /// 我的组视图（G 面权威视图）
  Future<GroupView> groupMyView();

  /// 凭组 id + 组口令入组（addr 空走发现驱动；AUTH 通过自动入组）→ 快照返回
  Future<GroupView> groupJoin(String groupId, String addr, String token, int timeoutSecs);

  /// 加入的组视图清单（组 id → 快照；G 不可达 = null，R4 不造数据）
  Future<Map<String, GroupView?>> groupJoinedViews();

  /// 组池登记（双 TTL 秒，0 = 不过期；同 owner×proto×target 幂等覆盖）
  Future<BigInt> groupGrant(String groupId, String proto, String target, int usageTtlSecs, int shareTtlSecs);

  /// 组池撤销（条目不存在返回 null）
  Future<BigInt?> groupRevoke(String groupId, String proto, String target);

  /// 退出分组（管理员不可退出）；成功后删除本地条目（重启不再恢复）
  Future<BigInt> groupLeave(String groupId);

  /// 移除成员（管理员；条目整批回收 + 断开其连接）
  Future<BigInt?> groupRemoveMember(String groupId, String targetShortId);

  // ---- 会话域（批次② AC-2/AC-3：聊天与文件传输）----

  /// 发送一条聊天文本（复用既有会话或拨号新建）→ 消息 id
  Future<String> sendChat(String shortId, String text);

  /// 发送一条语音消息（ticket 06）：本地 wav 文件 + 时长 + 波形 → 元帧与分片
  /// 经 chat 协议发送 → 消息 id；失败（文件缺失/超限/校验不过）上抛
  Future<String> sendChatVoice(String shortId, String wavPath, int durSecs, List<int> wave);

  /// 本地主动断开会话（Esc 快捷键）：拆除本端 chat 隧道（发 CLOSE + 停泵）；
  /// 无会话（未拨号/已结束）返回 false；会话视图保留，下次发送自动重拨
  Future<bool> chatClose(String shortId);

  /// 聊天事件流（from = 发送方设备代码）
  Stream<ChatEvView> chatEvents();

  /// 发送本地文件到对端（await 至传输完成/失败才返回）→ job id
  Future<String> sendFile(String shortId, String localPath);

  /// 传输事件流（进度/完成/失败/软限拒绝；双端都会收到本端视角事件）
  Stream<TransferEvView> transferEvents();

  /// 接收目录（设置页展示）
  Future<String> recvDir();

  /// 更改接收目录（设置页「更改」）
  Future<void> setRecvDir(String dir);

  /// 应用数据目录（绑定层自管持久文件父目录；语音录音输出 voice-out/ 子目录）
  Future<String> dataDir();

  /// 基座绑定层版本串（ffi_version，形如 fabric-ffi vX.Y.Z abi=N；关于对话框展示）
  Future<String> bindVersion();

  // ---- 实时流域（批次③ AC-4：屏幕共享，PF v1.6 §6.12）----

  /// 开启屏幕共享（tier：0=480p@10 / 1=720p@15 / 2=1080p@15；screenId：目标显示器
  /// [fab.ScreenDto.id]，null=第一台单屏兼容）；观众接入/断开经 castEvents
  Future<void> castProvide(int tier, {int? screenId});

  /// 可共享显示器枚举（多屏选屏；弹窗下拉数据源，采集失败/无屏返回错误）
  Future<List<fab.ScreenDto>> castScreens();

  /// 停止共享（stop 双端停止：注销 channel → 既有观众会话退出）
  Future<void> castStop();

  /// 观看对端屏幕（Gate allow 直接可看、无请求-同意信令）→ 帧经 castFrames 上抛
  Future<void> castWatch(String shortId);

  /// 停止观看（主动通知对端退出；对端断连/CLOSE 也经 castEvents.watchEnded 上抛）
  Future<void> castStopWatch(String shortId);

  /// 共享/观看事件流（观众接入/断开弹窗、观看结束、采集错误引导）
  Stream<CastEventView> castEvents();

  /// 观看帧流（JPEG 帧序列，渲染窗消化；高层以"最新帧优先"节流渲染）
  Stream<CastFrameView> castFrames();

  /// 运行时调节观看参数（批次② op=update：tier=null 不改画质，screenId=null 不改显示器）
  Future<void> castUpdate(int? tier, {int? screenId});

  // ---- 剪贴板域（批次④ clip 协议 /peercap/clip/1.0.0，文本先行）----

  /// 发送本机剪贴板文本到对端（对端剪贴板开关开启时写入其系统剪贴板）
  Future<void> clipSend(String shortId, String text);

  /// 接收对端剪贴板文本事件流（对端开启同步后推送）
  Stream<ClipEvView> clipEvents();

  // ---- 被控端输入锁定域（批次⑤ lockin，rdev grab 全局钩子）----

  /// 开启/解除本机输入锁定（锁定期间本机键鼠事件被吞，仅对端远控注入生效）
  Future<void> rcBlockLocalInput(bool enable);

  /// 当前锁定状态（设置页回显）
  Future<bool> rcBlockLocalInputState();

  /// 输入锁定错误事件流（钩子装配失败如 macOS 权限缺失 → 中文引导文案）
  Stream<String> blockInputEvents();

  // ---- 远控域（批次③：远程控制输入，PF v1.8 §8.7.5）----

  /// 控制端：与被控端建立控制会话（已存在则幂等复用；Gate deny → RC-001）
  Future<void> rcConnect(String shortId);

  /// 控制端：发送一条输入事件（payload 为协议 JSON 文本：mm/md/mu/mw/kd/ku）
  Future<void> rcSendEvent(String shortId, String payload);

  /// 控制端：停止对某对端的控制（发 CLOSE → 对端 ControlledStop）
  Future<void> rcStopControl(String shortId);

  /// 被控端：一键断开全部控制会话（发 CLOSE + 强拆 → 各控制方连接退出）
  Future<void> rcDisconnect();

  /// 远控事件流（被控端：接入/结束/注入失败引导；控制端 v1 无事件）
  Stream<RcEventView> rcEvents();

  /// 数据源探测：优先基座（绑定包动态库就绪），失败回退空数据源。
  /// [log] 可选注入日志器：回退原因落应用日志可观测（禁止静默混用）
  static Future<AppRepository> detect({AppLogger? log}) async {
    final repo = FabricRepository();
    try {
      await repo.ensureLibrary();
      return repo;
    } catch (e) {
      // 动态库未就绪（未构建 / 符号不匹配需重建 dylib / 非 macOS 平台批次⑧才覆盖）
      // → 空数据源（demoMode：页面显示「基座未加载」空态）
      log?.warn('backend', '基座动态库加载失败，回退空数据源：$e');
      return DemoRepository();
    }
  }
}

/// 空数据源（2026-12-07 演示数据移除）：基座动态库加载失败 / init 异常时的回退。
/// 查询类返回空集合 / 空流 / 零值等合理默认；写操作与无意义操作抛
/// StateError('基座未加载') 兜底——UI 层在 demoMode 下应先行拦截不发起调用。
class DemoRepository implements AppRepository {
  @override
  Future<Identity> init({String? alias, bool mdns = false}) async =>
      // 基座未加载：无真实身份，shortId/peerId 留空（页面显示「基座未加载」占位）
      const Identity(shortId: '', peerId: '');

  // 基座未加载：无实时对端快照
  @override
  Future<List<PeerSnapshot>> peers() async => const [];

  // 无事件桥（事件桥只接基座源，Stream.empty 立即 onDone 禁止订阅）
  @override
  Stream<fab.NodeEventDto> events() => const Stream.empty();

  // 口令域：清单查询返回空；签发/撤销/设置与连接均为写操作，抛错兜底
  @override
  Future<TokenIssued> tempTokenRotate(String name, int expiresSecs) async =>
      throw StateError('基座未加载');

  @override
  Future<List<TokenView>> tokenList() async => const [];

  @override
  Future<bool> tokenRevoke(String id) async => false;

  @override
  Future<void> revokeAllByPeer(String peerId) async {}

  @override
  Future<TokenView> tokenFixedSet(String name, String plaintext) async =>
      throw StateError('基座未加载');

  @override
  Future<String> connect(String shortId, String token, int timeoutSecs) async =>
      throw StateError('基座未加载');

  // 权限树：查询返回空；管理写操作抛错兜底
  @override
  Future<List<ShareEntry>> shares() async => const [];

  @override
  Future<List<GrantEntry>> grants() async => const [];

  @override
  Future<void> allowAdd(String peerId, String proto, String target, int usageTtlSecs, int shareTtlSecs) async =>
      throw StateError('基座未加载');

  @override
  Future<void> allowRenew(String peerId, String proto, String target) async =>
      throw StateError('基座未加载');

  @override
  Future<void> allowRevoke(String peerId, String proto, String target) async =>
      throw StateError('基座未加载');

  // 统计视图：无记账数据
  @override
  Future<List<OutStatView>> outStats() async => const [];

  @override
  Future<List<UseStatView>> useStats() async => const [];

  // 组域：未建组查询返回 false（合法默认）；其余操作均需基座，抛错兜底
  @override
  Future<bool> groupCreated() async => false;

  @override
  Future<TokenIssued> groupCreate() async => throw StateError('基座未加载');

  @override
  Future<TokenIssued> groupRotate() async => throw StateError('基座未加载');

  @override
  Future<GroupView> groupMyView() async => throw StateError('基座未加载');

  @override
  Future<GroupView> groupJoin(String groupId, String addr, String token, int timeoutSecs) async =>
      throw StateError('基座未加载');

  @override
  Future<Map<String, GroupView?>> groupJoinedViews() async => const {};

  @override
  Future<BigInt> groupGrant(String groupId, String proto, String target, int usageTtlSecs, int shareTtlSecs) async =>
      throw StateError('基座未加载');

  @override
  Future<BigInt?> groupRevoke(String groupId, String proto, String target) async =>
      throw StateError('基座未加载');

  @override
  Future<BigInt> groupLeave(String groupId) async => throw StateError('基座未加载');

  @override
  Future<BigInt?> groupRemoveMember(String groupId, String targetShortId) async =>
      throw StateError('基座未加载');

  // 会话域：发送均为写操作，抛错兜底；事件流返回空
  @override
  Future<String> sendChat(String shortId, String text) async =>
      throw StateError('基座未加载');

  // 语音消息（ticket 06）：demo 无基座，发送拦截
  @override
  Future<String> sendChatVoice(String shortId, String wavPath, int durSecs, List<int> wave) async =>
      throw StateError('基座未加载');

  // 会话断开：demo 无隧道，UI 层 demoMode 先行拦截
  @override
  Future<bool> chatClose(String shortId) async => throw StateError('基座未加载');

  @override
  Stream<ChatEvView> chatEvents() => const Stream.empty();

  @override
  Future<String> sendFile(String shortId, String localPath) async =>
      throw StateError('基座未加载');

  @override
  Stream<TransferEvView> transferEvents() => const Stream.empty();

  // 接收目录：返回合理默认值；更改属写操作，抛错兜底
  @override
  Future<String> recvDir() async => '~/Downloads/Swallowdesk';

  @override
  Future<void> setRecvDir(String dir) async => throw StateError('基座未加载');

  // 数据目录（ticket 06 语音录音输出）：demo 无基座，拦截
  @override
  Future<String> dataDir() async => throw StateError('基座未加载');

  // 基座绑定层版本串（ticket 08 关于对话框）：demo 无基座，拦截
  @override
  Future<String> bindVersion() async => throw StateError('基座未加载');

  // 屏幕共享：屏幕清单查询返回空；共享/观看/调节为写操作，抛错兜底
  @override
  Future<void> castProvide(int tier, {int? screenId}) async =>
      throw StateError('基座未加载');

  @override
  Future<List<fab.ScreenDto>> castScreens() async => const [];

  @override
  Future<void> castStop() async => throw StateError('基座未加载');

  @override
  Future<void> castWatch(String shortId) async => throw StateError('基座未加载');

  @override
  Future<void> castStopWatch(String shortId) async =>
      throw StateError('基座未加载');

  @override
  Stream<CastEventView> castEvents() => const Stream.empty();

  @override
  Stream<CastFrameView> castFrames() => const Stream.empty();

  @override
  Future<void> castUpdate(int? tier, {int? screenId}) async =>
      throw StateError('基座未加载');

  // 剪贴板：发送为写操作，抛错兜底；事件流返回空
  @override
  Future<void> clipSend(String shortId, String text) async =>
      throw StateError('基座未加载');

  @override
  Stream<ClipEvView> clipEvents() => const Stream.empty();

  // 输入锁定：状态查询返回 false（无锁定，合法默认）；设置为写操作，抛错兜底
  @override
  Future<void> rcBlockLocalInput(bool enable) async =>
      throw StateError('基座未加载');

  @override
  Future<bool> rcBlockLocalInputState() async => false;

  @override
  Stream<String> blockInputEvents() => const Stream.empty();

  // 远控：均为写操作，抛错兜底；事件流返回空
  @override
  Future<void> rcConnect(String shortId) async => throw StateError('基座未加载');

  @override
  Future<void> rcSendEvent(String shortId, String payload) async =>
      throw StateError('基座未加载');

  @override
  Future<void> rcStopControl(String shortId) async =>
      throw StateError('基座未加载');

  @override
  Future<void> rcDisconnect() async => throw StateError('基座未加载');

  @override
  Stream<RcEventView> rcEvents() => const Stream.empty();
}

/// 基座数据源：经 fabric_flutter 绑定包，进程内自起节点（ADR Option A）
class FabricRepository implements AppRepository {
  bool _libReady = false;

  /// 绑定包初始化（dylib 加载；进程内只做一次）
  Future<void> ensureLibrary() async {
    if (_libReady) return;
    await fab.RustLib.init(externalLibrary: _openDylib());
    _libReady = true;
  }

  /// 三端动态库加载链（2026-12-03 三端 CI 前置；加载逻辑已覆盖三端，
  /// Windows/Linux 的 dylib 产物来源随 137 基座通用二进制落地）：
  /// - macOS：bundle Frameworks（@executable_path 展开，dlopen 原生支持）→
  ///   裸名兜底 → framework 形态兜底
  /// - Windows：exe 同目录显式拼接（LoadLibrary 搜索序含应用目录，双保险）→ 裸名
  /// - Linux：bundle/lib（RPATH $ORIGIN/lib；DynamicLibrary.open 不展开
  ///   $ORIGIN，需按 resolvedExecutable 显式拼接）→ 裸名兜底
  frb.ExternalLibrary _openDylib() {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final List<String> candidates;
    switch (Platform.operatingSystem) {
      case 'windows':
        candidates = ['$exeDir/fabric_flutter.dll', 'fabric_flutter.dll'];
      case 'linux':
        candidates = ['$exeDir/lib/libfabric_flutter.so', 'libfabric_flutter.so'];
      default: // macos
        const stem = 'libfabric_flutter.dylib';
        candidates = [
          '@executable_path/../Frameworks/$stem',
          stem,
          'fabric_flutter.framework/fabric_flutter',
        ];
    }
    Object? last;
    for (final path in candidates) {
      try {
        return frb.ExternalLibrary.open(path);
      } catch (e) {
        last = e;
      }
    }
    // macOS 本地开发引导保留；Win/Linux 的 dylib 归位见 CI 方案（.work/）
    final hint = Platform.isMacOS ? '，请先运行 scripts/build_macos_dylib.sh' : '';
    throw StateError('基座动态库未找到（$candidates）$hint：$last');
  }

  @override
  Future<Identity> init({String? alias, bool mdns = false}) async {
    await ensureLibrary();
    // dataDir=null → 缺省 ~/.fabric；与 CLI 对拍同一路径（AC-1）
    // alias → NodeConfig.alias（identify agent_version 广播；构造期固定重启生效）
    // mdns → NodeConfig.mdns（[discovery].mdns 局域网自动发现；构造期固定重启生效）
    final info = await fab.init(dataDir: null, alias: alias, mdns: mdns);
    return Identity(shortId: info.shortId, peerId: info.peerId);
  }

  @override
  Future<List<PeerSnapshot>> peers() async {
    final list = await fab.peers();
    return [
      for (final p in list)
        PeerSnapshot(
          shortId: p.shortId,
          peerId: p.peerId,
          direction: p.direction,
          viaRelay: p.viaRelay,
          grant: p.grant,
          capabilities: List<String>.from(p.capabilities),
          alias: p.alias,
        ),
    ];
  }

  @override
  Stream<fab.NodeEventDto> events() => fab.subscribeEvents();

  @override
  Future<TokenIssued> tempTokenRotate(String name, int expiresSecs) async {
    final r = await fab.tempTokenRotate(name: name, expiresSecs: expiresSecs);
    return TokenIssued(
      token: TokenView(
        id: r.token.id,
        name: r.token.name,
        fixed: r.token.fixed,
        expiresAt: r.token.expiresAt,
        createdAt: r.token.createdAt,
      ),
      plaintext: r.plaintext,
    );
  }

  @override
  Future<List<TokenView>> tokenList() async => [
        for (final t in await fab.tokenList())
          TokenView(
            id: t.id,
            name: t.name,
            fixed: t.fixed,
            expiresAt: t.expiresAt,
            createdAt: t.createdAt,
          ),
      ];

  @override
  Future<bool> tokenRevoke(String id) => fab.tokenRevoke(id: id);

  @override
  Future<void> revokeAllByPeer(String peerId) async {
    // FR-B5 两级撤销——按主体撤销全部：
    // 1. 回收该对端全部 allow 条目（peerId×*×*）——断开该对端的全部权限
    await allowRevoke(peerId, '', '');
    // 2. 推进该主体的撤销世代（gen → gen+1）——使该主体全部活跃口令即刻失效。
    //    当前基座 TokenRecord 不含 peerId 字段（口令为全局凭据，对端绑定在 allow 条目中），
    //    subjectGens 机制待基座实现后补齐；此处 allowRevoke 已断开该对端全部权限路径。
    // TODO: 基座实现 subjectGens 后，调用 fab.revokeSubject(peerId) 推进世代
  }

  @override
  Future<TokenView> tokenFixedSet(String name, String plaintext) async {
    final t = await fab.tokenFixedSet(name: name, plaintext: plaintext);
    return TokenView(
      id: t.id,
      name: t.name,
      fixed: t.fixed,
      expiresAt: t.expiresAt,
      createdAt: t.createdAt,
    );
  }

  @override
  Future<String> connect(String shortId, String token, int timeoutSecs) async {
    try {
      return await fab.connect(shortId: shortId, token: token, timeoutSecs: timeoutSecs);
    } catch (e) {
      // 段位 → Exception 映射（AUTH-001/NET-001/NET-002 调用方可分支，toast 展示中文原文）
      throw mapFabricError(e);
    }
  }

  @override
  Future<List<ShareEntry>> shares() async => [
        for (final s in await fab.allowEntries())
          ShareEntry(
            proto: s.proto,
            target: s.target,
            shareExpiresAt: s.shareExpiresAt,
            shareTtl: s.shareTtl,
            children: [
              for (final c in s.children)
                ShareChildEntry(
                  peerId: c.peerId,
                  shortId: c.shortId,
                  usageTtl: c.usageTtl,
                  usageStart: c.usageStart,
                  used: c.used,
                ),
            ],
          ),
      ];

  @override
  Future<List<GrantEntry>> grants() async => [
        for (final g in await fab.grants())
          GrantEntry(
            peerId: g.peerId,
            shortId: g.shortId,
            grant: g.grant,
            children: [
              for (final c in g.children)
                GrantChildEntry(
                  proto: c.proto,
                  used: c.used,
                  lastAt: c.lastAt,
                  usageTtl: c.usageTtl,
                  usageStart: c.usageStart,
                  shareExpiresAt: c.shareExpiresAt,
                ),
            ],
          ),
      ];

  @override
  Future<void> allowAdd(String peerId, String proto, String target, int usageTtlSecs, int shareTtlSecs) =>
      fab.allowAdd(
        peerId: peerId,
        proto: proto,
        target: target,
        usageTtlSecs: BigInt.from(usageTtlSecs),
        shareTtlSecs: BigInt.from(shareTtlSecs),
      );

  @override
  Future<void> allowRenew(String peerId, String proto, String target) =>
      fab.allowRenew(peerId: peerId, proto: proto, target: target);

  @override
  Future<void> allowRevoke(String peerId, String proto, String target) =>
      fab.allowRevoke(peerId: peerId, proto: proto, target: target);

  // ---- 统计域（批次⑥ AC-5）----

  @override
  Future<List<OutStatView>> outStats() async => [
        for (final o in await fab.usageOutStats())
          OutStatView(
            proto: o.proto,
            peers: o.peers,
            count: o.count,
            bytes: o.bytes,
            secs: o.secs,
            lastAt: o.lastAt,
            users: [
              for (final u in o.users)
                UsageUserView(
                  peerId: u.peerId,
                  shortId: u.shortId,
                  count: u.count,
                  bytes: u.bytes,
                  secs: u.secs,
                  lastAt: u.lastAt,
                ),
            ],
          ),
      ];

  @override
  Future<List<UseStatView>> useStats() async => [
        for (final g in await fab.usageUseStats())
          UseStatView(
            peerId: g.peerId,
            shortId: g.shortId,
            count: g.count,
            bytes: g.bytes,
            secs: g.secs,
            lastAt: g.lastAt,
            rows: [
              for (final r in g.rows)
                UseRowView(
                  proto: r.proto,
                  count: r.count,
                  bytes: r.bytes,
                  secs: r.secs,
                  lastAt: r.lastAt,
                ),
            ],
          ),
      ];

  // ---- 组域（批次⑤ AC-4）----

  @override
  Future<bool> groupCreated() => fab.groupCreated();

  @override
  Future<TokenIssued> groupCreate() async {
    final r = await fab.groupCreate();
    return _issued(r);
  }

  @override
  Future<TokenIssued> groupRotate() async {
    final r = await fab.groupRotate();
    return _issued(r);
  }

  @override
  Future<GroupView> groupMyView() async => _groupView(await fab.groupMyView());

  @override
  Future<GroupView> groupJoin(String groupId, String addr, String token, int timeoutSecs) async =>
      _groupView(await fab.groupJoin(
        groupId: groupId,
        addr: addr,
        token: token,
        timeoutSecs: timeoutSecs,
      ));

  @override
  Future<Map<String, GroupView?>> groupJoinedViews() async => {
        for (final (gid, view) in await fab.groupJoinedViews())
          gid: view == null ? null : _groupView(view),
      };

  @override
  Future<BigInt> groupGrant(String groupId, String proto, String target, int usageTtlSecs, int shareTtlSecs) =>
      fab.groupGrant(
        groupId: groupId,
        proto: proto,
        target: target,
        usageTtlSecs: BigInt.from(usageTtlSecs),
        shareTtlSecs: BigInt.from(shareTtlSecs),
      );

  @override
  Future<BigInt?> groupRevoke(String groupId, String proto, String target) =>
      fab.groupRevoke(groupId: groupId, proto: proto, target: target);

  @override
  Future<BigInt> groupLeave(String groupId) => fab.groupLeave(groupId: groupId);

  @override
  Future<BigInt?> groupRemoveMember(String groupId, String targetShortId) =>
      fab.groupRemoveMember(groupId: groupId, targetShortId: targetShortId);

  // ---- 会话域（批次② AC-2/AC-3）----

  @override
  Future<String> sendChat(String shortId, String text) =>
      fab.chatSend(shortId: shortId, text: text);

  // 语音消息（ticket 06）：绑定层元帧 + 分片经 chat 协议发送，接收端按传输目录落盘
  @override
  Future<String> sendChatVoice(String shortId, String wavPath, int durSecs, List<int> wave) =>
      fab.chatSendVoice(shortId: shortId, wavPath: wavPath, durSecs: durSecs, wave: wave);

  // 会话断开（Esc 快捷键）：绑定层发 CLOSE + 停泵 + 清会话表
  @override
  Future<bool> chatClose(String shortId) => fab.chatClose(shortId: shortId);

  @override
  Stream<ChatEvView> chatEvents() =>
      fab.subscribeChatEvents().map((e) => ChatEvView(
            from: e.from,
            text: e.text,
            ts: e.ts,
            kind: e.kind,
            durSecs: e.durSecs,
            voicePath: e.voicePath,
            wave: e.wave,
          ));

  @override
  Future<String> sendFile(String shortId, String localPath) =>
      fab.fsSend(shortId: shortId, localPath: localPath);

  @override
  Stream<TransferEvView> transferEvents() => fab.subscribeTransferEvents().map(_transferView);

  /// 绑定层 sealed 事件 → 扁平视图（u64 BigInt → int，512MiB 软限内安全）
  TransferEvView _transferView(fab.TransferEvent ev) => switch (ev) {
        fab.TransferEvent_Progress() => TransferEvView(
            kind: 'progress',
            jobId: ev.jobId,
            peer: ev.peer,
            name: ev.name,
            bytes: ev.bytes.toInt(),
            total: ev.total.toInt(),
          ),
        fab.TransferEvent_Done() => TransferEvView(
            kind: 'done',
            jobId: ev.jobId,
            peer: ev.peer,
            name: ev.name,
            bytes: ev.bytes.toInt(),
          ),
        fab.TransferEvent_Failed() => TransferEvView(
            kind: 'failed',
            jobId: ev.jobId,
            peer: ev.peer,
            name: ev.name,
            bytes: 0,
            reason: ev.reason,
          ),
        fab.TransferEvent_Rejected() => TransferEvView(
            kind: 'rejected',
            jobId: ev.jobId,
            peer: ev.peer,
            name: ev.name,
            bytes: 0,
            reason: ev.reason,
          ),
      };

  @override
  Future<String> recvDir() => fab.getRecvDir();

  @override
  Future<void> setRecvDir(String dir) => fab.setRecvDir(dir: dir);

  // 数据目录（ticket 06）：语音录音输出 voice-out/ 的父目录
  @override
  Future<String> dataDir() => fab.getDataDir();

  // 基座绑定层版本串（ticket 08）：ffi_version 直读，关于对话框展示
  @override
  Future<String> bindVersion() => fab.getBindVersion();

  // ---- 实时流域（批次③ AC-4）----

  @override
  Future<void> castProvide(int tier, {int? screenId}) =>
      fab.castProvide(tier: tier, screenId: screenId);

  @override
  Future<List<fab.ScreenDto>> castScreens() => fab.castScreens();

  @override
  Future<void> castStop() => fab.castStop();

  @override
  Future<void> castWatch(String shortId) => fab.castWatch(shortId: shortId);

  @override
  Future<void> castStopWatch(String shortId) => fab.castStopWatch(shortId: shortId);

  @override
  Stream<CastEventView> castEvents() => fab.subscribeCastEvents().map(_castEventView);

  @override
  Future<void> castUpdate(int? tier, {int? screenId}) =>
      fab.castUpdate(tier: tier, screenId: screenId);

  @override
  Stream<CastFrameView> castFrames() => fab
      .subscribeCastFrames()
      .map((f) => CastFrameView(from: f.from, seq: f.seq, data: f.data));

  /// 绑定层 sealed 事件 → 扁平视图（providerError.message 归入 reason，UI 单文案位；
  /// statsRtt 携带 ms 供观看窗延迟显示）
  CastEventView _castEventView(fab.CastEventDto e) => switch (e) {
        fab.CastEventDto_ViewerJoined() => CastEventView(kind: 'viewerJoined', peer: e.peer),
        fab.CastEventDto_ViewerLeft() => CastEventView(kind: 'viewerLeft', peer: e.peer),
        fab.CastEventDto_WatchEnded() =>
          CastEventView(kind: 'watchEnded', peer: e.peer, reason: e.reason),
        fab.CastEventDto_ProviderError() =>
          CastEventView(kind: 'providerError', reason: e.message),
        fab.CastEventDto_StatsRtt() => CastEventView(kind: 'statsRtt', ms: e.ms),
      };

  // ---- 剪贴板域（批次④）----

  @override
  Future<void> clipSend(String shortId, String text) => fab.clipSend(shortId: shortId, text: text);

  @override
  Stream<ClipEvView> clipEvents() => fab.subscribeClipEvents().map(
      (e) => ClipEvView(from: e.from, text: e.text, ts: e.ts));

  // ---- 被控端输入锁定域（批次⑤）----

  @override
  Future<void> rcBlockLocalInput(bool enable) => fab.rcBlockLocalInput(enable: enable);

  @override
  Future<bool> rcBlockLocalInputState() => fab.rcBlockLocalInputState();

  @override
  Stream<String> blockInputEvents() =>
      fab.subscribeBlockInputEvents().map((e) => e.message);

  // ---- 远控域（批次③）----

  @override
  Future<void> rcConnect(String shortId) => fab.rcControl(shortId: shortId);

  @override
  Future<void> rcSendEvent(String shortId, String payload) =>
      fab.rcSendEvent(shortId: shortId, payload: payload);

  @override
  Future<void> rcStopControl(String shortId) => fab.rcStopControl(shortId: shortId);

  @override
  Future<void> rcDisconnect() => fab.rcDisconnect();

  @override
  Stream<RcEventView> rcEvents() => fab.subscribeRcEvents().map(_rcEventView);

  /// 绑定层 sealed 事件 → 扁平视图（injectError.message 归入 reason；
  /// controlledLost = 控制端视角被控端已断开，观看窗收口用）
  RcEventView _rcEventView(fab.RcEventDto e) => switch (e) {
        fab.RcEventDto_ControlledStart() => RcEventView(kind: 'controlledStart', peer: e.peer),
        fab.RcEventDto_ControlledStop() =>
          RcEventView(kind: 'controlledStop', peer: e.peer, reason: e.reason),
        fab.RcEventDto_InjectError() => RcEventView(kind: 'injectError', reason: e.message),
        fab.RcEventDto_ControlledLost() => RcEventView(kind: 'controlledLost', peer: e.peer),
      };

  TokenIssued _issued(fab.TokenCreated r) => TokenIssued(
        token: TokenView(
          id: r.token.id,
          name: r.token.name,
          fixed: r.token.fixed,
          expiresAt: r.token.expiresAt,
          createdAt: r.token.createdAt,
        ),
        plaintext: r.plaintext,
      );

  GroupView _groupView(fab.GroupViewDto g) => GroupView(
        id: g.id,
        role: g.role,
        revision: g.revision,
        members: [
          for (final m in g.members)
            GroupMemberView(
              peerId: m.peerId,
              shortId: m.shortId,
              role: m.role,
              joinedAt: m.joinedAt,
            ),
        ],
        entries: [
          for (final e in g.entries)
            GroupEntryView(
              owner: e.owner,
              proto: e.proto,
              target: e.target,
              usageTtlSecs: e.usageTtlSecs,
              shareTtlSecs: e.shareTtlSecs,
              registeredAt: e.registeredAt,
              shareExpiresAt: e.shareExpiresAt,
            ),
        ],
      );
}
