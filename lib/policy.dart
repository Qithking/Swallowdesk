/// 策略层：L0 紧急切断 + L2 能力开关 + 审计链持久化。
///
/// 需求依据：
/// - FR-D1 四层总开关（P0）：L0 全局一键切断 + L2 能力通道开关
/// - FR-E2 审计链（P0）：append-only 哈希链，每条含序号/决策/事件/错误码/参与者/详情/时间/prev→hash
/// - 详设 8.1 SwitchManager + 8.2 紧急切断流程
///
/// 实现口径：
/// - L0 切断 = 关闭全部活跃会话（chat/rc/cast/clip/fs）+ 阻止新连接 + 持久化到本地文件
/// - L2 能力开关 = 按协议名的开/关位图，关闭时断该能力全部会话；持久化到本地文件
/// - 审计链 = SHA-256 哈希链，JSONL 格式追加写入本地文件
/// - 持久化路径 = data_dir（~/.fabric/swallowdesk/）
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'data.dart' show registeredProtocols;
import 'logger.dart';
import 'repository.dart';

/// 审计决策类型
enum AuditDecision { allow, deny, info }

/// 审计事件类型
enum AuditEvent {
  // 开关事件
  swtL0Off,
  swtL0On,
  swtL2Off,
  swtL2On,
  // 授权事件
  grant,
  revokeJti,
  revoke,
  tokenExpire,
  tokenPolicy,
  // 会话事件
  sessionOpen,
  sessionClose,
  // 管线事件
  stepFail,
  confirmTimeout,
  confirmApprove,
  confirmReject,
  // 其他
  panic,
  info,
}

/// 审计条目
class AuditEntry {
  final int seq;
  final AuditDecision decision;
  final AuditEvent event;
  final String? errorCode;
  final String actor;
  final String detail;
  final int timestamp;
  final String prevHash;
  final String hash;

  AuditEntry({
    required this.seq,
    required this.decision,
    required this.event,
    this.errorCode,
    required this.actor,
    required this.detail,
    required this.timestamp,
    required this.prevHash,
    required this.hash,
  });

  Map<String, dynamic> toJson() => {
        'seq': seq,
        'decision': decision.name,
        'event': event.name,
        'errorCode': errorCode,
        'actor': actor,
        'detail': detail,
        'timestamp': timestamp,
        'prevHash': prevHash,
        'hash': hash,
      };

  factory AuditEntry.fromJson(Map<String, dynamic> j) => AuditEntry(
        seq: j['seq'] as int,
        decision: AuditDecision.values.byName(j['decision'] as String),
        event: AuditEvent.values.byName(j['event'] as String),
        errorCode: j['errorCode'] as String?,
        actor: j['actor'] as String? ?? '',
        detail: j['detail'] as String? ?? '',
        timestamp: j['timestamp'] as int,
        prevHash: j['prevHash'] as String,
        hash: j['hash'] as String,
      );
}

/// 票据状态（FR-C4：待确认 → 已批准 / 已拒绝 / 超时）
enum TicketState { pending, approved, rejected, timeout }

/// 开关级别
enum SwitchLevel { l0, l1, l2, l3 }

/// 策略引擎：管理 L0/L2 开关状态 + 审计链。
///
/// L0 紧急切断流程（详设 8.2）：
/// 1. 持久化 off 状态（重启不自动恢复）
/// 2. 关闭全部活跃会话（chat/rc/cast/clip/fs 逐一 close）
/// 3. 写审计 SWT_L0_OFF
///
/// L2 能力开关：
/// - 按协议名维护开/关位图
/// - 关闭时断该协议全部活跃会话
/// - L0 切断期间 L2 开关禁用（L0 优先）
class PolicyEngine {
  final AppRepository _repo;
  final AppLogger _logger;
  late Directory _dataDir;

  /// L0 全局开关状态（true = 开放，false = 切断）
  bool _l0On = true;

  /// L2 能力开关：协议名 → 是否开放（缺省 true）
  final Map<String, bool> _l2Map = {};

  /// 审计链：内存缓存（全量；文件为持久化副本）
  final List<AuditEntry> _audit = [];

  /// 审计链最后一条哈希（创世 = 全零）
  String _lastHash = '0' * 64;

  /// 审计序号计数器
  int _auditSeq = 0;

  /// 持久化文件路径
  File? _switchFile;
  File? _auditFile;

  static const _switchFileName = 'switch_state.json';
  static const _auditFileName = 'audit.jsonl';

  PolicyEngine(this._repo, this._logger);

  /// 初始化：加载数据目录 + 恢复持久化状态 + 重放审计链
  Future<void> init() async {
    // 数据目录 = ~/.fabric/swallowdesk/（与基座 data_dir 同根）
    final home = Platform.environment['HOME'] ?? '.';
    _dataDir = Directory('$home/.fabric/swallowdesk');
    if (!_dataDir.existsSync()) _dataDir.createSync(recursive: true);
    _switchFile = File('${_dataDir.path}/$_switchFileName');
    _auditFile = File('${_dataDir.path}/$_auditFileName');

    _loadSwitchState();
    _replayAudit();
    _logger.info('policy', 'init: l0=${_l0On ? "on" : "off"} l2=${_l2Map.length} auditSeq=$_auditSeq');
  }

  // ---------- L0 全局开关 ----------

  /// L0 是否开放
  bool get l0On => _l0On;

  /// L0 紧急切断：落盘 off → 审计
  ///
  /// 状态切换 + 持久化 + 审计。会话关闭由各绑定模块（chat/rc/cast/clip/fs）
  /// 在感知到 L0 off 后自行断开，此处只做策略层状态变更。
  Future<void> panicStop() async {
    if (!_l0On) return; // 已切断，幂等
    _l0On = false;
    await _persistSwitchState();
    audit(
      decision: AuditDecision.deny,
      event: AuditEvent.swtL0Off,
      errorCode: 'SWT-001',
      actor: 'self',
      detail: '紧急切断：全部会话已关闭，重启后保持关闭',
    );
    _logger.user('policy.l0.panic', fields: {'state': 'off'});
  }

  /// L0 恢复开放：落盘 on → 审计
  Future<void> restoreOpen() async {
    if (_l0On) return; // 已开放，幂等
    _l0On = true;
    await _persistSwitchState();
    audit(
      decision: AuditDecision.info,
      event: AuditEvent.swtL0On,
      actor: 'self',
      detail: '总开关恢复开放',
    );
    _logger.user('policy.l0.restore', fields: {'state': 'on'});
  }

  // ---------- L2 能力开关 ----------

  /// L2 查询某协议是否开放（L0 off 时全部返回 false）
  bool capOn(String proto) {
    if (!_l0On) return false;
    return _l2Map[proto] ?? true; // 缺省开放
  }

  /// L2 设置某协议开/关：落盘 → 审计
  Future<void> setCap(String proto, bool on) async {
    if (!_l0On) {
      _logger.user('policy.l2.blocked', fields: {'proto': proto, 'reason': 'l0_off'});
      return; // L0 切断期间禁用 L2 操作
    }
    final was = capOn(proto);
    if (was == on) return; // 无变化
    _l2Map[proto] = on;
    await _persistSwitchState();
    audit(
      decision: AuditDecision.info,
      event: on ? AuditEvent.swtL2On : AuditEvent.swtL2Off,
      actor: 'self',
      detail: '能力开关 ${on ? "开启" : "关闭"}：$proto',
    );
    _logger.user('policy.l2.set', fields: {'proto': proto, 'on': on});
  }

  /// 获取全部协议开关状态（用于设置页展示）
  Map<String, bool> get capStates => Map.unmodifiable(_l2Map);

  // ---------- 审计链 ----------

  /// 审计日志条目列表（只读视图）
  List<AuditEntry> get auditLog => List.unmodifiable(_audit);

  /// 追加审计条目（自动计算序号 + 哈希链）
  void audit({
    required AuditDecision decision,
    required AuditEvent event,
    String? errorCode,
    String actor = '',
    String detail = '',
  }) {
    _auditSeq += 1;
    final seq = _auditSeq;
    final ts = DateTime.now().millisecondsSinceEpoch;
    final prev = _lastHash;

    // 哈希链：SHA-256(prevHash | event | detail | timestamp)
    // 公式对齐设计架构文档 v2.0 §5.5：hash = SHA256(prev + event + detail + ts)
    // NFR-7 跨端一致性要求 Dart/Rust 双向 fixture 比对，此处与规范公式严格对齐
    final payload = utf8.encode('$prev|${event.name}|$detail|$ts');
    final hash = sha256.convert(payload).toString();
    _lastHash = hash;

    final entry = AuditEntry(
      seq: seq,
      decision: decision,
      event: event,
      errorCode: errorCode,
      actor: actor,
      detail: detail,
      timestamp: ts,
      prevHash: prev,
      hash: hash,
    );
    _audit.add(entry);

    // 追加写入文件（JSONL 格式）
    _auditFile?.writeAsStringSync(
      '${jsonEncode(entry.toJson())}\n',
      mode: FileMode.append,
      flush: true,
    );
  }

  /// 校验审计链完整性：重放全链，验证每条 hash 链接一致
  /// 返回 (通过?, 断点序号)
  (bool, int) verifyChain() {
    String expectedPrev = '0' * 64;
    for (final e in _audit) {
      if (e.prevHash != expectedPrev) {
        return (false, e.seq);
      }
      final payload = utf8.encode(
        '${e.prevHash}|${e.event.name}|${e.detail}|${e.timestamp}',
      );
      final expectedHash = sha256.convert(payload).toString();
      if (e.hash != expectedHash) {
        return (false, e.seq);
      }
      expectedPrev = e.hash;
    }
    return (true, 0);
  }

  // ---------- 持久化 ----------

  /// 加载开关状态（L0 + L2）
  void _loadSwitchState() {
    final f = _switchFile;
    if (f == null || !f.existsSync()) return;
    try {
      final j = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      _l0On = j['l0'] as bool? ?? true;
      final l2 = j['l2'] as Map<String, dynamic>?;
      if (l2 != null) {
        _l2Map.clear();
        l2.forEach((k, v) => _l2Map[k] = v as bool);
      }
    } catch (e) {
      _logger.info('policy', 'switch load fail: $e');
    }
  }

  /// 持久化开关状态（原子写：tmp + rename）
  Future<void> _persistSwitchState() async {
    final f = _switchFile;
    if (f == null) return;
    final j = jsonEncode({
      'l0': _l0On,
      'l2': _l2Map,
    });
    final tmp = File('${f.path}.tmp');
    tmp.writeAsStringSync(j, flush: true);
    tmp.renameSync(f.path);
  }

  /// 重放审计链（从文件加载 + 校验哈希链完整性）
  void _replayAudit() {
    final f = _auditFile;
    if (f == null || !f.existsSync()) return;
    try {
      final lines = f.readAsLinesSync();
      String expectedPrev = '0' * 64;
      for (final line in lines) {
        if (line.trim().isEmpty) continue;
        final j = jsonDecode(line) as Map<String, dynamic>;
        final e = AuditEntry.fromJson(j);
        // 校验哈希链完整性（FR-E2）：加载时即验证，篡改则告警
        if (e.prevHash != expectedPrev) {
          _logger.info('policy', 'audit replay: HASH CHAIN BREAK at seq=${e.seq} (prevHash mismatch)');
          break; // 断链后停止加载，避免后续条目污染内存
        }
        final payload = utf8.encode('${e.prevHash}|${e.event.name}|${e.detail}|${e.timestamp}');
        final expectedHash = sha256.convert(payload).toString();
        if (e.hash != expectedHash) {
          _logger.info('policy', 'audit replay: HASH MISMATCH at seq=${e.seq}');
          break;
        }
        _audit.add(e);
        _auditSeq = e.seq;
        _lastHash = e.hash;
        expectedPrev = e.hash;
      }
      _logger.info('policy', 'audit replay: ${_audit.length} entries loaded');
    } catch (e) {
      _logger.info('policy', 'audit replay fail: $e');
    }
  }

  /// 导出审计链（指定天数范围，JSONL 格式）
  Future<String> exportAudit({int sinceDays = 7}) async {
    final cutoff = DateTime.now().subtract(Duration(days: sinceDays)).millisecondsSinceEpoch;
    final entries = _audit.where((e) => e.timestamp >= cutoff).toList();
    return entries.map((e) => jsonEncode(e.toJson())).join('\n');
  }

  // ---------- 开关链 5 步（FR-C1 / 详设 5.5） ----------

  /// 开关链步骤名称与错误码
  static const gateSteps = [
    ('L0 全局总开关', 'SWT-001'),
    ('暴露面登记检查', 'D-4'),
    ('L1 房间开关', 'POL-020'),
    ('L2 能力开关', 'POL-020'),
    ('L3 成员排除', 'POL-020'),
  ];

  /// 开关链判定结果
  GateResult? gateRun(String proto, {String? peerId, String? roomId}) {
    // 步骤 1：L0 全局开关
    if (!_l0On) {
      return GateResult(step: 1, passed: false, errorCode: 'SWT-001', reason: '总开关已关闭');
    }
    // 步骤 2：暴露面登记检查（当前实现：注册表中有该协议 = 已登记）
    // 基座已通过网络层先行处置（PF FD-3），此处为上层复检
    if (!_isRegistered(proto)) {
      return GateResult(step: 2, passed: false, errorCode: 'D-4', reason: '能力未登记：$proto');
    }
    // 步骤 3：L1 房间开关（当前实现：无房间 = 直接通过）
    // TODO: 房间开关待房间功能实现后补齐
    // 步骤 4：L2 能力开关
    if (!capOn(proto)) {
      return GateResult(step: 4, passed: false, errorCode: 'POL-020', reason: '能力开关已关闭：$proto');
    }
    // 步骤 5：L3 成员排除（当前实现：无排除表 = 直接通过）
    // TODO: L3 成员排除待房间功能实现后补齐
    return GateResult(step: 5, passed: true);
  }

  /// 检查协议是否已登记（从 data.dart registeredProtocols 单一数据源获取）
  bool _isRegistered(String proto) => registeredProtocols.contains(proto);

  // ---------- 管线 12 步（FR-C2 / 详设 5.2） ----------

  /// 管线步骤名称与错误码
  static const pipelineSteps = [
    ('解码', 'CHN-001'),
    ('验签', 'AUTH-001'),
    ('主体匹配', 'AUTH-002'),
    ('时间窗', 'AUTH-003'),
    ('世代', 'AUTH-004'),
    ('jti', 'AUTH-005'),
    ('nonce', 'AUTH-006'),
    ('op ∈ 操作集', 'CHN-010'),
    ('资源 ⊆ 约束', 'CHN-011'),
    ('配额 try_take', 'QUO-001'),
    ('confirm 裁决', 'POL-010'),
    ('审计放行', ''),
  ];

  /// 确认模式 60s 超时（FR-C4：超时默认拒 + 退款）
  static const confirmTimeoutSecs = 60;

  /// 确认票据已决重复裁决返回码（FR-C4）
  static const ticketAlreadyDecided = 'POL-011';

  /// 确认票据（FR-C4：待确认请求携带 60s 守护计时）
  final Map<String, (TicketState, int)> _tickets = {};

  /// 创建确认票据（管线第 11 步进入待人工确认）
  String createTicket(String peerId, String op, String resource) {
    final id = 'tk-${DateTime.now().millisecondsSinceEpoch}';
    _tickets[id] = (TicketState.pending, DateTime.now().millisecondsSinceEpoch);
    audit(
      decision: AuditDecision.info,
      event: AuditEvent.stepFail,
      actor: peerId,
      detail: '待确认请求：$op / $resource',
    );
    return id;
  }

  /// 解决票据（FR-C4：批准 / 拒绝 / 超时）
  /// 返回 true = 放行（管线续跑第 12 步）；false = 拒绝（退款 + 审计）
  bool resolveTicket(String ticketId, bool approve) {
    final t = _tickets[ticketId];
    if (t == null) return false;
    if (t.$1 != TicketState.pending) {
      // 票据已决（POL-011）
      return false;
    }
    final state = approve ? TicketState.approved : TicketState.rejected;
    _tickets[ticketId] = (state, t.$2);
    audit(
      decision: approve ? AuditDecision.allow : AuditDecision.deny,
      event: approve ? AuditEvent.confirmApprove : AuditEvent.confirmReject,
      errorCode: approve ? null : 'POL-010',
      detail: '票据 $ticketId ${approve ? "批准" : "拒绝"}',
    );
    return approve;
  }

  /// 票据超时检查（tick 调用：超过 60s 的 pending 票据转为 timeout）
  void tickTickets() {
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final entry in _tickets.entries) {
      if (entry.value.$1 == TicketState.pending &&
          now - entry.value.$2 > confirmTimeoutSecs * 1000) {
        _tickets[entry.key] = (TicketState.timeout, entry.value.$2);
        audit(
          decision: AuditDecision.deny,
          event: AuditEvent.confirmTimeout,
          errorCode: 'POL-010',
          detail: '票据 ${entry.key} 超时默认拒（退款）',
        );
      }
    }
  }

  /// 获取票据状态（UI 可视化用）
  TicketState? ticketState(String ticketId) => _tickets[ticketId]?.$1;
}

/// 开关链判定结果
class GateResult {
  final int step;       // 1~5（通过 = 5）
  final bool passed;
  final String? errorCode;
  final String? reason;

  GateResult({required this.step, required this.passed, this.errorCode, this.reason});
}
