/// 页面共享类型与工具层。
/// 演示常量已移除（2026-12-07：DemoRepository 为空数据源，demoMode 显示
/// 「基座未加载」空态）；本文件仅保留真实链路使用的 UI 映射 / 消息模型 / 工具函数。
library;

/// 开放权限对话框协议选项（value = 展示名|协议号；批次②口径与基座 CHAT_PROTO/FS_PROTO
/// 对齐，批次④补 clip /peercap/clip/1.0.0）
const protoOptions = [
  ('聊天', '/peercap/chat/1.0.0'),
  ('屏幕共享', '/peercap/cast/1.0.0'),
  ('远程控制', '/peercap/rc/1.0.0'),
  ('文件分享', '/peercap/fs/1.0.0'),
  ('剪贴板同步', '/peercap/clip/1.0.0'),
  ('SSH 端口', '/peercap/tcp/1.0.0'),
  ('UDP 端口', '/peercap/udp/1.0.0'),
  ('UDS 端口', '/peercap/uds/1.0.0'),
  ('HTTP 网关', '/peercap/httpapi/1.0.0'),
  ('打印', '/peercap/print/1.0.0'),
  ('流量代理', '/peercap/proxy/1.0.0'),
  ('MQTT 网关', '/peercap/mqtt/1.0.0'),
];

/// 已登记协议名集合（单一数据源：protoOptions 衍生 + 串口/USB 适配协议）
/// 供 PolicyEngine._isRegistered / 设置页暴露面登记清单共用
final registeredProtocols = Set<String>.from(
  protoOptions.map((e) => e.$2),
);

/// protoIcon 映射：权限名 → 线性图标名
String protoIcon(String p) => switch (p) {
      '屏幕共享' => 'monitor',
      '远程控制' => 'eye',
      '文件分享' || '传输同步' => 'folder',
      '剪贴板同步' => 'copy',
      'SSH 端口' || 'UDP 端口' || 'UDS 端口' => 'term',
      'HTTP 网关' || '流量代理' || 'MQTT 网关' => 'globe',
      '打印' => 'printer',
      _ => 'plug',
    };

/// 源端树行形状（设备页「我的设备」：权限 → 被连接设备），
/// 由 repository.shares() 的 ShareEntry 映射构造
class ShareChild {
  final String peer;
  final String? pid; // null = 分组虚拟子项
  final String uttl;
  /// 使用剩余比例 0..100；null = 无首用/未设置（MiniBar 不渲染，R4 不造数据）
  final int? pct;
  final int used;
  const ShareChild({required this.peer, this.pid, required this.uttl, this.pct, required this.used});
}

class Share {
  final String proto, protoName, target, sttl;
  /// 共享剩余比例 0..100；null = 不过期/未设置（MiniBar 不渲染，R4 不造数据）
  final int? spct;
  final List<ShareChild> children;
  const Share({required this.proto, required this.protoName, required this.target, required this.sttl, this.spct, required this.children});
}

/// 消费端树行形状（设备页「连接设备」：设备 → 对端授权我的权限），
/// 由 repository.grants() 的 GrantEntry 映射构造
class GrantChild {
  final String proto, uttl, last;
  /// 对端授权使用剩余比例 0..100；null = 无简报/未首用（MiniBar 不渲染，R4 不造数据）
  final int? pct;
  final int used;
  const GrantChild({required this.proto, required this.uttl, required this.pct, required this.used, required this.last});
}

class Grant {
  final String peer, pid, status;
  final List<GrantChild> children;
  const Grant({required this.peer, required this.pid, required this.status, required this.children});
}

/// 聊天消息：k = sys/file/clip/voice/emo/text；dir = out/in。
/// 批次②接真：气泡数据源 = AppState.liveMsgs；
/// jobId 供传输气泡与 TransferEvent 按 job 关联（发送侧完成时回填）
class ChatMsg {
  final String k;
  final String? dir, who, tx, name, size, t, emo, jobId;
  final int? pct, sec;
  final bool? done;
  final List<double>? wave;
  /// 语音本地文件路径（ticket 06；气泡点击播放用，随历史持久化）
  final String? path;
  const ChatMsg({required this.k, this.dir, this.who, this.tx, this.name, this.size, this.pct, this.done, this.t, this.emo, this.sec, this.wave, this.jobId, this.path});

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
        if (path != null) 'path': path,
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
        path: j['path'] as String?,
      );

  /// 不可变拷贝（传输气泡进度/完成回填用；null 参数保持原值）
  ChatMsg copyWith({int? pct, bool? done, String? jobId}) => ChatMsg(
        k: k, dir: dir, who: who, tx: tx, name: name, size: size,
        pct: pct ?? this.pct, done: done ?? this.done, t: t, emo: emo,
        sec: sec, wave: wave, jobId: jobId ?? this.jobId, path: path,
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

// ---------- 口令签发/设置对话框数据模型（FR-B3 / FR-B4 / FR-B5） ----------

/// 口令类型（FR-B3：临时 / 持久）
enum TokenKind { temp, persist }

/// 确认模式（FR-B3：auto 免确认 / per-job 逐任务 / per-op 逐次）
enum ConfirmMode { auto, perJob, perOp }

/// TTL 预设档（FR-B3：临时口令有效期四档）
/// 对齐设计架构文档 v2.0 §5.2 常量表：30 分钟 / 2 小时 / 8 小时 / 24 小时
const ttlOptions = [
  ('30 分钟', 1800),
  ('2 小时', 7200),
  ('8 小时', 28800),
  ('24 小时', 86400),
];

/// 能力通道默认配额（FR-B3：选择通道后确认模式与配额默认值联动）
/// 页 → 20 / 次 → 50 / MB → 1024
const capDefaultQuota = <String, (ConfirmMode, int)>{
  '/peercap/print/1.0.0': (ConfirmMode.perJob, 20),
  '/peercap/tcp/1.0.0': (ConfirmMode.auto, 0),
  '/peercap/udp/1.0.0': (ConfirmMode.auto, 0),
  '/peercap/uds/1.0.0': (ConfirmMode.auto, 0),
  '/peercap/fs/1.0.0': (ConfirmMode.perJob, 1024),
  '/peercap/clip/1.0.0': (ConfirmMode.auto, 50),
  '/peercap/chat/1.0.0': (ConfirmMode.auto, 0),
  '/peercap/cast/1.0.0': (ConfirmMode.perJob, 0),
  '/peercap/rc/1.0.0': (ConfirmMode.perOp, 0),
  '/peercap/httpapi/1.0.0': (ConfirmMode.auto, 0),
  '/peercap/mqtt/1.0.0': (ConfirmMode.auto, 0),
};

/// 口令签发表单状态（FR-B3：签发对话框字段集合）
class TokenIssueForm {
  String peer;     // 授予对象（对端 short_id / peer_id）
  String proto;    // 能力通道协议名
  TokenKind kind;  // 临时 / 持久
  int ttlSecs;     // 有效期（仅临时类型）
  ConfirmMode confirm;
  int quota;       // 配额上限

  TokenIssueForm({
    this.peer = '',
    this.proto = '/peercap/tcp/1.0.0',
    this.kind = TokenKind.temp,
    this.ttlSecs = 1800,
    this.confirm = ConfirmMode.auto,
    this.quota = 0,
  });

  /// 选择通道后联动确认模式与配额默认值
  void applyCapDefaults() {
    final (cm, q) = capDefaultQuota[proto] ?? (ConfirmMode.auto, 0);
    confirm = cm;
    quota = q;
  }
}
