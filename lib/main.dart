import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'data.dart';
import 'icons.dart';
import 'pages/device_page.dart';
import 'pages/groups_page.dart';
import 'pages/home_page.dart';
import 'pages/settings_page.dart';
import 'pages/stats_page.dart';
import 'pages/transfer_page.dart';
import 'repository.dart';
import 'theme.dart';
import 'widgets.dart';

/// 最近连接条目（批次③ AC-2：本地持久化；设备代码 id 为唯一对接凭证，无需地址）
class RecentEntry {
  final String shortId;
  final int ts; // Unix 秒
  const RecentEntry({required this.shortId, required this.ts});

  Map<String, Object?> toJson() => {'shortId': shortId, 'ts': ts};
  static RecentEntry fromJson(Map<String, Object?> j) =>
      RecentEntry(shortId: j['shortId'] as String, ts: j['ts'] as int);
}

/// 应用全局状态（内存态；批次①起身份面接基座，其余页面仍为演示数据）
class AppState extends ChangeNotifier {
  int page = 0; // 0 首页 … 5 设置
  int dtab = 0, gtab = 0, stab = 0; // 设备 / 分组 / 统计 页双子页签
  final Set<String> openShares = {}; // 设备树展开态（原型口径：默认收起）
  final Set<String> openGrants = {};
  String? chatTarget; // 传输页当前会话（null → 取首个）
  bool emoOpen = false; // 表情面板
  // 设置开关（对应基座：接受传入连接 / 局域网发现默认关）
  bool allowConn = true, autoStart = false, notify = true, discover = false;
  int theme = 0; // 0 亮色 1 深色 2 跟随系统（驱动 MaterialApp themeMode + AppColors 双色板）
  String? fixedPwd; // 本机固定口令（批次③保留不启用：用户自设固定口令待基座能力）
  // 身份面（批次①）：数据源探测后填充；demoMode=true 时页面显示演示标注
  AppRepository repo = DemoRepository();
  bool demoMode = true;
  String shortId = Me.shortId;
  String peerId = Me.peerId;
  // 实时对端快照（批次② AC-6）：事件只驱动重拉此快照，不携带状态（触发器原则）
  List<PeerSnapshot> peers = const [];
  // 批次⑤：分组域状态（demoMode 分支用演示常量；基座模式走 repository）
  GroupView? myGroup; // 我的分组（G 面权威视图；未创建 = null）
  Map<String, GroupView?> joinedGroups = {}; // 连接分组（组 id → 快照；G 不可达 = null）
  String? groupTokenPlain; // 组口令明文（签发/轮换响应缓存，重启后不可再取——邀请展示用）
  // 批次③：本机临时口令（内存态；明文仅签发响应可见，重启重签）
  String? tokenPlain;
  String? tokenId;
  // 批次③：最近连接（shared_preferences 持久化，同设备去重置顶，上限 10 条）
  List<RecentEntry> recents = const [];
  // 批次③：AUTH 连接进行中（事件驱动等待期间防重入）
  bool connectBusy = false;
  // 批次④：设备页双树（源端权限 shares / 消费端授权 grants），事件桥联动重拉
  List<ShareEntry> shares = const [];
  List<GrantEntry> grants = const [];
  // 批次⑥：统计双视图（源端「我的统计」/ 消费端「使用统计」），事件桥联动重拉
  List<OutStatView> statsOut = const [];
  List<UseStatView> statsUse = const [];
  void commit() => notifyListeners();

  /// 分组域刷新（批次⑤）：我的分组 + 连接分组清单；演示源跳过（分组页走演示常量）
  Future<void> refreshGroups() async {
    final r = repo;
    if (demoMode || r is! FabricRepository) return;
    try {
      myGroup = await r.groupCreated() ? await r.groupMyView() : null;
      joinedGroups = await r.groupJoinedViews();
      commit();
    } catch (e) {
      // 组域刷新失败不阻断其余页（G 离线时 joinedViews 已按 null 降级）
      debugPrint('[backend] 分组域刷新失败：$e');
    }
  }

  /// 统计双视图刷新（批次⑥ AC-5）：记账面是本地事实，事件驱动重拉；demoMode 跳过
  Future<void> refreshStats() async {
    final r = repo;
    if (demoMode || r is! FabricRepository) return;
    try {
      statsOut = await r.outStats();
      statsUse = await r.useStats();
      commit();
    } catch (e) {
      debugPrint('[backend] 统计刷新失败：$e');
    }
  }

  /// 会话在线态（批次② AC-6 接真）：Fabric 模式查实时快照；演示模式沿用演示
  /// 常量（demoOnline 为 chatPeerMeta 现状口径）；分组会话（g: 前缀）在线态
  /// 批次⑦精确化：我的分组（本端在组内）恒在线；连接分组按快照态（null = G 不可达离线）
  bool peerOnline(String key, bool demoOnline) {
    if (demoMode) return demoOnline;
    if (key.startsWith('g:')) {
      final gid = key.substring(2);
      if (myGroup?.id == gid) return true;
      return joinedGroups[gid] != null;
    }
    return peers.any((p) => p.shortId == key);
  }

  // ── 最近连接持久化（批次③ AC-2）──
  static const _recentsKey = 'swallowdesk.recents';
  static const _recentsLimit = 10;

  /// 启动装载（Fabric 模式才调；脏数据解析失败按空处理，不阻塞启动）
  Future<void> loadRecents() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getStringList(_recentsKey) ?? const <String>[];
      final list = <RecentEntry>[];
      for (final s in raw) {
        try {
          list.add(RecentEntry.fromJson(jsonDecode(s) as Map<String, Object?>));
        } catch (_) {}
      }
      recents = list;
    } catch (e) {
      debugPrint('[recents] 装载失败，按空处理：$e');
      recents = const [];
    }
  }

  /// 记录一次成功连接：同设备去重（更新 ts）并置顶，上限 10 条
  Future<void> addRecent(RecentEntry e) async {
    final rest = [for (final r in recents) if (r.shortId != e.shortId) r];
    recents = [e, ...rest];
    if (recents.length > _recentsLimit) recents = recents.sublist(0, _recentsLimit);
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setStringList(_recentsKey, [for (final r in recents) jsonEncode(r.toJson())]);
    } catch (err) {
      debugPrint('[recents] 持久化失败：$err');
    }
  }

  /// 批次④：设备页双树重拉（基座源；事件桥与页面动作完成后调用）
  Future<void> refreshDeviceTree() async {
    if (demoMode) return;
    try {
      shares = await repo.shares();
      grants = await repo.grants();
    } catch (e) {
      debugPrint('[backend] 设备树拉取失败：$e');
    }
    commit();
  }
}

const _navItems = [
  (label: '首页', icon: 'monitor'),
  (label: '传输', icon: 'folder'),
  (label: '设备', icon: 'key'),
  (label: '分组', icon: 'users'),
  (label: '统计', icon: 'chart'),
  (label: '设置', icon: 'gear'),
];

void main() {
  runApp(const SwallowdeskApp());
}

class SwallowdeskApp extends StatefulWidget {
  const SwallowdeskApp({super.key});
  @override
  State<SwallowdeskApp> createState() => _SwallowdeskAppState();
}

class _SwallowdeskAppState extends State<SwallowdeskApp> with WidgetsBindingObserver {
  final AppState state = AppState();

  @override
  void initState() {
    super.initState();
    // 监听系统深浅色切换：主题为"跟随系统"时重建取色
    WidgetsBinding.instance.addObserver(this);
    // 批次①：启动即探测基座数据源（优先 Fabric，失败回退演示数据）
    _initBackend();
  }

  /// 基座数据源探测 + 身份拉取（首页设备代码 / rail 状态显示）
  Future<void> _initBackend() async {
    try {
      final repo = await AppRepository.detect();
      final id = await repo.init();
      state.repo = repo;
      state.shortId = id.shortId;
      state.peerId = id.peerId;
      // 批次④修复：demoMode 必须先于事件桥赋值——refreshDeviceTree 首拉
      // 在 _bridgeEvents → _refreshPeers 内执行，赋值后置会让首拉读到
      // 默认 true 被短路，设备树永不装载（GUI 取证确认的初始化时序缺陷）
      state.demoMode = repo is DemoRepository;
      debugPrint('[backend] 基座数据源就绪 shortId=${id.shortId}');
      // 批次③：签发本机临时口令（明文仅本次可见，重启重签；失败不阻断身份面）
      try {
        final tk = await repo.tempTokenRotate('swallowdesk', 3600);
        state.tokenPlain = tk.plaintext;
        state.tokenId = tk.token.id;
      } catch (e) {
        debugPrint('[backend] 临时口令签发失败：$e');
      }
      // 批次③：装载最近连接（shared_preferences 持久化）
      await state.loadRecents();
      // 批次②：事件桥只接基座源（演示源空流会立即 onDone，禁止订阅）
      await _bridgeEvents(repo);
    } catch (e) {
      // 基座拉起异常 → 显式回退演示数据源（禁止静默混用），原因落日志可观测
      debugPrint('[backend] 基座未就绪，回退演示数据源：$e');
      final repo = DemoRepository();
      final id = await repo.init();
      state.repo = repo;
      state.shortId = id.shortId;
      state.peerId = id.peerId;
      state.demoMode = true;
    }
    state.commit();
  }

  /// 事件桥（批次②步骤2-3，AC-6）：订阅基座事件流，任何事件只触发
  /// "重拉 peers 快照 + commit"，不在事件里解析状态（触发器原则）。
  /// 订阅后立即拉一次全量快照兜底（broadcast lag 容错）；流断开延时重订阅。
  Future<void> _bridgeEvents(AppRepository repo) async {
    await _refreshPeers(repo);
    repo.events().listen(
      (_) => _refreshPeers(repo),
      onDone: () {
        debugPrint('[backend] 事件流断开，5s 后重订阅');
        Future.delayed(const Duration(seconds: 5), () => _bridgeEvents(repo));
      },
      onError: (Object e) => debugPrint('[backend] 事件流错误：$e'),
    );
  }

  /// 重拉实时对端快照并刷新 UI
  Future<void> _refreshPeers(AppRepository repo) async {
    try {
      state.peers = await repo.peers();
      // 联调可观测：快照摘要落日志（AC-6 在线态翻转证据链）
      debugPrint('[backend] peers 快照刷新 ${state.peers.length}: '
          '${state.peers.map((p) => '${p.shortId}/${p.direction}').join(" ")}');
      state.commit();
    } catch (e) {
      debugPrint('[backend] peers 快照拉取失败：$e');
    }
    // 批次④：设备页双树随事件联动重拉（used 计数等运行态面）
    await state.refreshDeviceTree();
    // 批次⑤：分组域随事件联动重拉（成员在线态比对 + 组快照可达性）
    await state.refreshGroups();
    // 批次⑥：统计双视图随事件联动重拉（记账在会话关闭时聚合）
    await state.refreshStats();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() => state.commit();

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: state,
      builder: (context, _) {
        // 生效深色 = 设置值（0 亮 / 1 深 / 2 跟随系统）；先定 AppColors 色板再建树，保证同帧取色一致
        final sysDark = WidgetsBinding
            .instance.platformDispatcher.platformBrightness == Brightness.dark;
        AppColors.dark = switch (state.theme) { 0 => false, 1 => true, _ => sysDark };
        return MaterialApp(
          title: 'Swallowdesk',
          debugShowCheckedModeBanner: false,
          theme: appTheme(false),
          darkTheme: appTheme(true),
          themeMode: switch (state.theme) {
            0 => ThemeMode.light,
            1 => ThemeMode.dark,
            _ => ThemeMode.system,
          },
          home: AppShell(state: state),
        );
      },
    );
  }
}

class AppShell extends StatefulWidget {
  final AppState state;
  const AppShell({super.key, required this.state});
  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  // 全局状态由 SwallowdeskApp 持有（主题切换需在其层重建 MaterialApp）
  AppState get state => widget.state;

  /// 数字键 1-6 切页（对应原型）；正在输入文本时不拦截
  bool _typing() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    var found = false;
    ctx.visitAncestorElements((e) {
      if (e.widget is EditableText) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent ev) {
    if (ev is! KeyDownEvent && ev is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (_typing()) return KeyEventResult.ignored;
    if (ev.logicalKey.keyLabel == 'Escape') {
      if (state.emoOpen) {
        state.emoOpen = false;
        state.commit();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    final idx = int.tryParse(ev.logicalKey.keyLabel);
    if (idx != null && idx >= 1 && idx <= 6) {
      state.page = idx - 1;
      state.emoOpen = false;
      state.commit();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 会话缺省（批次⑦接真）：真实模式取 peers 首个 → 我的分组 → 连接分组，全空返回空串（传输页空态）；demo 沿用假消息键序
  String _chatFirst(AppState state) {
    if (state.demoMode) return chatMsgs.keys.first;
    if (state.peers.isNotEmpty) return state.peers.first.shortId;
    if (state.myGroup != null) return 'g:${state.myGroup!.id}';
    return state.joinedGroups.keys.isNotEmpty ? 'g:${state.joinedGroups.keys.first}' : '';
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      child: AnimatedBuilder(
        animation: state,
        builder: (context, _) {
          // 会话缺省（批次⑦接真）：用户未选择时取真实清单首个；demo 沿用假消息键序
          final chat = state.chatTarget ?? _chatFirst(state);
          final page = switch (state.page) {
            0 => HomePage(state: state),
            1 => TransferPage(state: state, current: chat),
            2 => DevicePage(state: state),
            3 => GroupsPage(state: state),
            4 => StatsPage(state: state),
            _ => SettingsPage(state: state),
          };
          return Scaffold(
            body: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildRail(context, chat),
                Expanded(child: page),
              ],
            ),
          );
        },
      ),
    );
  }

  /// 左侧导航 rail（168px 微灰底，与原型一致）
  Widget _buildRail(BuildContext context, String chat) {
    return Container(
      width: 168,
      decoration: BoxDecoration(
        color: AppColors.navBg,
        border: Border(right: BorderSide(color: AppColors.line)),
      ),
      padding: const EdgeInsets.all(10),
      child: Column(children: [
        // 本机信息卡（me）
        Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(color: AppColors.panel2, borderRadius: BorderRadius.circular(12)),
          child: Row(children: [
            Container(
              width: 34, height: 34,
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: [AppColors.accent, Color(0xFF5a8dff)]),
                borderRadius: BorderRadius.all(Radius.circular(999)),
              ),
              alignment: Alignment.center,
              child: const Text('我', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 14)),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(Me.name, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, height: 1.3), maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 1),
                Row(children: [
                  Container(width: 6, height: 6, decoration: BoxDecoration(color: state.demoMode ? AppColors.dim : AppColors.ok, shape: BoxShape.circle)),
                  const SizedBox(width: 4),
                  // Flexible：rail 窄时状态文字省略号，防溢出
                  Flexible(child: Text(state.demoMode ? '演示数据 · 基座未接入' : 'fabric 节点在线', style: mono(10, color: state.demoMode ? AppColors.dim : AppColors.ok), maxLines: 1, overflow: TextOverflow.ellipsis)),
                ]),
              ]),
            ),
          ]),
        ),
        // 六页导航
        for (var i = 0; i < _navItems.length; i++) _navBtn(context, i),
        const Spacer(),
        // 关于（占位演示）
        MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: () => showAppToast(context, 'Swallowdesk · 基于 PeerFabric 基座（原型演示）'),
            child: Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), color: state.page == 99 ? AppColors.accentBg : Colors.transparent),
              child: Row(children: [
                LineIcon('shield', size: 17, color: AppColors.dim),
                SizedBox(width: 10),
                Text('关于', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: AppColors.dim)),
              ]),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _navBtn(BuildContext context, int i) {
    final it = _navItems[i];
    final on = state.page == i;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () {
          state.page = i;
          state.emoOpen = false;
          state.commit();
        },
        child: Container(
          height: 40,
          margin: const EdgeInsets.symmetric(vertical: 2),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: on ? AppColors.accentBg : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(children: [
            LineIcon(it.icon, size: 17, color: on ? AppColors.accent : AppColors.dim),
            const SizedBox(width: 10),
            Text(it.label, style: TextStyle(
              fontSize: 13,
              fontWeight: on ? FontWeight.w600 : FontWeight.w500,
              color: on ? AppColors.accent : AppColors.dim,
            )),
            if (i == 1) ...[
              const Spacer(),
              Text('${chatMsgs.length}', style: mono(10, color: on ? AppColors.accent : AppColors.faint)),
            ],
          ]),
        ),
      ),
    );
  }
}
