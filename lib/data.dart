/// 假数据层 —— 与原型 swallowdesk-ui-prototype.html 的 JS 假数据逐字对应。
/// 本切片为静态 UI 复刻：全部内存态，只读演示；后续切片替换为基座 FFI 真数据。
import 'dart:math';

/// 本机信息（首页"本机设备代码"）
class Me {
  static const name = '我的工作站';
  static const shortId = 'a1b2c3d4e5f60708';
  static const peerId = '12D3KooWSwallowFabricMainNodeX';
  static const platform = 'macOS · Apple M 系列';
}

class Peer {
  final String shortId, name, status, platform, avc;
  final String? via; // LAN / RELAY / GROUP / null
  const Peer({
    required this.shortId,
    required this.name,
    required this.status,
    required this.platform,
    required this.avc,
    this.via,
  });
  bool get online => status == 'online';
}

const peers = [
  Peer(shortId: 'b2c3d4e5f6070910', name: '客厅-媒体机', status: 'online', via: 'LAN', platform: 'Windows 11', avc: '#5b8def'),
  Peer(shortId: 'c3d4e5f607091011', name: '办公室-NAS', status: 'online', via: 'LAN', platform: 'Linux (Debian)', avc: '#40c98a'),
  Peer(shortId: 'd4e5f60709101212', name: '云端-开发机', status: 'online', via: 'RELAY', platform: 'Ubuntu 24.04', avc: '#e2a23f'),
  Peer(shortId: 'f6a7b8c9d0e1f234', name: '设计部-打印机站', status: 'online', via: 'GROUP', platform: 'Windows 10', avc: '#a98cf2'),
  Peer(shortId: 'e5f6a7b8c9d0e1f2', name: '父母-笔记本', status: 'offline', via: null, platform: 'Windows 10', avc: '#e55c5c'),
];

Peer? peerBy(String id) {
  for (final p in peers) {
    if (p.shortId == id) return p;
  }
  return null;
}

/// 首页"最近连接"（时间标注）
const recents = [
  (id: 'b2c3d4e5f6070910', t: '今天 10:42'),
  (id: 'd4e5f60709101212', t: '昨天 22:30'),
  (id: 'c3d4e5f607091011', t: '昨天 18:05'),
];

class GroupPerm {
  final String proto, from;
  const GroupPerm(this.proto, this.from);
}

class Group {
  final String id, name;
  final bool isOwner;
  final List<String> members;
  final List<GroupPerm> perms;
  final List<String> minePerms; // 我共享进组的权限（连接分组中打"我共享的"标签）
  const Group({
    required this.id,
    required this.name,
    required this.isOwner,
    required this.members,
    required this.perms,
    required this.minePerms,
  });
}

const groups = [
  Group(
    id: 'f6a7b8c9d0e1f234', name: '设计部-共享间', isOwner: true,
    members: ['我的工作站', '设计部-打印机站', '市场部-展示机'],
    perms: [
      GroupPerm('文件分享', '我的工作站'),
      GroupPerm('屏幕共享', '我的工作站'),
      GroupPerm('打印', '设计部-打印机站'),
      GroupPerm('HTTP 网关', '市场部-展示机'),
    ],
    minePerms: ['文件分享', '屏幕共享'],
  ),
  Group(
    id: '9a8b7c6d5e4f3210', name: '家庭-设备间', isOwner: false,
    members: ['我的工作站', '客厅-媒体机'],
    perms: [GroupPerm('屏幕共享', '客厅-媒体机'), GroupPerm('流量代理', '客厅-媒体机')],
    minePerms: [],
  ),
];

class ShareChild {
  final String peer;
  final String? pid; // null = 分组虚拟子项
  final String uttl;
  final int pct, used;
  const ShareChild({required this.peer, this.pid, required this.uttl, required this.pct, required this.used});
}

class Share {
  final String proto, protoName, target, sttl;
  final int spct;
  final List<ShareChild> children;
  const Share({required this.proto, required this.protoName, required this.target, required this.sttl, required this.spct, required this.children});
}

/// 我的设备（源端）：一级 = 我开通的权限，二级 = 被哪些设备连接（双 TTL + 被用次数）
final List<Share> myShares = [
  const Share(
    proto: '屏幕共享', protoName: '/peercap/cast/1.0.0', target: '本机屏幕', sttl: '7 天 · 剩 4 天', spct: 57,
    children: [
      ShareChild(peer: '客厅-媒体机', pid: 'b2c3d4e5f6070910', uttl: '剩 38 分', pct: 68, used: 5),
      ShareChild(peer: '设计部-打印机站', pid: 'f6a7b8c9d0e1f234', uttl: '剩 1h20m', pct: 22, used: 2),
    ],
  ),
  const Share(
    proto: 'SSH 端口', protoName: '/peercap/tcp/1.0.0', target: '127.0.0.1:22', sttl: '不过期', spct: 0,
    children: [
      ShareChild(peer: '云端-开发机', pid: 'd4e5f60709101212', uttl: '未设置', pct: 0, used: 12),
      ShareChild(peer: '办公室-NAS', pid: 'c3d4e5f607091011', uttl: '未设置', pct: 0, used: 4),
      ShareChild(peer: '父母-笔记本', pid: 'e5f6a7b8c9d0e1f2', uttl: '未设置', pct: 0, used: 0),
    ],
  ),
  const Share(
    proto: '文件分享', protoName: '/peercap/fs/1.0.0', target: '设计部-共享间（分组共享）', sttl: '30 天 · 剩 21 天', spct: 70,
    children: [ShareChild(peer: '分组 · 设计部-共享间 · 3 成员', uttl: '未设置', pct: 0, used: 27)],
  ),
];

class GrantChild {
  final String proto, uttl, last;
  final int pct, used;
  const GrantChild({required this.proto, required this.uttl, required this.pct, required this.used, required this.last});
}

class Grant {
  final String peer, pid, status;
  final List<GrantChild> children;
  const Grant({required this.peer, required this.pid, required this.status, required this.children});
}

/// 连接设备（消费端）：一级 = 我连接的设备，二级 = 该设备授权我使用的权限
const myGrants = [
  Grant(
    peer: '客厅-媒体机', pid: 'b2c3d4e5f6070910', status: 'online',
    children: [
      GrantChild(proto: '屏幕共享', uttl: '剩 1h20m', pct: 67, used: 2, last: '周一 20:15'),
      GrantChild(proto: '流量代理', uttl: '不过期', pct: 0, used: 8, last: '昨天 21:02'),
      GrantChild(proto: '打印', uttl: '剩 47 分钟', pct: 39, used: 1, last: '今天 08:30'),
    ],
  ),
  Grant(
    peer: '设计部-打印机站', pid: 'f6a7b8c9d0e1f234', status: 'online',
    children: [
      GrantChild(proto: '屏幕共享', uttl: '剩 2h05m', pct: 31, used: 1, last: '周四 14:20'),
      GrantChild(proto: '远程控制', uttl: '剩 47 分钟', pct: 39, used: 3, last: '今天 09:12'),
      GrantChild(proto: '传输同步', uttl: '不过期', pct: 0, used: 14, last: '今天 10:01'),
    ],
  ),
  Grant(
    peer: '云端-开发机', pid: 'd4e5f60709101212', status: 'online',
    children: [
      GrantChild(proto: 'SSH 端口', uttl: '不过期', pct: 0, used: 12, last: '昨天 22:30'),
      GrantChild(proto: 'HTTP 网关', uttl: '不过期', pct: 0, used: 1, last: '昨天 18:40'),
    ],
  ),
];

class OutStat {
  final String proto, metric;
  final List<(String, int, String)> users; // [设备名, 次数, 最近使用]
  const OutStat({required this.proto, required this.metric, required this.users});
}

const outStats = [
  OutStat(proto: '打印', metric: '12 页 · 4.6 MB', users: [('设计部-打印机站', 9, '今天 09:12'), ('客厅-媒体机', 3, '昨天 16:40')]),
  OutStat(proto: '流量代理', metric: '7.8 GB', users: [('客厅-媒体机', 18, '昨天 21:02'), ('父母-笔记本', 2, '周日 11:20')]),
  OutStat(proto: '屏幕共享', metric: '1.2 GB · 23 分钟', users: [('客厅-媒体机', 5, '进行中'), ('设计部-打印机站', 2, '周四 14:20')]),
  OutStat(proto: 'SSH 端口', metric: '46 MB · 8 次', users: [('云端-开发机', 12, '昨天 22:30'), ('办公室-NAS', 4, '周二 09:30')]),
];

class UseRow {
  final String proto, files, last;
  final int n;
  const UseRow({required this.proto, required this.n, required this.files, required this.last});
}

class UseStat {
  final String peer;
  final List<UseRow> rows;
  const UseStat({required this.peer, required this.rows});
}

const useStats = [
  UseStat(peer: '客厅-媒体机', rows: [
    UseRow(proto: '屏幕共享', n: 2, files: '—', last: '周一 20:15'),
    UseRow(proto: '流量代理', n: 8, files: '— · 2.1 GB', last: '昨天 21:02'),
    UseRow(proto: '打印', n: 1, files: '3 页', last: '今天 08:30'),
  ]),
  UseStat(peer: '设计部-打印机站', rows: [
    UseRow(proto: '远程控制', n: 3, files: '—', last: '今天 09:12'),
    UseRow(proto: '传输同步', n: 14, files: '9 个文件 · 236 MB', last: '今天 10:01'),
    UseRow(proto: '屏幕共享', n: 1, files: '—', last: '周四 14:20'),
  ]),
  UseStat(peer: '云端-开发机', rows: [
    UseRow(proto: 'SSH 端口', n: 12, files: '—', last: '昨天 22:30'),
    UseRow(proto: 'HTTP 网关', n: 1, files: '—', last: '昨天 18:40'),
  ]),
];

const kpiOut = (opened: 4, activePeers: 5, times: 59, bytes: '9.1 GB');
const kpiUse = (peers: 3, times: 42, files: '9 个', bytes: '238 MB');

/// 开放权限对话框协议选项（value = 展示名|协议号；批次②口径与基座 CHAT_PROTO/FS_PROTO
/// 对齐，批次④补 clip /peercap/clip/1.0.0）
const protoOptions = [
  ('聊天', '/peercap/chat/1.0.0'),
  ('屏幕共享', '/peercap/cast/1.0.0'),
  ('远程控制', '/peercap/rc/1.0.0'),
  ('文件分享', '/peercap/fs/1.0.0'),
  ('剪贴板同步', '/peercap/clip/1.0.0'),
  ('SSH 端口', '/peercap/tcp/1.0.0'),
  ('HTTP 网关', '/peercap/httpapi/1.0.0'),
  ('打印', '/peercap/print/1.0.0'),
  ('流量代理', '/peercap/proxy/1.0.0'),
];

/// 原型 protoIcon 映射：权限名 → 线性图标名
String protoIcon(String p) => switch (p) {
      '屏幕共享' => 'monitor',
      '远程控制' => 'eye',
      '文件分享' || '传输同步' => 'folder',
      '剪贴板同步' => 'copy',
      'SSH 端口' => 'term',
      'HTTP 网关' || '流量代理' => 'globe',
      '打印' => 'printer',
      _ => 'plug',
    };

/// 聊天消息：k = sys/file/clip/voice/emo/text；dir = out/in。
/// 批次②接真：气泡数据源 = AppState.liveMsgs（本页不再持有演示消息常量）；
/// jobId 供传输气泡与 TransferEvent 按 job 关联（发送侧完成时回填）
class ChatMsg {
  final String k;
  final String? dir, who, tx, name, size, t, emo, jobId;
  final int? pct, sec;
  final bool? done;
  final List<double>? wave;
  const ChatMsg({required this.k, this.dir, this.who, this.tx, this.name, this.size, this.pct, this.done, this.t, this.emo, this.sec, this.wave, this.jobId});

  /// 历史持久化（批次②决议 3：仅本地 shared_preferences，每会话上限 200 条）
  Map<String, Object?> toJson() => {
        'k': k,
        if (dir != null) 'dir': dir,
        if (who != null) 'who': who,
        if (tx != null) 'tx': tx,
        if (name != null) 'name': name,
        if (size != null) 'size': size,
        if (pct != null) 'pct': pct,
        if (done != null) 'done': done,
        if (t != null) 't': t,
        if (emo != null) 'emo': emo,
        if (sec != null) 'sec': sec,
        if (wave != null) 'wave': wave,
        if (jobId != null) 'jobId': jobId,
      };
  static ChatMsg fromJson(Map<String, Object?> j) => ChatMsg(
        k: j['k'] as String,
        dir: j['dir'] as String?,
        who: j['who'] as String?,
        tx: j['tx'] as String?,
        name: j['name'] as String?,
        size: j['size'] as String?,
        pct: j['pct'] as int?,
        done: j['done'] as bool?,
        t: j['t'] as String?,
        emo: j['emo'] as String?,
        sec: j['sec'] as int?,
        wave: (j['wave'] as List<Object?>?)?.cast<double>(),
        jobId: j['jobId'] as String?,
      );

  /// 不可变拷贝（传输气泡进度/完成回填用；null 参数保持原值）
  ChatMsg copyWith({int? pct, bool? done, String? jobId}) => ChatMsg(
        k: k, dir: dir, who: who, tx: tx, name: name, size: size,
        pct: pct ?? this.pct, done: done ?? this.done, t: t, emo: emo,
        sec: sec, wave: wave, jobId: jobId ?? this.jobId,
      );
}

/// 字节数人性化（传输气泡 size 口径）
String fmtBytes(int b) {
  if (b >= 1 << 30) return '${(b / (1 << 30)).toStringAsFixed(1)} GB';
  if (b >= 1 << 20) return '${(b / (1 << 20)).toStringAsFixed(1)} MB';
  if (b >= 1 << 10) return '${(b / (1 << 10)).toStringAsFixed(1)} KB';
  return '$b B';
}

/// 表情池（传输页表情面板，8 个一行）
const emos = ['😀', '😂', '🤝', '👍', '🎉', '🔥', '✅', '❤️', '🙏', '😮', '😢', '🤔', '🚀', '💡', '📦', '⏰', '🙏', '🙌', '😎', '🥳', '💪', '👏', '☕️', '🌲'];

const tempPwd = '8f3a-92c1'; // 本机临时口令（原型固定值）

/// 随机 8 位十六进制口令，4-4 分组（固定口令对话框生成用）
String genPwd() {
  final r = Random();
  final s = List.generate(8, (_) => r.nextInt(16).toRadixString(16)).join();
  return '${s.substring(0, 4)}-${s.substring(4)}';
}

