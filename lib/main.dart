import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'data.dart';
import 'hotkeys.dart';
import 'icons.dart';
import 'logger.dart';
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
/// 被控会话运行态（批次⑥ TwinDesk 口径）：控制方设备 + 连接时长 + 输入锁定开关。
/// minimized=false 弹窗展开形态 / true 顶栏常驻条形态。
class RcControlledView {
  final String peer;
  final DateTime since;
  bool minimized;
  bool locked;
  RcControlledView({required this.peer, required this.since, this.minimized = false, this.locked = false});

  /// 已连接时长文案（mm:ss / h:mm:ss）
  String elapsed() {
    final d = DateTime.now().difference(since);
    final h = d.inHours, m = d.inMinutes.remainder(60), s = d.inSeconds.remainder(60);
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }
}

class AppState extends ChangeNotifier {
  AppState() {
    // 复制域记录钩子注册（spec 2026-12-08：copyText 无法反向依赖全局状态，
    // 由本装配点把复制动作接进 logger.user，只记动作不记内容）
    logCopyAction = (action) => logger.user(action);
  }

  int page = 0; // 0 首页 … 5 设置
  int dtab = 0, gtab = 0, stab = 0; // 设备 / 分组 / 统计 页双子页签
  final Set<String> openShares = {}; // 设备树展开态（原型口径：默认收起）
  final Set<String> openGrants = {};
  String? chatTarget; // 传输页当前会话（null → 取首个）
  bool emoOpen = false; // 表情面板
  // 设置开关（对应基座：接受传入连接 / 局域网发现默认关）
  bool allowConn = true, autoStart = false, notify = true, discover = false;
  int theme = 0; // 0 亮色 1 深色 2 跟随系统（驱动 MaterialApp themeMode + AppColors 双色板）
  String? fixedPwd; // 本机固定口令（2026-12-03 接通：用户自设，经 tokenFixedSet 覆盖写，明文不回显）
  String? fixedPlain; // 固定口令明文（2026-12-03 UI：仅本会话内存暂存，设置成功后可查看/复制；重启后基座不回显则不可见）
  // 身份面（批次①）：数据源探测后填充；demoMode=true 时页面显示「基座未加载」空态
  AppRepository repo = DemoRepository();
  bool demoMode = true;
  String shortId = ''; // 基座 init 后填充；demoMode 留空（页面显示「基座未加载」占位）
  String peerId = '';
  // 实时对端快照（批次② AC-6）：事件只驱动重拉此快照，不携带状态（触发器原则）
  List<PeerSnapshot> peers = const [];
  // 批次⑤：分组域状态（demoMode 跳过刷新、页面走「基座未加载」空态；基座模式走 repository）
  GroupView? myGroup; // 我的分组（G 面权威视图；未创建 = null）
  Map<String, GroupView?> joinedGroups = {}; // 连接分组（组 id → 快照；G 不可达 = null）
  String? groupTokenPlain; // 组口令明文（签发/轮换响应缓存，重启后不可再取——邀请展示用）
  // 批次③：本机临时口令（内存态；明文仅签发响应可见，重启重签）
  String? tokenPlain;
  String? tokenId;
  // 2026-12-03 别名能力：shortId → 别名备注映射（shared_preferences 持久化；
  // 本机别名存自身 shortId 键位；对端广播别名 u10 接通后在 aliasOf 内优先返回）
  Map<String, String> localAlias = {};
  /// 本机别名（独立持久化键：init 时本机 shortId 未知，重启广播必须独立读取）
  String? ownAlias;
  static const _aliasKey = 'swallowdesk.alias';
  static const _ownAliasKey = 'swallowdesk.alias.own';
  // 批次③：最近连接（shared_preferences 持久化，同设备去重置顶，上限 10 条）
  List<RecentEntry> recents = const [];
  // 批次③：AUTH 连接进行中（事件驱动等待期间防重入）
  bool connectBusy = false;
  // 批次②：会话域（气泡数据源 = 各会话键位下的消息列表；key = 设备 shortId）
  Map<String, List<ChatMsg>> liveMsgs = {};
  String recvDirPath = '~/Downloads/Swallowdesk';
  /// 登记点 rendezvous 地址（ticket 05；绑定层 rendezvous.toml 真相源，空 = 未设置仅 mDNS）
  String rdzAddr = '';
  final Set<String> _histLoaded = {}; // 会话历史懒装载标记
  // 批次④：设备页双树（源端权限 shares / 消费端授权 grants），事件桥联动重拉
  List<ShareEntry> shares = const [];
  List<GrantEntry> grants = const [];
  // 批次⑥：统计双视图（源端「我的统计」/ 消费端「使用统计」），事件桥联动重拉
  List<OutStatView> statsOut = const [];
  List<UseStatView> statsUse = const [];
  // 批次③：屏幕共享进行中（传输页 monitor 工具按钮状态：on=再点即停止）
  bool castSharing = false;
  // 批次⑥ TwinDesk 口径：被控会话运行态（常驻条 + 锁定开关；controlledStart/Stop 生命周期）
  RcControlledView? rcCtl;
  // 应用日志器（双层接口：分级记录 → 存储落盘；记录开关/目录由启动装配读持久化值校正，
  // 目录未持久化时用平台默认：macOS ~/Library/Logs/Swallowdesk，Windows %APPDATA%\Swallowdesk\logs）
  final AppLogger logger = AppLogger(storage: SizeRotatingStorage(dir: defaultLogDir()));
  /// 当前日志目录（设置页「日志」分区显示与切换用；与 logger.storage 保持同步）
  String logDirPath = defaultLogDir();
  /// 日志读取面（查看界面数据源；与 logger.storage 同目录，目录切换时两者同步更换）
  LogReader logReader = SizeRotatingLogReader(dir: defaultLogDir());
  void commit() => notifyListeners();

  /// 打开设备会话窗（ticket 01：AUTH 后/设备页入口跳转）：
  /// 切传输页 + 定位目标会话 + 懒装载本地历史；离线设备由传输页
  /// 现有口径呈现（离线徽章 + 输入禁用，历史可看）
  void openChatSession(String shortId) {
    page = 1; // 传输页（_navItems 首页/传输/设备… 的 index 1）
    chatTarget = shortId;
    ensureHistory(shortId);
    commit();
  }

  /// 分组域刷新（批次⑤）：我的分组 + 连接分组清单；demoMode 跳过（页面走「基座未加载」空态）
  Future<void> refreshGroups() async {
    final r = repo;
    if (demoMode || r is! FabricRepository) return;
    try {
      myGroup = await r.groupCreated() ? await r.groupMyView() : null;
      joinedGroups = await r.groupJoinedViews();
      commit();
    } catch (e) {
      // 组域刷新失败不阻断其余页（G 离线时 joinedViews 已按 null 降级）
      logger.warn('backend', '分组域刷新失败：$e');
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
      logger.warn('backend', '统计刷新失败：$e');
    }
  }

  /// 会话在线态（批次② AC-6 接真）：Fabric 模式查实时快照；demoMode 沿用调用方
  /// 给定值（真实分支渲染对端恒按离线处理）；分组会话（g: 前缀）在线态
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

  // ── 设备别名（2026-12-03）──

  /// 启动装载别名映射（脏数据按空处理不阻塞）；ownAlias 用于 init 广播
  Future<void> loadAlias() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_aliasKey);
      if (raw != null) {
        final dec = (jsonDecode(raw) as Map).cast<String, Object?>();
        localAlias = dec.map((k, v) => MapEntry(k, v as String));
      }
      // 本机别名独立存键：init 时本机 shortId 未知，重启广播必须独立读取
      ownAlias = sp.getString(_ownAliasKey);
    } catch (e) {
      logger.warn('alias', '别名装载失败，按空处理：$e');
    }
  }

  /// 设置设备别名（空串 = 清除该设备别名），持久化后刷新 UI
  Future<void> setAlias(String shortId, String alias) async {
    final a = alias.trim();
    if (a.isEmpty) {
      localAlias.remove(shortId);
    } else {
      localAlias[shortId] = a;
    }
    commit();
    // 设置变更记录点（spec user story 12；别名文本属用户输入内容不入日志，只记设备代码）
    logger.user('alias.set', fields: {'peer': shortId});
    // 本机别名 → 同步写独立键（下次重启 init 广播生效；基座构造期固定）
    if (shortId == this.shortId) ownAlias = a.isNotEmpty ? a : null;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_aliasKey, jsonEncode(localAlias));
      if (shortId == this.shortId) {
        if (ownAlias != null) {
          await sp.setString(_ownAliasKey, ownAlias!);
        } else {
          await sp.remove(_ownAliasKey);
        }
      }
    } catch (e) {
      logger.warn('alias', '别名持久化失败：$e');
    }
  }

  /// 设备显示名（别名能力显示规则）：对端广播别名（identify agent_version 交换，
  /// peers 快照携带）优先 → 本机备注映射 → 设备代码
  String aliasOf(String? peerId, String shortId) {
    // 广播别名优先（peerId 匹配实时快照；空串按未广播处理）
    if (peerId != null) {
      for (final p in peers) {
        if (p.peerId == peerId) {
          final b = p.alias;
          if (b != null && b.isNotEmpty) return b;
          break;
        }
      }
    }
    final local = localAlias[shortId];
    return (local != null && local.isNotEmpty) ? local : shortId;
  }

  /// 设备完整显示（2026-12-03 二轮）：优先别名，别名后附“(设备代码)”；
  /// 无别名时仅显示分组格式的设备代码
  String devLabelOf(String? peerId, String shortId) {
    final a = aliasOf(peerId, shortId);
    return a == shortId ? formatSid(shortId) : aliasSidLabel(a, shortId);
  }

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
      logger.warn('recents', '最近连接装载失败，按空处理：$e');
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
      logger.warn('recents', '最近连接持久化失败：$err');
    }
  }

  // ── 会话域（批次② AC-2/AC-3：消息流 + 历史持久化 + 接收目录）──
  static const _chatHistPrefix = 'swallowdesk.chat.';
  static const _chatHistLimit = 200; // 决议 3：聊天历史仅本地，每会话上限 200 条
  static const _recvDirKey = 'swallowdesk.recvDir';

  /// 会话消息列表（懒初始化）
  List<ChatMsg> msgsOf(String key) => liveMsgs.putIfAbsent(key, () => []);

  /// 打开会话时懒装载本地历史（决议 3：JSON 每会话一 key，脏数据按空处理不阻塞）
  Future<void> ensureHistory(String key) async {
    if (_histLoaded.contains(key)) return;
    _histLoaded.add(key);
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getStringList('$_chatHistPrefix$key') ?? const <String>[];
      final hist = <ChatMsg>[];
      for (final s in raw) {
        try {
          hist.add(ChatMsg.fromJson(jsonDecode(s) as Map<String, Object?>));
        } catch (_) {}
      }
      // 事件桥可能已先落实时消息：历史在前合并，避免丢气泡
      final cur = liveMsgs[key];
      liveMsgs[key] = [...hist, ...?cur];
      if (cur != null && cur.isNotEmpty) commit();
    } catch (e) {
      logger.warn('chat', '历史装载失败 $key：$e');
    }
  }

  /// 追加一条消息（收/发共用）+ 落盘
  Future<void> addLiveMsg(String key, ChatMsg m) async {
    msgsOf(key).add(m);
    commit();
    await saveHistory(key);
  }

  /// 会话消息落盘（限 200 条，超出裁剪最旧）
  Future<void> saveHistory(String key) async {
    try {
      final msgs = liveMsgs[key];
      if (msgs == null) return;
      final trimmed =
          msgs.length > _chatHistLimit ? msgs.sublist(msgs.length - _chatHistLimit) : msgs;
      final sp = await SharedPreferences.getInstance();
      await sp.setStringList(
          '$_chatHistPrefix$key', [for (final m in trimmed) jsonEncode(m.toJson())]);
    } catch (e) {
      logger.warn('chat', '历史落盘失败 $key：$e');
    }
  }

  /// Esc 断开当前会话（设置页快捷键口径）：拆除本端 chat 隧道（Rust 发 CLOSE +
  /// 停泵 + 清会话表）；会话视图保留（历史可看），下次发送自动重拨。
  /// demoMode / 分组会话（g: 前缀无 chat 隧道）静默忽略。
  /// 返回 true = 实际拆除了一个会话隧道（调用方据此弹 toast）
  Future<bool> disconnectChat() async {
    final t = chatTarget;
    if (demoMode || t == null || t.isEmpty || t.startsWith('g:')) return false;
    try {
      final closed = await repo.chatClose(t);
      // 断开记录点（spec user story 12；只记设备代码与会话是否存在）
      logger.user('chat.close', fields: {'peer': t, 'closed': closed});
      return closed;
    } catch (e) {
      logger.warn('chat', '会话断开失败：$e');
      return false;
    }
  }

  /// 更改接收目录（设置页；基座运行期生效 + shared_preferences 持久化，启动时恢复）
  Future<void> changeRecvDir(String dir) async {
    recvDirPath = dir;
    commit();
    // 设置变更记录点（spec user story 12：知道配置何时被改动；只记路径元数据）
    logger.user('recvDir.set', fields: {'dir': dir});
    if (demoMode) return;
    try {
      await repo.setRecvDir(dir);
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_recvDirKey, dir);
    } catch (e) {
      logger.warn('recvDir', '接收目录更改失败：$e');
    }
  }

  /// 更改登记点地址（ticket 05）：绑定层 rendezvous.toml 持久化（0600），重启生效；
  /// 空串 = 清除（回退仅 mDNS）。校验失败（格式非法）由此上抛给设置页 toast 展示
  Future<void> changeRendezvous(String addr) async {
    if (demoMode) throw StateError('基座未加载');
    // 校验/写盘失败在改本地态之前抛出，避免 UI 显示与基座实际值脱节
    await repo.setRendezvousAddr(addr);
    rdzAddr = addr;
    commit();
    logger.user('rendezvous.set', fields: {'addr': addr.isEmpty ? '(cleared)' : addr});
  }

  // ── 局域网自动发现（mdns 接真：基座构造期固定，重启生效）──
  static const _mdnsKey = 'swallowdesk.mdns';

  /// 启动装载发现开关（init 传入基座；装载失败按默认关闭不阻塞启动）
  Future<void> loadDiscover() async {
    try {
      final sp = await SharedPreferences.getInstance();
      discover = sp.getBool(_mdnsKey) ?? false;
    } catch (e) {
      logger.warn('mdns', '发现开关装载失败，按默认关闭：$e');
    }
  }

  /// 设置局域网自动发现开关（仅持久化，下次 init 生效——运行期不切换）
  Future<void> setDiscover(bool v) async {
    discover = v;
    commit();
    // 设置变更记录点（spec user story 12：知道配置何时被改动）
    logger.user('mdns.set', fields: {'on': v});
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_mdnsKey, v);
    } catch (e) {
      logger.warn('mdns', '发现开关持久化失败：$e');
    }
  }

  /// 批次④：设备页双树重拉（基座源；事件桥与页面动作完成后调用）
  Future<void> refreshDeviceTree() async {
    if (demoMode) return;
    try {
      shares = await repo.shares();
      grants = await repo.grants();
    } catch (e) {
      logger.warn('backend', '设备树拉取失败：$e');
    }
    commit();
  }
}

/// 全局 Navigator key：事件桥回调等"树外 context"场景经此定位 Overlay 弹 toast
final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();

/// ticket 07：全局快捷键装配器（呼出主窗 = show + focus；设置页修改绑定共用此实例）
final globalHotkeys = GlobalHotkeys(onReveal: () async {
  await windowManager.show();
  await windowManager.focus();
});

const _navItems = [
  (label: '首页', icon: 'monitor'),
  (label: '传输', icon: 'folder'),
  (label: '设备', icon: 'key'),
  (label: '分组', icon: 'users'),
  (label: '统计', icon: 'chart'),
  (label: '设置', icon: 'gear'),
];

void main() async {
  // window_manager 的 MethodCallHandler 必须在 binding 就绪后注册（先于 runApp）
  WidgetsFlutterBinding.ensureInitialized();
  // 2026-12-03 UI 优化：隐藏 macOS 系统标题栏与红绿灯，改由右区顶部
  // 自定义标题栏（AppTitleBar）提供窗口控制；必须先于 runApp 就绪
  await windowManager.ensureInitialized();
  // 2026-12-03 三端 UI 对齐：初始尺寸/位置以此处为唯一权威（1180×760 居中），
  // 三端 runner 默认值仅兜底首帧；最小尺寸与 macOS 原生 minSize 对齐
  await windowManager.waitUntilReadyToShow(const WindowOptions(
    titleBarStyle: TitleBarStyle.hidden,
    size: Size(1180, 760),
    center: true,
    minimumSize: Size(960, 640),
  ), () async {
    // 隐藏系统标题栏 + 红绿灯（windowButtonVisibility 仅 macOS 生效）
    await windowManager.setTitleBarStyle(TitleBarStyle.hidden,
        windowButtonVisibility: false);
    await windowManager.show();
  });
  // ticket 07：全局快捷键装配（绑定持久化 sp，注册失败仅日志不阻断启动，
  // 冲突反馈在设置页修改路径）
  await globalHotkeys.init(onError: (msg) => debugPrint('[hotkey] $msg'));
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
    // 日志系统先于基座装配（初始化链本身即日志记录点：基座加载成败/回退原因）
    _initLogger();
  }

  /// 日志系统配置装载（shared_preferences：记录开关 + 日志目录）。
  /// 装载失败按默认装配继续不阻断初始化链；完成后才探测基座数据源。
  Future<void> _initLogger() async {
    try {
      final sp = await SharedPreferences.getInstance();
      state.logger.enabled = sp.getBool(logEnabledPrefKey) ?? true;
      final dir = sp.getString(logDirPrefKey);
      if (dir != null && dir != state.logDirPath) {
        state.logger.storage = SizeRotatingStorage(dir: dir);
        state.logDirPath = dir;
      }
    } catch (e) {
      debugPrint('[logger] 配置装载失败，按默认装配：$e');
    }
    // 批次①：启动即探测基座数据源（优先 Fabric，失败回退空数据源）
    _initBackend();
  }

  /// 基座数据源探测 + 身份拉取（首页设备代码 / rail 状态显示）
  Future<void> _initBackend() async {
    try {
      final repo = await AppRepository.detect(log: state.logger); // 回退原因落应用日志
      // 2026-12-03：别名先于 init 装载（init 传入 NodeConfig.alias 广播给其他设备）
      await state.loadAlias();
      // 局域网发现开关装载（重启生效项：init 传入基座，运行期不切换）
      await state.loadDiscover();
      final id = await repo.init(alias: state.ownAlias, mdns: state.discover);
      state.repo = repo;
      state.shortId = id.shortId;
      state.peerId = id.peerId;
      // 批次④修复：demoMode 必须先于事件桥赋值——refreshDeviceTree 首拉
      // 在 _bridgeEvents → _refreshPeers 内执行，赋值后置会让首拉读到
      // 默认 true 被短路，设备树永不装载（GUI 取证确认的初始化时序缺陷）
      state.demoMode = repo is DemoRepository;
      // 初始化链记录点（spec user story 11）：数据源就绪模式 + 本机设备代码
      state.logger.user('backend.init',
          fields: {'mode': state.demoMode ? 'demo' : 'fabric', 'shortId': id.shortId});
      // 批次③：签发本机临时口令（明文仅本次可见，重启重签；失败不阻断身份面）
      try {
        final tk = await repo.tempTokenRotate('swallowdesk', 3600);
        state.tokenPlain = tk.plaintext;
        state.tokenId = tk.token.id;
        // 口令记录点：只记元数据（不记明文/口令 id——键名含 token 会被脱敏）
        state.logger.user('tempPwd.rotate', fields: {'ok': true});
      } catch (e) {
        state.logger.warn('backend', '临时口令签发失败：$e');
      }
      // 2026-12-03 双实例实测修复：固定口令设置态回读——tokenFixedSet 仅在
      // 内存标记 fixedPwd，重启后首页恒显"未设置"；从基座 tokenList 回读
      // fixed 存在性补齐（明文仍不出基座，只回读"是否已设置"）
      if (!state.demoMode) {
        try {
          final tokens = await repo.tokenList();
          if (tokens.any((t) => t.fixed)) state.fixedPwd = 'set';
        } catch (e) {
          state.logger.warn('backend', '固定口令状态回读失败：$e');
        }
      }
      // 批次③：装载最近连接（shared_preferences 持久化）
      await state.loadRecents();
      // 批次②：接收目录恢复（Rust 默认值 → 用户上一次选择覆盖；失败不阻断）
      try {
        var dir = await repo.recvDir();
        final saved = await SharedPreferences.getInstance()
            .then((sp) => sp.getString(AppState._recvDirKey));
        if (saved != null && saved != dir) {
          await repo.setRecvDir(saved);
          dir = saved;
        }
        state.recvDirPath = dir;
      } catch (e) {
        state.logger.warn('backend', '接收目录恢复失败：$e');
      }
      // ticket 05：登记点地址恢复（绑定层 rendezvous.toml 真相源，无需 sp 覆盖；失败不阻断）
      try {
        state.rdzAddr = await repo.rendezvousAddr();
      } catch (e) {
        state.logger.warn('backend', '登记点地址恢复失败：$e');
      }
      // 批次②：会话域事件桥（聊天/传输，演示源空流禁止订阅）
      _bridgeChat(repo);
      _bridgeTransfer(repo);
      // 批次③：实时流域事件桥（观众接入/断开弹窗提示、采集错误引导）
      _bridgeCast(repo);
      // 批次③：远控事件桥（被控弹窗提示 + 一键断开、结束/注入引导 toast）
      _bridgeRc(repo);
      // 批次⑥：输入锁定错误桥（钩子装配失败 → 中文引导 toast）
      _bridgeBlockInput(repo);
      // 批次②：事件桥只接基座源（演示源空流会立即 onDone，禁止订阅）
      await _bridgeEvents(repo);
    } catch (e) {
      // 基座拉起异常 → 显式回退空数据源（禁止静默混用），原因落日志可观测
      state.logger.error('backend', '基座未就绪，回退空数据源：$e');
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
    // 批次②收口：演示源空流立即 onDone，禁止订阅（否则 5s 重订阅死循环）
    if (state.demoMode) return;
    await _refreshPeers(repo);
    repo.events().listen(
      (_) => _refreshPeers(repo),
      onDone: () {
        state.logger.warn('backend', '事件流断开，5s 后重订阅');
        Future.delayed(const Duration(seconds: 5), () {
          state.logger.info('backend', '事件流重订阅');
          _bridgeEvents(repo);
        });
      },
      onError: (Object e) => state.logger.warn('backend', '事件流错误：$e'),
    );
  }

  /// 重拉实时对端快照并刷新 UI
  Future<void> _refreshPeers(AppRepository repo) async {
    try {
      state.peers = await repo.peers();
      // 联调可观测：快照摘要落日志（AC-6 在线态翻转证据链；事件频度低适合落盘）
      state.logger.info('backend', 'peers 快照刷新 ${state.peers.length}: '
          '${state.peers.map((p) => '${p.shortId}/${p.direction}').join(" ")}');
      state.commit();
    } catch (e) {
      state.logger.warn('backend', 'peers 快照拉取失败：$e');
    }
    // 批次④：设备页双树随事件联动重拉（used 计数等运行态面）
    await state.refreshDeviceTree();
    // 批次⑤：分组域随事件联动重拉（成员在线态比对 + 组快照可达性）
    await state.refreshGroups();
    // 批次⑥：统计双视图随事件联动重拉（记账在会话关闭时聚合）
    await state.refreshStats();
  }

  /// 聊天流桥接（批次② AC-2）：in 消息落会话气泡 + 持久化。
  /// 发送侧消息不经流（chat_send 不回显），由传输页发送动作直落 out 气泡
  void _bridgeChat(AppRepository repo) {
    if (state.demoMode) return;
    repo.chatEvents().listen(_onChatEv,
        onDone: () {
          state.logger.warn('chat', '聊天流断开，5s 后重订阅');
          Future.delayed(const Duration(seconds: 5), () => _bridgeChat(repo));
        },
        onError: (Object e) => state.logger.warn('chat', '聊天流错误：$e'));
  }

  void _onChatEv(ChatEvView e) {
    final n = DateTime.fromMillisecondsSinceEpoch(e.ts);
    final t =
        '${n.hour.toString().padLeft(2, '0')}:${n.minute.toString().padLeft(2, '0')}';
    // 会话收发记录点只记元数据（spec：消息正文严禁入日志，不记 e.text）
    state.logger.user('msg.recv', fields: {'peer': e.from, 'kind': e.kind});
    // ticket 06：语音消息（元帧 + 分片，绑定层已按传输目录落盘）→ voice 气泡
    final m = e.kind == 'voice'
        ? ChatMsg(
            k: 'voice',
            dir: 'in',
            t: t,
            sec: e.durSecs,
            wave: e.wave.map((w) => w.toDouble()).toList(),
            path: e.voicePath.isEmpty ? null : e.voicePath,
          )
        : ChatMsg(k: 'text', dir: 'in', tx: e.text, t: t);
    state.addLiveMsg(e.from, m);
  }

  /// 传输流桥接（批次② AC-3）：事件 → 会话气泡定位/更新。
  /// peer 双端均为对端设备代码 → 直接作会话定位键；发送气泡的 jobId 首个事件回填
  void _bridgeTransfer(AppRepository repo) {
    if (state.demoMode) return;
    repo.transferEvents().listen(_onTransferEv,
        onDone: () {
          state.logger.warn('fs', '传输流断开，5s 后重订阅');
          Future.delayed(const Duration(seconds: 5), () => _bridgeTransfer(repo));
        },
        onError: (Object e) => state.logger.warn('fs', '传输流错误：$e'));
  }

  void _onTransferEv(TransferEvView e) {
    final msgs = state.msgsOf(e.peer);
    final outIdx = _findBubble(msgs, e, 'out');
    final inIdx = _findBubble(msgs, e, 'in');
    switch (e.kind) {
      case 'progress':
        // total>0 才算进度（失败事件 total=0），99 封顶留待 done 事件收口
        int? pctOf() => e.total > 0 ? (e.bytes * 100 ~/ e.total).clamp(0, 99) : null;
        if (outIdx >= 0) {
          msgs[outIdx] = msgs[outIdx].copyWith(pct: pctOf(), jobId: e.jobId);
        } else if (inIdx >= 0) {
          msgs[inIdx] = msgs[inIdx].copyWith(pct: pctOf(), jobId: e.jobId);
        } else {
          // 纯接收视角首事件：补建 in 气泡随事件推进
          state.addLiveMsg(
              e.peer,
              ChatMsg(
                  k: 'file',
                  dir: 'in',
                  name: e.name,
                  size: fmtBytes(e.total > 0 ? e.total : e.bytes),
                  pct: pctOf() ?? 0,
                  done: false,
                  t: _hhmmNow(),
                  jobId: e.jobId));
          return;
        }
      case 'done':
        if (outIdx >= 0) {
          msgs[outIdx] =
              msgs[outIdx].copyWith(pct: 100, done: true, jobId: e.jobId);
        }
        if (inIdx >= 0) {
          msgs[inIdx] = msgs[inIdx].copyWith(pct: 100, done: true, jobId: e.jobId);
        } else if (outIdx < 0) {
          // 接收视角首事件即 done（无 progress 补发路径）：直接补建完成气泡
          state.addLiveMsg(
              e.peer,
              ChatMsg(
                  k: 'file',
                  dir: 'in',
                  name: e.name,
                  size: fmtBytes(e.bytes),
                  pct: 100,
                  done: true,
                  t: _hhmmNow(),
                  jobId: e.jobId));
          return;
        }
      case 'failed' || 'rejected':
        // 中断收敛（断点续传口径：ResumeKey 已落盘可续传）；接收侧未落盘不补泡
        if (outIdx >= 0) {
          msgs[outIdx] = msgs[outIdx].copyWith(done: true, jobId: e.jobId);
        }
        if (inIdx >= 0) msgs[inIdx] = msgs[inIdx].copyWith(done: true, jobId: e.jobId);
    }
    state.commit();
    state.saveHistory(e.peer);
  }

  /// 实时流域事件桥（批次③ AC-4 / 决议 4）：观众接入/断开 toast 提示 +
  /// 采集错误引导。观看窗的 watchEnded 由渲染窗自行关窗，此处不重复提示。
  void _bridgeCast(AppRepository repo) {
    if (state.demoMode) return;
    repo.castEvents().listen((e) {
      // 事件回调发生在树外：直接取 Navigator 内部 OverlayState 插入
      // （Overlay.of(Navigator.context) 向上找不到 Overlay——它在 Navigator 之下）
      final overlay = _navKey.currentState?.overlay;
      if (overlay == null) return;
      switch (e.kind) {
        case 'viewerJoined':
          showAppToastVia(overlay, '${formatSid(e.peer)} 正在观看你的屏幕');
        case 'viewerLeft':
          showAppToastVia(overlay, '${formatSid(e.peer)} 已停止观看');
        case 'providerError':
          showAppToastVia(overlay, e.reason);
      }
    },
        onDone: () {
          state.logger.warn('cast', '实时流断开，5s 后重订阅');
          Future.delayed(const Duration(seconds: 5), () => _bridgeCast(repo));
        },
        onError: (Object e) => state.logger.warn('cast', '实时流错误：$e'));
  }

  /// 被控弹窗开启态（防重复弹 + ControlledStop 自动 pop）
  bool _rcDialogOpen = false;

  /// 远控事件桥（批次③）：被控端接入弹窗提示（可一键断开）+ 结束/注入引导 toast
  /// （对齐 _bridgeCast 形态；树外回调经 _navKey overlay 插入）。观看窗输入
  /// 路径不在此桥（rcSendEvent 无事件回抛，控制端 v1 断开靠发送失败感知）。
  /// 批次⑥ TwinDesk 口径：接入/结束同步 rcCtl 运行态（常驻条 + 锁定开关）；
  /// 结束时自动解除输入锁定（防控制方异常断开后本机被锁死）。
  /// 注意：只订阅 rcEvents 一条流——两条流合订会在任一 onDone 重订阅时叠加另一条。
  void _bridgeRc(AppRepository repo) {
    if (state.demoMode) return;
    repo.rcEvents().listen((e) {
      final overlay = _navKey.currentState?.overlay;
      if (overlay == null) return;
      switch (e.kind) {
        case 'controlledStart':
          // 被控会话记录点（spec user story 8：知道谁在什么时候接入过）
          state.logger.user('rc.controlledStart', fields: {'peer': e.peer});
          state.rcCtl = RcControlledView(peer: e.peer, since: DateTime.now());
          state.commit();
          _showRcControlled(repo, e.peer);
        case 'controlledStop':
          state.logger.user('rc.controlledStop', fields: {'peer': e.peer, 'reason': e.reason});
          if (_rcDialogOpen) _navKey.currentState?.pop();
          if (state.rcCtl?.locked == true) {
            repo.rcBlockLocalInput(false).catchError((Object e) {});
          }
          state.rcCtl = null;
          state.commit();
          showAppToastVia(overlay, '${formatSid(e.peer)} 已停止控制：${e.reason}');
        case 'injectError':
          state.logger.warn('rc', '输入注入失败：${e.reason}');
          showAppToastVia(overlay, e.reason);
      }
    },
        onDone: () {
          state.logger.warn('rc', '远控流断开，5s 后重订阅');
          Future.delayed(const Duration(seconds: 5), () => _bridgeRc(repo));
        },
        onError: (Object e) => state.logger.warn('rc', '远控流错误：$e'));
  }

  /// 输入锁定错误流桥（钩子装配失败如 macOS 权限缺失 → 中文引导 toast）；
  /// onDone 只重订阅本条流，不叠加 rcEvents。
  void _bridgeBlockInput(AppRepository repo) {
    if (state.demoMode) return;
    repo.blockInputEvents().listen((msg) {
      final overlay = _navKey.currentState?.overlay;
      if (overlay != null) showAppToastVia(overlay, msg);
    },
        onDone: () {
          Future.delayed(const Duration(seconds: 5), () => _bridgeBlockInput(repo));
        },
        onError: (Object e) => state.logger.warn('lockin', '输入锁定流错误：$e'));
  }

  /// 被控端管控弹窗（批次⑥ TwinDesk 口径强化）：控制者设备名 + 连接时长常驻 +
  /// 本机输入锁定开关 + 最小化（顶栏常驻条形态）+ 一键断开。
  /// 重复接入不重复弹（_rcDialogOpen 守卫）；关闭路径含 barrier 点击。
  void _showRcControlled(AppRepository repo, String peer) {
    if (_rcDialogOpen) return;
    final nav = _navKey.currentState;
    if (nav == null) return;
    _rcDialogOpen = true;
    showAppDialog(nav.context, builder: (dctx) {
      return RcControlledPanel(state: state, repo: repo, onMinimize: () => Navigator.pop(dctx));
    }).whenComplete(() => _rcDialogOpen = false);
  }

  /// 文件气泡定位：jobId 精确匹配优先，fallback 同名未完成气泡（发送动作先造泡无 jobId）
  int _findBubble(List<ChatMsg> msgs, TransferEvView e, String dir) {
    for (var i = msgs.length - 1; i >= 0; i--) {
      final m = msgs[i];
      if (m.k != 'file' || m.dir != dir) continue;
      if (m.jobId != null) return m.jobId == e.jobId ? i : -1;
      if (m.name == e.name && m.done == false) return i;
    }
    return -1;
  }

  String _hhmmNow() {
    final n = DateTime.now();
    return '${n.hour.toString().padLeft(2, '0')}:${n.minute.toString().padLeft(2, '0')}';
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    globalHotkeys.dispose(); // ticket 07：退出注销全局热键（进程退出 OS 回收兜底）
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
          navigatorKey: _navKey, // 事件桥 toast 经此定位 Overlay（State.context 在 MaterialApp 之上找不到）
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
      // Esc 断开当前会话（设置页快捷键口径）：拆除本端 chat 隧道；
      // 分组会话（g: 前缀无隧道）与 demoMode 由 disconnectChat 内部忽略
      final t = state.chatTarget;
      if (state.page == 1 && !state.demoMode && t != null && t.isNotEmpty && !t.startsWith('g:')) {
        unawaited(state.disconnectChat().then((closed) {
          if (closed && mounted) showAppToast(context, '已断开当前会话');
        }));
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

  /// 会话缺省（批次②接真）：真实模式取 peers 首个 → 我的分组 → 连接分组，全空返回空串（传输页空态）；demoMode 返回空串走空态
  String _chatFirst(AppState state) {
    if (state.demoMode) return ''; // demoMode 不展示会话，传输页走「基座未加载」空态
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
          // 会话缺省（批次⑦接真）：用户未选择时取真实清单首个；demoMode 返回空串走空态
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
                // 右区顶部自定义标题栏（2026-12-03：红绿灯移除后的窗口控制替代）
                Expanded(child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const AppTitleBar(),
                    // 批次⑥ TwinDesk 口径：被控会话最小化后的顶栏常驻条
                    if (state.rcCtl?.minimized == true) RcControlledBar(state: state),
                    Expanded(child: page),
                  ],
                )),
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
        // 本机信息卡（me）：只保留 logo 占位 + 名称（2026-12-03 UI 简化）；
        // demoMode 显示「基座未加载」占位（基座未加载，无本机身份可展示）
        Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(color: AppColors.panel2, borderRadius: BorderRadius.circular(12)),
          child: Row(children: [
            // 应用 logo 占位（正式 logo 待替换）
            Container(
              width: 34, height: 34,
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: [AppColors.accent, Color(0xFF5a8dff)]),
                borderRadius: BorderRadius.all(Radius.circular(999)),
              ),
              alignment: Alignment.center,
              child: const Text('S', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 16)),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                state.demoMode ? '基座未加载' : '我的工作站',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  height: 1.3,
                  color: state.demoMode ? AppColors.faint : null,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ]),
        ),
        // 六页导航
        for (var i = 0; i < _navItems.length; i++) _navBtn(context, i),
        const Spacer(),
        // 关于
        MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: () => _showAbout(context, state),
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

  /// 关于对话框（ticket 08）：应用版本（pubspec 经原生打包注入，package_info 读取）
  /// + 基座构建信息（ffi_version 直读）+ 协议清单（protoOptions 同源）+ 开源致谢；
  /// 基座未加载时版本行提示不造数据。
  Future<void> _showAbout(BuildContext context, AppState state) async {
    final pkg = await PackageInfo.fromPlatform();
    String bind;
    try {
      bind = await state.repo.bindVersion();
    } catch (_) {
      bind = '基座未加载';
    }
    if (!context.mounted) return;
    await showAppDialog<void>(
      context,
      builder: (dctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const DlgHead('关于 Swallowdesk',
              desc: '基于 PeerFabric 基座的点对点协同桌面端；消息、语音、文件均为对端直连，不上传任何服务器。'),
          const SizedBox(height: 14),
          _aboutRow('版本', '${pkg.version} (${pkg.buildNumber})'),
          const SizedBox(height: 6),
          _aboutRow('基座', bind),
          const SizedBox(height: 14),
          const Text('协议目录', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          // 协议清单同源：直接引用 data.dart protoOptions（与设备页/统计页同一常量）
          Container(
            constraints: const BoxConstraints(maxHeight: 200),
            decoration: BoxDecoration(color: AppColors.panel2, borderRadius: BorderRadius.circular(8)),
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Column(children: [
                for (final (name, cap) in protoOptions)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(children: [
                      Expanded(child: Text(name, style: const TextStyle(fontSize: 12))),
                      Text(cap, style: mono(11, color: AppColors.faint)),
                    ]),
                  ),
              ]),
            ),
          ),
          const SizedBox(height: 14),
          const Text('开源致谢', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text(
            'Flutter · Rust · PeerFabric · flutter_rust_bridge · window_manager · shared_preferences · '
            'file_selector · hotkey_manager · record · audioplayers · package_info_plus · '
            'Noto Sans SC · JetBrains Mono',
            style: TextStyle(fontSize: 11, height: 1.6, color: AppColors.dim),
          ),
          const SizedBox(height: 16),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            ActButton('关闭', onTap: () => Navigator.pop(dctx)),
          ]),
        ],
      ),
    );
  }

  /// 关于对话框标签行（标签定宽对齐，值用等宽字体）
  Widget _aboutRow(String label, String value) => Row(
        children: [
          SizedBox(
            width: 44,
            child: Text(label, style: TextStyle(fontSize: 12, color: AppColors.dim)),
          ),
          Text(value, style: mono(12)),
        ],
      );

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
              Text('${state.liveMsgs.length}', style: mono(10, color: on ? AppColors.accent : AppColors.faint)),
            ],
          ]),
        ),
      ),
    );
  }
}

/// 被控会话管控面板（批次⑥ TwinDesk 口径，弹窗展开形态）：
/// 控制者设备名 + 连接时长常驻显示（1s 刷新）+ 本机输入锁定开关（rcBlockLocalInput，
/// 失败 toast 引导如 macOS 权限缺失）+ 最小化（顶栏常驻条形态）+ 一键断开。
class RcControlledPanel extends StatefulWidget {
  final AppState state;
  final AppRepository repo;
  final VoidCallback onMinimize;
  const RcControlledPanel({super.key, required this.state, required this.repo, required this.onMinimize});
  @override
  State<RcControlledPanel> createState() => _RcControlledPanelState();
}

class _RcControlledPanelState extends State<RcControlledPanel> {
  late final Timer _t;
  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _t.cancel();
    super.dispose();
  }

  /// 锁定开关切换（失败回滚显示态 + toast 错误文案，如 macOS 辅助功能权限缺失）
  Future<void> _toggleLock(bool on) async {
    try {
      await widget.repo.rcBlockLocalInput(on);
      // 锁定记录点（spec user story 8：锁定相关操作可追溯，只记开关态）
      widget.state.logger.user('lock.set', fields: {'on': on});
      if (mounted) setState(() => widget.state.rcCtl?.locked = on);
    } catch (e) {
      widget.state.logger.warn('lock', '输入锁定失败：$e');
      if (mounted) showAppToast(context, '输入锁定失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final rc = widget.state.rcCtl;
    if (rc == null) return const SizedBox.shrink(); // 会话已结束（弹窗兜底收口）
    final name = widget.state.devLabelOf(null, rc.peer);
    return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DlgHead('正在被控制', desc: '设备 $name 正在控制这台电脑（鼠标与键盘）。'),
          const SizedBox(height: 10),
          // 常驻条：设备名 + 已连接时长（TwinDesk 口径）
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: AppColors.panel2,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(children: [
              LineIcon('eye', size: 14, color: AppColors.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(name, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
              ),
              Text('已连接 ${rc.elapsed()}', style: mono(11, color: AppColors.dim)),
            ]),
          ),
          const SizedBox(height: 6),
          // 本机输入锁定开关（TwinDesk 口径：锁定期间本机键鼠被吞，仅对端注入生效）
          Row(children: [
            LineIcon('key', size: 14, color: AppColors.dim),
            const SizedBox(width: 8),
            const Expanded(
              child: Text('锁定本机键盘鼠标', style: TextStyle(fontSize: 12.5)),
            ),
            Switch(
              value: rc.locked,
              onChanged: (v) => _toggleLock(v),
              activeThumbColor: AppColors.accent,
            ),
          ]),
          const SizedBox(height: 14),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            ActButton('最小化', onTap: () {
              if (widget.state.rcCtl != null) widget.state.rcCtl!.minimized = true;
              widget.onMinimize();
            }),
            const SizedBox(width: 10),
            ActButton('一键断开', onTap: () async {
              widget.onMinimize();
              try {
                await widget.repo.rcDisconnect();
                widget.state.logger.user('rc.disconnect');
              } catch (e) {
                widget.state.logger.warn('rc', '一键断开失败：$e');
              }
            }),
          ]),
        ]);
  }
}

/// 被控会话顶栏常驻条（批次⑥ TwinDesk 口径，最小化形态）：设备名 + 时长 +
/// 锁定开关紧凑态 + 展开弹窗 + 一键断开。会话结束（rcCtl 置 null）随 build 自动消失。
class RcControlledBar extends StatefulWidget {
  final AppState state;
  const RcControlledBar({super.key, required this.state});
  @override
  State<RcControlledBar> createState() => _RcControlledBarState();
}

class _RcControlledBarState extends State<RcControlledBar> {
  late final Timer _t;
  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _t.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rc = widget.state.rcCtl;
    if (rc == null) return const SizedBox.shrink();
    final name = widget.state.devLabelOf(null, rc.peer);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.accentBg,
        border: Border(bottom: BorderSide(color: AppColors.line)),
      ),
      child: Row(children: [
        LineIcon('eye', size: 13, color: AppColors.accent),
        const SizedBox(width: 8),
        Text('正在被控制：$name',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
        const SizedBox(width: 8),
        Text('(${rc.elapsed()})', style: mono(11, color: AppColors.dim)),
        const Spacer(),
        // 锁定开关紧凑态（图标按钮，开关态 accent 高亮）
        _barIconBtn(
          onTap: () async {
            final on = !rc.locked;
            try {
              await widget.state.repo.rcBlockLocalInput(on);
              widget.state.logger.user('lock.set', fields: {'on': on});
              setState(() => rc.locked = on);
            } catch (e) {
              widget.state.logger.warn('lock', '输入锁定失败：$e');
              if (mounted) showAppToast(this.context, '输入锁定失败：$e');
            }
          },
          active: rc.locked,
          icon: LineIcon('key', size: 14, color: rc.locked ? AppColors.accent : AppColors.dim),
        ),
        const SizedBox(width: 6),
        // 展开管控面板（弹窗形态）
        _barIconBtn(
          onTap: () {
            rc.minimized = false;
            showAppDialog(context,
                builder: (dctx) => RcControlledPanel(
                    state: widget.state, repo: widget.state.repo, onMinimize: () => Navigator.pop(dctx)));
          },
          active: false,
          icon: LineIcon('max', size: 14, color: AppColors.dim),
        ),
        const SizedBox(width: 6),
        // 一键断开
        _barIconBtn(
          onTap: () async {
            try {
              await widget.state.repo.rcDisconnect();
              widget.state.logger.user('rc.disconnect');
            } catch (e) {
              widget.state.logger.warn('rc', '一键断开失败：$e');
            }
          },
          active: false,
          icon: LineIcon('power', size: 14, color: Colors.red.shade400),
        ),
      ]),
    );
  }

  Widget _barIconBtn({required VoidCallback onTap, required bool active, required Widget icon}) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(5),
          decoration: BoxDecoration(
            color: active ? Colors.white.withValues(alpha: .6) : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: icon,
        ),
      ),
    );
  }
}
