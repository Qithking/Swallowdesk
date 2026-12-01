/// 数据源抽象层（backend-integration plan 批次①：Demo/Fabric 双数据源）。
///
/// 批次①只含身份面（shortId/peerId）；后续批次按 plan 逐步扩展
/// peers/status/token/allow/group/usage 接口。基座不可达时回退
/// 演示数据源并显式标注（演示断层处理原则：禁止静默混用）。
library;

import 'package:fabric_flutter/fabric_flutter.dart' as fab;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart' as frb;

import 'data.dart' as demo;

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
  const PeerSnapshot({
    required this.shortId,
    required this.peerId,
    required this.direction,
    required this.viaRelay,
    this.grant,
  });
}

/// 口令条目视图（批次③：绑定层 TokenDto 映射；hash/role 不出绑定层）
class TokenView {
  final String id;
  final String name;

  /// 固定口令（批次③恒 false：用户自设固定口令属演示断层二，首页仅临时口令）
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

/// 仓库抽象：Swallowdesk 全部真实数据经此层取用，页面不直接触碰绑定包
abstract class AppRepository {
  /// 拉起数据源，返回本机身份
  Future<Identity> init();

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

  /// 凭对端口令发起 AUTH 连接（批次③步骤2 / AC-2）：addr 须含
  /// /p2p/<完整PeerId> 段；AUTH-001 = 口令被拒，NET-001 = 对端不可达；
  /// 成功返回对端完整 PeerId
  Future<String> connect(String shortId, String addr, String token, int timeoutSecs);

  /// 数据源探测：优先基座（绑定包动态库就绪），失败回退演示数据
  static Future<AppRepository> detect() async {
    final repo = FabricRepository();
    try {
      await repo.ensureLibrary();
      return repo;
    } catch (_) {
      // 动态库未就绪（未构建 / 非 macOS 平台批次⑧才覆盖）→ 演示数据源
      return DemoRepository();
    }
  }
}

/// 演示数据源：包装 data.dart 常量（行为与原型一致）
class DemoRepository implements AppRepository {
  @override
  Future<Identity> init() async =>
      const Identity(shortId: demo.Me.shortId, peerId: demo.Me.peerId);

  // 演示源无实时对端快照（在线态由页面沿用 chatPeerMeta 常量口径）
  @override
  Future<List<PeerSnapshot>> peers() async => const [];

  // 演示源无事件（事件桥只接基座源，Stream.empty 立即 onDone 禁止订阅）
  @override
  Stream<fab.NodeEventDto> events() => const Stream.empty();

  // 演示源无口令/连接能力（页面 demoMode 分支不触达，触达即编码错误）
  @override
  Future<TokenIssued> tempTokenRotate(String name, int expiresSecs) async =>
      throw UnsupportedError('演示数据源无口令签发能力');

  @override
  Future<List<TokenView>> tokenList() async =>
      throw UnsupportedError('演示数据源无口令清单能力');

  @override
  Future<bool> tokenRevoke(String id) async =>
      throw UnsupportedError('演示数据源无口令撤销能力');

  @override
  Future<String> connect(String shortId, String addr, String token, int timeoutSecs) async =>
      throw UnsupportedError('演示数据源无 AUTH 连接能力');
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

  /// macOS 动态库加载链：bundle Frameworks（@executable_path 展开，dlopen 原生
  /// 支持）→ 裸名兜底 → framework 形态兜底（Windows/Linux 产物矩阵属批次⑧）
  frb.ExternalLibrary _openDylib() {
    const stem = 'libfabric_flutter.dylib';
    const candidates = [
      '@executable_path/../Frameworks/$stem',
      stem,
      'fabric_flutter.framework/fabric_flutter',
    ];
    Object? last;
    for (final path in candidates) {
      try {
        return frb.ExternalLibrary.open(path);
      } catch (e) {
        last = e;
      }
    }
    throw StateError('基座动态库未找到（$candidates），请先运行 scripts/build_macos_dylib.sh：$last');
  }

  @override
  Future<Identity> init() async {
    await ensureLibrary();
    // dataDir=null → 缺省 ~/.fabric；与 CLI 对拍同一路径（AC-1）
    final info = await fab.init(dataDir: null);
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
  Future<String> connect(String shortId, String addr, String token, int timeoutSecs) =>
      fab.connect(shortId: shortId, addr: addr, token: token, timeoutSecs: timeoutSecs);
}
