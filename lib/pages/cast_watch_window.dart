import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart' hide Badge;
import 'package:flutter/scheduler.dart' show Ticker; // Ticker 在 scheduler 库，material 不重导出

import '../main.dart' show AppState;
import '../repository.dart';
import '../theme.dart';
import '../widgets.dart';

/// 观看渲染窗（批次③ AC-4）：订阅 castFrames 帧流 → Image.memory 渲染。
///
/// raf 节流口径：帧流监听只存"最新帧"（实时流"最新帧优先"，旧帧丢弃），
/// Ticker 每帧回调检查脏标记统一 setState——15fps 帧率下避免逐帧重建组件树。
/// WatchEnded（对端断流/CLOSE）→ 关窗；castStopWatch（停止观看按钮）→ 主动通知对端。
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
  StreamSubscription<CastFrameView>? _framesSub;
  StreamSubscription<CastEventView>? _eventsSub;
  late final Ticker _ticker;

  @override
  void initState() {
    super.initState();
    final repo = widget.state.repo;
    // 帧流：只存最新帧（旧帧在下一帧到达前被覆盖，即"最新帧优先"消化）
    _framesSub = repo.castFrames().listen((f) {
      _latest = f;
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
  }

  @override
  void dispose() {
    _ticker.dispose();
    _framesSub?.cancel();
    _eventsSub?.cancel();
    super.dispose();
  }

  /// 停止观看：castStopWatch（基座主动 CLOSE → 对端观众会话退出）→ 关窗
  Future<void> _stopWatch() async {
    if (_stopping) return;
    setState(() => _stopping = true);
    try {
      await widget.state.repo.castStopWatch(widget.shortId);
    } catch (e) {
      // 对端已不可达等场景：基座底层已断流，窗口仍需关闭
      debugPrint('[cast] castStopWatch 失败：$e');
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final f = _latest;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      DlgHead('正在观看 ${formatSid(widget.shortId)} 的屏幕',
          desc: '对端屏幕画面实时传输（JPEG 帧流 · Gate allow 直接可看，无请求-同意信令）'),
      ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Container(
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
      const SizedBox(height: 14),
      Row(mainAxisAlignment: MainAxisAlignment.end, children: [
        ActButton(_stopping ? '正在停止…' : '停止观看', onTap: _stopping ? () {} : _stopWatch),
      ]),
    ]);
  }
}
