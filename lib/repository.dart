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

/// 仓库抽象：Swallowdesk 全部真实数据经此层取用，页面不直接触碰绑定包
abstract class AppRepository {
  /// 拉起数据源，返回本机身份
  Future<Identity> init();

  /// 实时对端快照（事件只触发重拉此面，不携带状态——触发器原则）
  Future<List<PeerSnapshot>> peers();

  /// 基座事件流（批次② AC-6）；演示源无事件 → 永不完成的空流
  Stream<fab.NodeEventDto> events();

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
}
