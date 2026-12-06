import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/gestures.dart'
    show PointerHoverEvent, PointerScrollEvent, kMiddleMouseButton, kPrimaryButton, kSecondaryButton;
import 'package:flutter/material.dart' hide Badge;
import 'package:flutter/scheduler.dart' show Ticker; // Ticker 在 scheduler 库，material 不重导出
import 'package:flutter/services.dart' show KeyDownEvent, KeyEvent, KeyUpEvent;

import '../main.dart' show AppState;
import '../repository.dart';
import '../theme.dart';
import '../widgets.dart';

/// 观看渲染窗（批次③ AC-4）：订阅 castFrames 帧流 → Image.memory 渲染。
///
/// raf 节流口径：帧流监听只存"最新帧"（实时流"最新帧优先"，旧帧丢弃），
/// Ticker 每帧回调检查脏标记统一 setState——15fps 帧率下避免逐帧重建组件树。
/// WatchEnded（对端断流/CLOSE）→ 关窗；castStopWatch（停止观看按钮）→ 主动通知对端。
///
/// 远控输入（批次③ AC-5）：进入观看即建 rc 控制会话（rcConnect，失败仅观看）；
/// Listener 抓指针（hover/按下/拖动/滚轮）+ Focus 抓键盘（down/up/repeat），
/// 坐标按 BoxFit.contain 实际显示区归一化（黑边忽略）后经 rcSendEvent 发信封。
/// 所有退出路径（按钮/对端断流/路由关闭）经 dispose 兜底 rcStopControl 收口。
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
  late final Ticker _ticker;
  /// 图像区域 RenderBox 定位 + 帧固有尺寸（坐标归一化输入）
  final _imgKey = GlobalKey();
  Size? _imgSize;

  @override
  void initState() {
    super.initState();
    final repo = widget.state.repo;
    // 帧流：只存最新帧（旧帧在下一帧到达前被覆盖，即"最新帧优先"消化）
    _framesSub = repo.castFrames().listen((f) {
      _latest = f;
      _imgSize = jpegSize(f.data); // 坐标归一化基准（每帧头解析，成本可忽略）
      _dirty = true;
    });
    // 事件流：对端断流（watchEnded）→ 关窗
    _eventsSub = repo.castEvents().listen((e) {
      if (e.kind == 'watchEnded' && mounted) {
        Navigator.of(context).pop();
        showAppToast(context, '观看已结束${e.reason.isEmpty ? '' : '：${e.reason}'}');
      }
    });
    _ticker = createTicker((_) {
      if (_dirty && mounted) {
        _dirty = false;
        setState(() {});
      }
    })..start();
    _connectRc();
  }

  @override
  void dispose() {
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
    super.dispose();
  }

  /// 建立远控控制会话：失败（对端不支持/Gate deny）→ toast 引导，观看仍可用
  Future<void> _connectRc() async {
    try {
      await widget.state.repo.rcConnect(widget.shortId);
      _rcOk = true;
    } catch (e) {
      debugPrint('[rc] rcConnect 失败：$e');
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
      }
      await widget.state.repo.castStopWatch(widget.shortId);
    } catch (e) {
      // 对端已不可达等场景：基座底层已断流，窗口仍需关闭
      debugPrint('[cast] castStopWatch 失败：$e');
    }
    if (mounted) Navigator.of(context).pop();
  }

  // ---- 远控输入抓取（批次③ AC-5）----

  /// 发送一条 rc 事件；发送失败（会话已死 RC-002/003）→ 停发避免刷屏
  Future<void> _send(Map<String, Object?> json) async {
    if (!_rcOk) return;
    try {
      await widget.state.repo.rcSendEvent(widget.shortId, jsonEncode(json));
    } catch (e) {
      _rcOk = false;
      debugPrint('[rc] 发送失败：$e');
      if (mounted) showAppToast(context, '控制会话已断开');
    }
  }

  /// 指针位置 → 图像实际显示区归一化坐标（BoxFit.contain；黑边/未就绪 → null）
  Offset? _normOffset(PointerEvent e) {
    final box = _imgKey.currentContext?.findRenderObject() as RenderBox?;
    final isz = _imgSize;
    if (box == null || isz == null || isz == Size.zero) return null;
    // v3.47 起 applyBoxFit 为 painting 顶层函数（原 FittedSizes.applyBoxFit 静态方法已移除）
    final fitted = applyBoxFit(BoxFit.contain, isz, box.size);
    final off = Offset((box.size.width - fitted.destination.width) / 2,
        (box.size.height - fitted.destination.height) / 2);
    final p = e.localPosition - off;
    if (p.dx < 0 || p.dy < 0 || p.dx > fitted.destination.width || p.dy > fitted.destination.height) {
      return null;
    }
    return Offset(p.dx / fitted.destination.width, p.dy / fitted.destination.height);
  }

  /// Flutter 按钮位掩码 → 协议 b（1 左/2 右/4 中 → 0/1/2）
  int? _btnOf(int buttons) {
    if (buttons & kPrimaryButton != 0) return 0;
    if (buttons & kSecondaryButton != 0) return 1;
    if (buttons & kMiddleMouseButton != 0) return 2;
    return null;
  }

  /// 指针事件分派（Listener 回调统一入口）
  void _onPointer(PointerEvent e) {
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

  /// 键盘事件 → kd/ku 信封：
  /// ① down 带 character（可打印单字符）→ ch（保留 shift 变形 A/@ 等）；
  /// ② unicode 平面键（up 无 character → keyId 反查码点）→ ch；
  /// ③ HID 平面键（功能/修饰键，keyId 低 16 位 = USB HID usage）→ hid。
  /// keyRepeat 连发 KeyDownEvent → 随 down 路径自然转发。
  KeyEventResult _onKey(FocusNode node, KeyEvent ev) {
    if (ev is! KeyDownEvent && ev is! KeyUpEvent) return KeyEventResult.handled;
    final down = ev is KeyDownEvent;
    final key = ev.logicalKey;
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

  @override
  Widget build(BuildContext context) {
    final f = _latest;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      DlgHead('正在观看 ${formatSid(widget.shortId)} 的屏幕',
          desc: '画面实时传输（JPEG 帧流 · 可直接控制：鼠标/键盘已全量转发）'),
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
      const SizedBox(height: 14),
      Row(mainAxisAlignment: MainAxisAlignment.end, children: [
        ActButton(_stopping ? '正在停止…' : '停止观看', onTap: _stopping ? () {} : _stopWatch),
      ]),
    ]);
  }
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
