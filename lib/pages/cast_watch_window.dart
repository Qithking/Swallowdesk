import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart'
    show
        PointerDeviceKind,
        PointerHoverEvent,
        PointerScrollEvent,
        kMiddleMouseButton,
        kPrimaryButton,
        kSecondaryButton;
import 'package:flutter/material.dart' hide Badge;
import 'package:flutter/scheduler.dart' show Ticker; // Ticker 在 scheduler 库，material 不重导出
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, KeyDownEvent, KeyEvent, KeyUpEvent;
import 'package:fabric_flutter/fabric_flutter.dart' as fab;
import 'package:window_manager/window_manager.dart';

import '../main.dart' show AppState;
import '../repository.dart';
import '../icons.dart';
import '../theme.dart';
import '../widgets.dart';

/// 打开观看窗（批次⑥ TwinDesk 口径）：showGeneralDialog 非模态面板 + 组件自绘
/// Dialog 骨架——全屏切换不重建 State（弹窗与全屏共用同一份会话/订阅，画面无缝）。
Future<void> openWatchWindow(BuildContext context, AppState state, String shortId) {
  return showGeneralDialog(
    context: context,
    barrierDismissible: false,
    barrierColor: Colors.black.withValues(alpha: .35),
    transitionDuration: const Duration(milliseconds: 160),
    pageBuilder: (_, _, _) => Center(child: CastWatchWindow(state: state, shortId: shortId)),
  );
}

/// 观看渲染窗（批次③ AC-4 + 批次⑥ TwinDesk 交互移植）：
/// 订阅 castFrames 帧流 → Image.memory 渲染。
///
/// raf 节流口径：帧流监听只存"最新帧"（实时流"最新帧优先"，旧帧丢弃），
/// Ticker 每帧回调检查脏标记统一 setState——15fps 帧率下避免逐帧重建组件树。
/// WatchEnded（对端断流/CLOSE）→ 关窗；castStopWatch（停止观看按钮）→ 主动通知对端。
///
/// 远控输入（批次③ AC-5）：进入观看即建 rc 控制会话（rcConnect，失败仅观看）；
/// Listener 抓鼠标（hover/按下/拖动/滚轮）+ Focus 抓键盘（down/up/repeat），
/// 坐标按 BoxFit.contain 实际显示区归一化（黑边忽略）后经 rcSendEvent 发信封。
/// 所有退出路径（按钮/对端断流/路由关闭）经 dispose 兜底 rcStopControl 收口。
///
/// 批次⑥ TwinDesk 移植增量：
/// - 全屏模式：真窗口全屏（windowManager.setFullScreen）+ 画面撑满，Esc/按钮退出；
/// - 悬浮工具栏：画质/显示器下拉（castUpdate 中途调节）、质量显示（fps/码率 Dart
///   侧滑动统计 + 延迟取 StatsRtt）、剪贴板同步开关、全屏切换；
/// - 触摸手势（触屏设备 kind=touch，与鼠标 Listener 按 kind 分流不重复）：
///   单指拖动 = td/tm/tu（16ms 节流 ≈ Ticker 60Hz 口径）、双指拖动 = mw 小步长、
///   捏合 = pz（s 相对基准比率，基座按每 0.5 步进折档）；
/// - 虚拟按键条：组合键 kd/ku 序列（Ctrl+Alt+Del / Win / Alt+Tab / 任务管理器 /
///   Ctrl+V）+ 媒体键 mk（code 1~6）；
/// - 紧急退出：Ctrl+Alt+Esc 本机组合键（修饰键状态跟踪判定）→ 立即收口全部会话；
/// - 剪贴板双向同步：开关开启后 1s 轮询本机剪贴板（内容比对去重）→ clipSend，
///   clipEvents 上行 → 写回本机剪贴板（内容标记防轮询回环）。
class CastWatchWindow extends StatefulWidget {
  final AppState state;
  final String shortId;
  const CastWatchWindow({super.key, required this.state, required this.shortId});
  @override
  State<CastWatchWindow> createState() => _CastWatchWindowState();
}

class _CastWatchWindowState extends State<CastWatchWindow> with SingleTickerProviderStateMixin {
  CastFrameView? _latest;
  bool _dirty = false;
  bool _stopping = false;
  /// rc 控制会话就绪（rcConnect 成功才发输入事件；发送失败也会置 false 停发）
  bool _rcOk = false;
  StreamSubscription<CastFrameView>? _framesSub;
  StreamSubscription<CastEventView>? _eventsSub;
  /// rc 控制会话事件（ticket 02）：对端断开通知 controlledLost → 立即收口
  StreamSubscription<RcEventView>? _rcSub;
  late final Ticker _ticker;
  /// 图像区域 RenderBox 定位 + 帧固有尺寸（坐标归一化输入）
  final _imgKey = GlobalKey();
  Size? _imgSize;
  /// 质量统计（fps/码率滑动窗口 + StatsRtt 延迟）
  final _meter = QualityMeter();
  String _lastQualityLabel = '';

  // ---- 批次⑥：全屏 / 工具栏 / 手势 / 按键条 / 剪贴板 / 紧急退出 ----
  bool _full = false; // 全屏态（真窗口全屏 + 画面撑满）
  bool _keyPadOpen = false; // 虚拟按键条展开态
  List<fab.ScreenDto> _screens = const []; // 显示器清单（下拉数据源）
  int? _screenId; // 当前观看的显示器（null = 单屏兼容口径）
  int? _tier; // 当前画质档（null = 未手动选择，显示"—"）
  bool _clipOn = false; // 剪贴板同步开关
  Timer? _clipTimer;
  StreamSubscription<ClipEvView>? _clipSub;
  String _lastClip = ''; // 最近一次剪贴板内容（双向防回环标记）

  // 触摸手势状态（kind=touch 才触达）
  bool _touchDown = false; // 单指 td 已发（tu 配对标记）
  Offset _lastTouch = Offset.zero; // 最后归一化触点（tu 复用）
  int _lastTmAt = 0; // tm 节流时间戳（16ms ≈ 60Hz）
  double _pinchBase = 1.0; // 捏合档位基准（逐档推进）
  double _lastScale = 1.0; // 上一帧 scale（捏合/滚动分流判定）

  // 修饰键按下状态（紧急退出 Ctrl+Alt+Esc 判定）
  bool _ctrlDown = false;
  bool _altDown = false;

  // 组合键 USB HID usage（键盘页 0x07）
  static const hidCtrl = 0xE0, hidShift = 0xE1, hidAlt = 0xE2, hidMeta = 0xE3;
  static const hidEsc = 0x29, hidTab = 0x2B, hidDel = 0x4C, hidV = 0x19;

  @override
  void initState() {
    super.initState();
    final repo = widget.state.repo;
    // 帧流：只存最新帧（旧帧在下一帧到达前被覆盖，即"最新帧优先"消化）
    _framesSub = repo.castFrames().listen((f) {
      _latest = f;
      _imgSize = jpegSize(f.data); // 坐标归一化基准（每帧头解析，成本可忽略）
      _meter.onFrame(f.data.length);
      _dirty = true;
    });
    // 事件流：对端断流（watchEnded）→ 关窗；statsRtt → 延迟显示
    _eventsSub = repo.castEvents().listen((e) {
      if (e.kind == 'statsRtt') {
        _meter.onRtt(e.ms);
        return;
      }
      if (e.kind == 'watchEnded' && mounted) {
        // 对端断流记录点（错误路径 warn；reason 为基座断开摘要）
        widget.state.logger.warn('cast', '观看被对端结束：${e.reason}',
            fields: {'peer': widget.shortId});
        Navigator.of(context).pop();
        showAppToast(context, '观看已结束${e.reason.isEmpty ? '' : '：${e.reason}'}');
      }
    });
    // 显示器清单（下拉数据源；失败仅隐藏下拉）
    repo.castScreens().then((s) {
      if (mounted) setState(() => _screens = s);
    }).catchError((Object e) {});
    // rc 控制会话断连感知（ticket 02）：被控端点断开/一键断开/退出 → 基座
    // ControlledLost → 1 秒内 toast + 收口 _rcOk（后续输入静默停发）。
    // 仅 _rcOk 时提示：发送失败路径已提示过则静默，双向去重防双重提示
    _rcSub = repo.rcEvents().listen((e) {
      if (e.kind == 'controlledLost' && e.peer == widget.shortId && _rcOk && mounted) {
        _rcOk = false;
        // 对端断开记录点（错误路径 warn）
        widget.state.logger.warn('rc', '远控被对端断开', fields: {'peer': widget.shortId});
        showAppToast(context, '对方已断开远控，控制已结束');
      }
    });
    _ticker = createTicker((_) {
      // 帧脏 or 质量文案变化（fps/码率/延迟任一更新）才重建，避免 60fps 空转
      if (mounted && (_dirty || _meter.label != _lastQualityLabel)) {
        _dirty = false;
        _lastQualityLabel = _meter.label;
        setState(() {});
      }
    })..start();
    _connectRc();
  }

  @override
  void dispose() {
    _stopClipSync();
    // 全屏未还原先退出（真窗口全屏残留会锁死应用窗口形态）
    if (_full) windowManager.setFullScreen(false);
    // 退出观看即停控制（对端已断时 RC-002，静默）；fire-and-forget 不阻塞关窗
    if (_rcOk) {
      widget.state.repo.rcStopControl(widget.shortId).catchError((Object e) {});
    }
    // 观看会话兜底拆除（幂等，未观看时无操作）：按钮路径已停过/对端已断均静默。
    // 缺它则遮罩/返回键等非按钮退出路径残留 watches 表条目 → 该对端
    // 再次观看报"已在观看"且无法恢复（cast.rs watches 表去重校验）
    widget.state.repo.castStopWatch(widget.shortId).catchError((Object e) {});
    _ticker.dispose();
    _framesSub?.cancel();
    _eventsSub?.cancel();
    _rcSub?.cancel();
    super.dispose();
  }

  /// 建立远控控制会话：失败（对端不支持/Gate deny）→ toast 引导，观看仍可用
  Future<void> _connectRc() async {
    try {
      await widget.state.repo.rcConnect(widget.shortId);
      _rcOk = true;
      // 远控记录点（spec user story 8：连接/断开可追溯，只记设备代码）
      widget.state.logger.user('rc.connect', fields: {'peer': widget.shortId});
    } catch (e) {
      widget.state.logger.warn('rc', '远控连接失败：$e', fields: {'peer': widget.shortId});
      if (mounted) showAppToast(context, '远控不可用：$e');
    }
  }

  /// 停止观看：castStopWatch（基座主动 CLOSE → 对端观众会话退出）→ 关窗
  Future<void> _stopWatch() async {
    if (_stopping) return;
    setState(() => _stopping = true);
    try {
      if (_rcOk) {
        await widget.state.repo.rcStopControl(widget.shortId);
        _rcOk = false;
        widget.state.logger.user('rc.stop', fields: {'peer': widget.shortId});
      }
      await widget.state.repo.castStopWatch(widget.shortId);
      widget.state.logger.user('cast.watchStop', fields: {'peer': widget.shortId});
    } catch (e) {
      // 对端已不可达等场景：基座底层已断流，窗口仍需关闭
      widget.state.logger.warn('cast', '停止观看失败：$e', fields: {'peer': widget.shortId});
    }
    if (mounted) Navigator.of(context).pop();
  }

  /// 紧急退出（Ctrl+Alt+Esc）：立即关窗，dispose 兜底收口 rc/cast/全屏
  void _emergencyExit() {
    Navigator.of(context).pop();
    showAppToast(context, '已紧急退出控制（会话已全部断开）');
  }

  /// 全屏切换（真窗口全屏 + 画面撑满）
  Future<void> _toggleFull() async {
    final next = !_full;
    await windowManager.setFullScreen(next);
    if (mounted) setState(() => _full = next);
  }

  // ---- 批次⑥：画质 / 显示器 / 剪贴板 ----

  /// 中途调节画质或显示器（castUpdate op=update；失败 toast，参数不回滚）
  Future<void> _updateCast({int? tier, int? screenId}) async {
    try {
      await widget.state.repo.castUpdate(tier, screenId: screenId);
      if (mounted) {
        setState(() {
          if (tier != null) _tier = tier;
          if (screenId != null) _screenId = screenId;
        });
      }
    } catch (e) {
      if (mounted) showAppToast(context, '调节失败：$e');
    }
  }

  /// 剪贴板同步开关：开启 → 1s 轮询本机剪贴板（内容比对去重）上行 +
  /// 订阅对端下行写回；关闭 → 双向全部摘除。
  /// 剪贴板文本内容严禁入日志（spec 硬约束），只记开关态与失败
  void _toggleClip(bool on) {
    setState(() => _clipOn = on);
    widget.state.logger.user('clip.toggle', fields: {'on': on});
    if (on) {
      _lastClip = '';
      _clipSub = widget.state.repo.clipEvents().listen((e) {
        // 对端下行：写回本机剪贴板 + 记内容，轮询不再回发同内容（防回环）
        _lastClip = e.text;
        Clipboard.setData(ClipboardData(text: e.text));
      });
      _clipTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
        final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
        if (text == null || text.isEmpty || text == _lastClip) return;
        _lastClip = text;
        try {
          await widget.state.repo.clipSend(widget.shortId, text);
        } catch (e) {
          // 剪贴板内容严禁入日志（spec 硬约束），只记失败摘要
          widget.state.logger.warn('clip', '剪贴板上行失败：$e');
        }
      });
    } else {
      _stopClipSync();
    }
  }

  void _stopClipSync() {
    _clipTimer?.cancel();
    _clipTimer = null;
    _clipSub?.cancel();
    _clipSub = null;
  }

  // ---- 远控输入抓取（批次③ AC-5 + 批次⑥ 触摸手势）----

  /// 发送一条 rc 事件；发送失败（会话已死 RC-002/003）→ 停发避免刷屏
  Future<void> _send(Map<String, Object?> json) async {
    if (!_rcOk) return;
    try {
      await widget.state.repo.rcSendEvent(widget.shortId, jsonEncode(json));
    } catch (e) {
      _rcOk = false;
      // 输入事件含键值/坐标属交互内容，不入日志（spec 硬约束），只记失败摘要
      widget.state.logger.warn('rc', '控制事件发送失败：$e', fields: {'peer': widget.shortId});
      if (mounted) showAppToast(context, '控制会话已断开');
    }
  }

  /// 组合键：按序按下 → 逆序释放（修饰键包夹，被控端还原为组合键）
  void _combo(List<int> hid) {
    for (final h in hid) {
      _send({'t': 'kd', 'hid': h});
    }
    for (final h in hid.reversed) {
      _send({'t': 'ku', 'hid': h});
    }
  }

  /// 局部坐标 → 图像实际显示区归一化坐标（BoxFit.contain；黑边/未就绪/区域外 → null）
  /// 纯函数 [normPoint] 供单测，此处仅做 RenderBox 取值
  Offset? _normLocal(Offset local) {
    final box = _imgKey.currentContext?.findRenderObject() as RenderBox?;
    final isz = _imgSize;
    if (box == null || isz == null) return null;
    return normPoint(isz, box.size, local);
  }

  /// 指针位置 → 归一化坐标（Listener 鼠标路径）
  Offset? _normOffset(PointerEvent e) => _normLocal(e.localPosition);

  /// Flutter 按钮位掩码 → 协议 b（1 左/2 右/4 中 → 0/1/2）
  int? _btnOf(int buttons) {
    if (buttons & kPrimaryButton != 0) return 0;
    if (buttons & kSecondaryButton != 0) return 1;
    if (buttons & kMiddleMouseButton != 0) return 2;
    return null;
  }

  /// 指针事件分派（Listener 回调统一入口）：只接鼠标（kind=mouse），
  /// 触摸（kind=touch）由 GestureDetector scale 手势接（分流防 md/td 重复）
  void _onPointer(PointerEvent e) {
    if (e.kind != PointerDeviceKind.mouse) return;
    if (e is PointerDownEvent) {
      final n = _normOffset(e);
      final b = _btnOf(e.buttons);
      if (n != null && b != null) _send({'t': 'md', 'x': n.dx, 'y': n.dy, 'b': b});
    } else if (e is PointerUpEvent) {
      final n = _normOffset(e);
      final b = _btnOf(e.buttons);
      if (n != null && b != null) _send({'t': 'mu', 'x': n.dx, 'y': n.dy, 'b': b});
    } else if (e is PointerMoveEvent || e is PointerHoverEvent) {
      final n = _normOffset(e);
      if (n != null) _send({'t': 'mm', 'x': n.dx, 'y': n.dy});
    } else if (e is PointerScrollEvent) {
      _send({'t': 'mw', 'dy': e.scrollDelta.dy.round()});
    }
  }

  // ---- 触摸手势（GestureDetector scale 手势；kind=touch 才触达）----

  void _onScaleStart(ScaleStartDetails d) {
    _pinchBase = 1.0;
    _lastScale = 1.0;
    if (d.pointerCount != 1) return;
    final n = _normLocal(d.localFocalPoint);
    if (n == null) return;
    _touchDown = true;
    _lastTouch = n;
    _send({'t': 'td', 'x': n.dx, 'y': n.dy});
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    if (d.pointerCount == 1) {
      // 单指拖动 → tm（16ms 节流 ≈ Ticker 60Hz 口径）
      final n = _normLocal(d.localFocalPoint);
      if (n == null) return;
      _lastTouch = n;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - _lastTmAt < 16) return;
      _lastTmAt = now;
      _send({'t': 'tm', 'x': n.dx, 'y': n.dy});
      return;
    }
    // 双指：scale 显著变化 → 捏合 pz；否则纵向拖动 → 滚轮 mw 小步长
    if ((d.scale - _lastScale).abs() >= 0.02) {
      _lastScale = d.scale;
      final ratio = d.scale / _pinchBase;
      if ((ratio - 1).abs() >= 0.2) {
        // 攒 20% 比率变化发一档（s>1 放大 / <1 缩小；基座按每 0.5 步进折档）
        _send({'t': 'pz', 's': ratio.clamp(0.1, 8.0).toDouble()});
        _pinchBase = d.scale;
      }
    } else {
      final dy = d.focalPointDelta.dy;
      if (dy.abs() >= 2) _send({'t': 'mw', 'dy': dy.round().clamp(-60, 60)});
    }
  }

  void _onScaleEnd(ScaleEndDetails d) {
    if (!_touchDown) return;
    _touchDown = false;
    _send({'t': 'tu', 'x': _lastTouch.dx, 'y': _lastTouch.dy});
  }

  /// 键盘事件 → kd/ku 信封：
  /// ① down 带 character（可打印单字符）→ ch（保留 shift 变形 A/@ 等）；
  /// ② unicode 平面键（up 无 character → keyId 反查码点）→ ch；
  /// ③ HID 平面键（功能/修饰键，keyId 低 16 位 = USB HID usage）→ hid。
  /// keyRepeat 连发 KeyDownEvent → 随 down 路径自然转发。
  /// 紧急退出：Esc 且 Ctrl/Alt 按下 → 立即收口（不转发对端）；
  /// 全屏态 Esc（无修饰）→ 退出全屏（不转发对端）。
  KeyEventResult _onKey(FocusNode node, KeyEvent ev) {
    if (ev is! KeyDownEvent && ev is! KeyUpEvent) return KeyEventResult.handled;
    final down = ev is KeyDownEvent;
    final key = ev.logicalKey;
    final hidRaw = key.keyId & 0xFFFF;
    // 修饰键状态跟踪（kd/ku hid 信封外的本地判定）
    if (down) {
      if (hidRaw == hidCtrl) _ctrlDown = true;
      if (hidRaw == hidAlt) _altDown = true;
      // 紧急退出 Ctrl+Alt+Esc（TwinDesk 口径）
      if (hidRaw == hidEsc && _ctrlDown && _altDown) {
        _emergencyExit();
        return KeyEventResult.handled;
      }
      // 全屏态 Esc 退出全屏
      if (hidRaw == hidEsc && _full) {
        _toggleFull();
        return KeyEventResult.handled;
      }
    } else {
      if (hidRaw == hidCtrl) _ctrlDown = false;
      if (hidRaw == hidAlt) _altDown = false;
    }
    if (down) {
      final ch = ev.character;
      if (ch != null && ch.runes.length == 1 && ch.runes.first >= 0x20) {
        _send({'t': 'kd', 'ch': ch});
        return KeyEventResult.handled;
      }
    }
    final t = down ? 'kd' : 'ku';
    if (key.keyId >> 32 == 0x01) {
      // unicode 平面：低位即码点
      final c = String.fromCharCode(key.keyId & 0xFFFFFFFF);
      if (c.runes.first >= 0x20) _send({'t': t, 'ch': c});
    } else {
      final hid = key.keyId & 0xFFFF; // HID usage id（page 0x07 键盘页）
      if (hid >= 0x04) _send({'t': t, 'hid': hid});
    }
    return KeyEventResult.handled; // 全量拦截：观看态不触发本机快捷键
  }

  // ---- UI ----

  @override
  Widget build(BuildContext context) {
    final f = _latest;
    // 全屏：黑底撑满 + 悬浮工具栏/按键条
    if (_full) {
      return SizedBox.expand(
        child: Focus(
          autofocus: true,
          onKeyEvent: _onKey,
          child: Container(
            color: Colors.black,
            child: Stack(children: [
              Center(
                child: Listener(
                  onPointerDown: _onPointer,
                  onPointerUp: _onPointer,
                  onPointerMove: _onPointer,
                  onPointerHover: _onPointer,
                  onPointerCancel: _onPointer,
                  onPointerSignal: _onPointer,
                  child: GestureDetector(
                    onScaleStart: _onScaleStart,
                    onScaleUpdate: _onScaleUpdate,
                    onScaleEnd: _onScaleEnd,
                    child: Container(
                      key: _imgKey,
                      color: AppColors.panel2,
                      alignment: Alignment.center,
                      child: f == null
                          ? Text('等待画面…', style: TextStyle(fontSize: 12, color: Colors.white38))
                          : Image.memory(
                              Uint8List.fromList(f.data),
                              fit: BoxFit.contain,
                              gaplessPlayback: true,
                            ),
                    ),
                  ),
                ),
              ),
              // 顶部悬浮条：标题 + 工具栏 + 退出
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: _FloatBar(child: buildToolbar(full: true)),
              ),
              // 底部虚拟按键条（展开态悬浮）
              if (_keyPadOpen)
                Positioned(bottom: 0, left: 0, right: 0, child: _FloatBar(child: buildKeyPad())),
            ]),
          ),
        ),
      );
    }
    // 非全屏：自绘 Dialog 面板（panel 背景 + 圆角 18 + padding 22，同 showAppDialog 骨架）
    return Container(
      width: 560,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: AppColors.panel,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        DlgHead('正在观看 ${formatSid(widget.shortId)} 的屏幕',
            desc: '画面实时传输（JPEG 帧流 · 可直接控制：鼠标/键盘已全量转发）'),
        const SizedBox(height: 10),
        buildToolbar(full: false),
        const SizedBox(height: 10),
        Focus(
          autofocus: true,
          onKeyEvent: _onKey,
          child: Listener(
            onPointerDown: _onPointer,
            onPointerUp: _onPointer,
            onPointerMove: _onPointer,
            onPointerHover: _onPointer,
            onPointerCancel: _onPointer,
            onPointerSignal: _onPointer,
            child: GestureDetector(
              onScaleStart: _onScaleStart,
              onScaleUpdate: _onScaleUpdate,
              onScaleEnd: _onScaleEnd,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  key: _imgKey,
                  width: 516,
                  height: 324,
                  color: AppColors.panel2,
                  alignment: Alignment.center,
                  // gaplessPlayback：帧替换期间保留上一帧位图，防解码间隙闪烁
                  child: f == null
                      ? Text('等待画面…', style: TextStyle(fontSize: 12, color: AppColors.faint))
                      : Image.memory(
                          Uint8List.fromList(f.data),
                          fit: BoxFit.contain,
                          gaplessPlayback: true,
                        ),
                ),
              ),
            ),
          ),
        ),
        if (_keyPadOpen) ...[const SizedBox(height: 10), buildKeyPad()],
        const SizedBox(height: 14),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          ActButton(_stopping ? '正在停止…' : '停止观看', onTap: _stopping ? () {} : _stopWatch),
        ]),
      ]),
    );
  }

  /// 悬浮工具栏：画质/显示器下拉 + 质量显示 + 剪贴板开关 + 按键条 + 全屏
  Widget buildToolbar({required bool full}) {
    final q = _meter.label;
    return Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      // 画质下拉（tier：0=480p@10 / 1=720p@15 / 2=1080p@15）
      _toolbarMenu(
        icon: 'brush',
        label: _tier == null ? '画质' : const ['480p', '720p', '1080p'][_tier!],
        items: [
          ('480p 流畅', 0), ('720p 标准', 1), ('1080p 高清', 2),
        ].map((it) => PopupMenuItem<int>(value: it.$2, child: Text(it.$1))).toList(),
        onPick: (v) => _updateCast(tier: v),
      ),
      // 显示器下拉（多屏切换；枚举失败/无屏 → 隐藏）
      if (_screens.length > 1)
        _toolbarMenu(
          icon: 'monitor',
          label: _screenId == null ? '显示器' : '屏 ${_screens.indexWhere((s) => s.id == _screenId) + 1}',
          items: [
            for (var i = 0; i < _screens.length; i++)
              PopupMenuItem<int>(
                  value: _screens[i].id,
                  child: Text('显示器 ${i + 1}（${_screens[i].width}×${_screens[i].height}）')),
          ],
          onPick: (v) => _updateCast(screenId: v),
        ),
      // 质量显示：fps · 码率 · 延迟（StatsRtt）
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: full ? Colors.white.withValues(alpha: .08) : AppColors.panel2,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(q, style: TextStyle(fontSize: 10.5, color: full ? Colors.white70 : AppColors.dim)),
      ),
      // 剪贴板同步开关
      _toolbarChip(
        onTap: () => _toggleClip(!_clipOn),
        active: _clipOn,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          LineIcon('copy', size: 13, color: _clipOn ? AppColors.accent : (full ? Colors.white54 : AppColors.dim)),
          const SizedBox(width: 5),
          Text('剪贴板', style: TextStyle(
              fontSize: 11.5, fontWeight: FontWeight.w500,
              color: _clipOn ? AppColors.accent : (full ? Colors.white54 : AppColors.dim))),
        ]),
      ),
      // 虚拟按键条开合
      _toolbarChip(
        onTap: () => setState(() => _keyPadOpen = !_keyPadOpen),
        active: _keyPadOpen,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          LineIcon('key', size: 13, color: _keyPadOpen ? AppColors.accent : (full ? Colors.white54 : AppColors.dim)),
          const SizedBox(width: 5),
          Text('按键', style: TextStyle(
              fontSize: 11.5, fontWeight: FontWeight.w500,
              color: _keyPadOpen ? AppColors.accent : (full ? Colors.white54 : AppColors.dim))),
        ]),
      ),
      // 全屏切换
      _toolbarChip(
        onTap: _toggleFull,
        active: false,
        child: LineIcon(_full ? 'min' : 'max', size: 13, color: full ? Colors.white54 : AppColors.dim),
      ),
    ]);
  }

  Widget _toolbarMenu({
    required String icon,
    required String label,
    required List<PopupMenuEntry<int>> items,
    required ValueChanged<int> onPick,
  }) {
    return PopupMenuButton<int>(
      tooltip: '',
      elevation: 8,
      color: AppColors.panel,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      onSelected: onPick,
      itemBuilder: (_) => items,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
        decoration: BoxDecoration(color: AppColors.panel2, borderRadius: BorderRadius.circular(8)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          LineIcon(icon, size: 13, color: AppColors.dim),
          const SizedBox(width: 5),
          // AppColors 为运行时 getter，不可置于 const 上下文（theme.dart 口径）
          Text(label, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: AppColors.dim)),
          const SizedBox(width: 3),
          LineIcon('chev', size: 10, color: AppColors.faint),
        ]),
      ),
    );
  }

  Widget _toolbarChip({required VoidCallback onTap, required bool active, required Widget child}) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
          decoration: BoxDecoration(
            color: active ? AppColors.accentBg : AppColors.panel2,
            borderRadius: BorderRadius.circular(8),
          ),
          child: child,
        ),
      ),
    );
  }

  /// 虚拟按键条（TwinDesk 口径）：组合键 kd/ku 序列 + 媒体键 mk（code 1~6）
  Widget buildKeyPad() {
    Widget keyBtn(String label, VoidCallback onTap) {
      return MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: AppColors.panel2,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.line),
            ),
            child: Text(label, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500)),
          ),
        ),
      );
    }

    return Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      // 安全组合键（安全桌面组合键在登录界面等场景仍有效，TwinDesk 口径）
      keyBtn('Ctrl+Alt+Del', () => _combo([hidCtrl, hidAlt, hidDel])),
      keyBtn('Win', () => _combo([hidMeta])),
      keyBtn('Alt+Tab', () => _combo([hidAlt, hidTab])),
      keyBtn('任务管理器', () => _combo([hidCtrl, hidShift, hidEsc])),
      keyBtn('Ctrl+V', () => _combo([hidCtrl, hidV])),
      const SizedBox(width: 4),
      // 媒体键（mk code：1 播放/暂停 2 下一曲 3 上一曲 4 音量+ 5 音量- 6 静音）
      keyBtn('播放', () => _send({'t': 'mk', 'code': 1})),
      keyBtn('下一曲', () => _send({'t': 'mk', 'code': 2})),
      keyBtn('上一曲', () => _send({'t': 'mk', 'code': 3})),
      keyBtn('音量+', () => _send({'t': 'mk', 'code': 4})),
      keyBtn('音量-', () => _send({'t': 'mk', 'code': 5})),
      keyBtn('静音', () => _send({'t': 'mk', 'code': 6})),
    ]);
  }
}

/// 全屏悬浮条容器（半透明黑 + 圆角，工具栏/按键条共用）
class _FloatBar extends StatelessWidget {
  final Widget child;
  const _FloatBar({required this.child});
  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.all(12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: .55),
        borderRadius: BorderRadius.circular(12),
      ),
      child: child,
    );
  }
}

/// 质量统计（批次⑥ TwinDesk 口径，纯 Dart 可测）：
/// fps = 最近 16 样本帧间隔滑动平均的倒数；码率 = 1s 滑动窗口 JPEG 字节累计；
/// 延迟 = StatsRtt 最新值。onFrame 由帧流回调驱动，无定时器（纯被动统计）。
/// 时钟经构造注入（缺省单调 Stopwatch），测试可注入假时钟驱动等间隔/窗口回收。
class QualityMeter {
  QualityMeter({double Function()? clock}) : _now = clock ?? _makeStopwatchClock();

  /// 当前时刻（毫秒，单调）
  final double Function() _now;

  static double Function() _makeStopwatchClock() {
    final sw = Stopwatch()..start();
    return sw.elapsedMilliseconds.toDouble; // getter tear-off：每次调用取当前值
  }

  final List<double> _gaps = []; // 帧间隔滑动样本（毫秒，最多 16）
  final List<(double, int)> _win = []; // (时刻毫秒, 字节) 1s 滑动窗口
  double _lastAt = -1;
  int _rtt = -1; // StatsRtt 最新值（未收到 → -1 显示"—"）

  /// 一帧到达（bytes = 该帧 JPEG 字节数）
  void onFrame(int bytes) {
    final now = _now();
    if (_lastAt >= 0) {
      _gaps.add(now - _lastAt);
      if (_gaps.length > 16) _gaps.removeAt(0);
    }
    _lastAt = now;
    _win.add((now, bytes));
  }

  /// 一次往返时延上报（毫秒）
  void onRtt(int ms) => _rtt = ms;

  /// 平均帧率（样本 < 2 → 0）
  double get fps {
    if (_gaps.length < 2) return 0;
    final avg = _gaps.reduce((a, b) => a + b) / _gaps.length;
    return avg <= 0 ? 0 : math.min(999, 1000 / avg);
  }

  /// 1s 窗口码率（Kbps；无帧 → 0）
  int get kbps {
    final now = _now();
    _win.removeWhere((e) => now - e.$1 > 1000);
    if (_win.isEmpty) return 0;
    final bytes = _win.fold<int>(0, (a, e) => a + e.$2);
    return (bytes * 8 / 1000).round();
  }

  /// 工具栏展示文案：'15.0 fps · 3200 Kbps · 42ms'
  String get label {
    final r = _rtt < 0 ? '—' : '${_rtt}ms';
    final f = fps;
    return '${f <= 0 ? '—' : f.toStringAsFixed(1)} fps · $kbps Kbps · $r';
  }
}

/// 局部坐标 → 归一化坐标（0~1）：按 BoxFit.contain 实际显示区计算（黑边忽略），
/// 区域外 → null。纯函数（不依赖 RenderBox），单测覆盖黑边/越界分支。
Offset? normPoint(Size img, Size box, Offset local) {
  if (img == Size.zero || box == Size.zero) return null;
  // v3.47 起 applyBoxFit 为 painting 顶层函数（原 FittedSizes.applyBoxFit 静态方法已移除）
  final fitted = applyBoxFit(BoxFit.contain, img, box);
  final off = Offset(
      (box.width - fitted.destination.width) / 2, (box.height - fitted.destination.height) / 2);
  final p = local - off;
  if (p.dx < 0 || p.dy < 0 || p.dx > fitted.destination.width || p.dy > fitted.destination.height) {
    return null;
  }
  return Offset(p.dx / fitted.destination.width, p.dy / fitted.destination.height);
}

/// 解析 JPEG SOF 段取图像尺寸（坐标归一化基准；非 JPEG/无 SOF → null）
Size? jpegSize(Uint8List b) {
  var i = 2; // 跳过 SOI
  while (i + 4 < b.length) {
    if (b[i] != 0xFF) {
      i++;
      continue;
    }
    final m = b[i + 1];
    if (m == 0xFF) {
      i++; // 连续填充字节
      continue;
    }
    if (m == 0xD8 || (m >= 0xD0 && m <= 0xD7) || m == 0x01) {
      i += 2; // SOI/RSTn/TEM 无长度字段
      continue;
    }
    if (m == 0xD9) return null; // EOI，后面无 SOF
    final len = (b[i + 2] << 8) | b[i + 3];
    // SOF0-SOF15（SOF4/DHT/RST 段除外）：+5/+6 高度 +7/+8 宽度
    final isSof = (m >= 0xC0 && m <= 0xCF) && m != 0xC4 && m != 0xC8 && m != 0xCC;
    if (isSof && i + 9 < b.length) {
      return Size(((b[i + 7] << 8) | b[i + 8]).toDouble(), ((b[i + 5] << 8) | b[i + 6]).toDouble());
    }
    i += 2 + len;
  }
  return null;
}
