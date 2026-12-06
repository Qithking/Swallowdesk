// cast/rc 能力 Dart 侧基础测试（169 条缺口 5）：纯函数与数据契约，
// 不依赖 Rust FFI（FFI 交互由 native/fabric_flutter/tests/ e2e 覆盖）
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:swallowdesk/data.dart';
import 'package:swallowdesk/pages/cast_watch_window.dart';

/// 拼一个最小 JPEG：SOI + 可选填充段 + SOF（宽高各 2B 大端）+ EOI
Uint8List fakeJpeg({
  required int width,
  required int height,
  int sofMarker = 0xC0, // SOF0 基线
  List<int> Function()? prelude, // SOF 前的附加段（测跳过逻辑）
  bool withEoi = true,
}) {
  final b = <int>[0xFF, 0xD8]; // SOI
  if (prelude != null) b.addAll(prelude());
  // SOF 段：FF Cx [len=17] [精度 8] [高 hi] [高 lo] [宽 hi] [宽 lo] [组件数 3]×...
  b.addAll([0xFF, sofMarker, 0x00, 0x11, 0x08, height >> 8, height & 0xFF, width >> 8, width & 0xFF, 0x03, 0x01, 0x22, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01]);
  if (withEoi) b.addAll([0xFF, 0xD9]);
  return Uint8List.fromList(b);
}

void main() {
  group('jpegSize（观看窗坐标归一化基准）', () {
    test('SOF0 基线：解析 1280×720', () {
      expect(jpegSize(fakeJpeg(width: 1280, height: 720)), const Size(1280, 720));
    });

    test('渐进式 SOF2 同样可解析', () {
      expect(jpegSize(fakeJpeg(width: 1920, height: 1080, sofMarker: 0xC2)),
          const Size(1920, 1080));
    });

    test('DHT/SOF4 等非 SOF 段跳过后仍解析', () {
      // 两个合法 DHT 短段（len 含自身）：FF C4 00 06 + 4B 内容
      List<int> pre() => [0xFF, 0xC4, 0x00, 0x06, 0x00, 0x01, 0x05, 0x02, 0xFF, 0xC4, 0x00, 0x06, 0x10, 0x01, 0x03, 0x04];
      expect(jpegSize(fakeJpeg(width: 640, height: 480, prelude: pre)), const Size(640, 480));
    });

    test('连续 0xFF 填充字节不误判', () {
      List<int> pre() => [0xFF, 0xFF, 0xFF, 0xFF];
      expect(jpegSize(fakeJpeg(width: 800, height: 600, prelude: pre)), const Size(800, 600));
    });

    test('非 JPEG 数据 → null', () {
      expect(jpegSize(Uint8List.fromList([0x89, 0x50, 0x4E, 0x47])), isNull);
      expect(jpegSize(Uint8List(0)), isNull);
    });

    test('EOI 截断（无 SOF）→ null', () {
      expect(jpegSize(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9])), isNull);
    });
  });

  group('protoOptions 契约（Gate 授权清单与基座协议对齐）', () {
    test('cast/rc/chat/fs/clip 协议在列且协议号文本精确（防 demo/授权清单回归）', () {
      final byName = {for (final (n, p) in protoOptions) n: p};
      // 包含性断言：protoOptions 还承载其余协议（打印/代理/httpapi 等），不锁全量
      expect(byName['聊天'], '/peercap/chat/1.0.0');
      expect(byName['屏幕共享'], '/peercap/cast/1.0.0');
      expect(byName['远程控制'], '/peercap/rc/1.0.0');
      expect(byName['文件分享'], '/peercap/fs/1.0.0');
      // 批次④ clip 协议入列（剪贴板同步授权口径）
      expect(byName['剪贴板同步'], '/peercap/clip/1.0.0');
    });
  });

  group('normPoint（触摸/鼠标坐标归一化，批次⑥ TwinDesk 口径）', () {
    // 容器 500×324，图像 1280×720：contain 后实际显示 500×281.25，上下黑边各 21.375
    const img = Size(1280, 720);
    const box = Size(500, 324);

    test('显示区中心 → (0.5, 0.5)', () {
      final p = normPoint(img, box, const Offset(250, 162))!;
      expect(p.dx, closeTo(0.5, 1e-9));
      expect(p.dy, closeTo(0.5, 1e-9));
    });

    test('显示区左上角 → (0, 0)（黑边内点击已被 contain 偏移修正）', () {
      final p = normPoint(img, box, const Offset(0, 21.375))!;
      expect(p.dx, closeTo(0, 1e-6));
      expect(p.dy, closeTo(0, 1e-6));
    });

    test('黑边区域（contain 上下留白）→ null（黑边点击不发事件）', () {
      // y=0 在上黑边内（< 21.375）→ 越界
      expect(normPoint(img, box, const Offset(250, 0)), isNull);
      // y=323 在下黑边内（> 21.375 + 281.25）→ 越界
      expect(normPoint(img, box, const Offset(250, 323)), isNull);
    });

    test('右下角边界值 → (1, 1)', () {
      final p = normPoint(img, box, const Offset(500, 21.375 + 281.25))!;
      expect(p.dx, closeTo(1, 1e-6));
      expect(p.dy, closeTo(1, 1e-6));
    });

    test('未就绪（零尺寸帧/零容器）→ null', () {
      expect(normPoint(Size.zero, box, const Offset(10, 10)), isNull);
      expect(normPoint(img, Size.zero, const Offset(10, 10)), isNull);
    });
  });

  group('QualityMeter（fps/码率/延迟统计，批次⑥ TwinDesk 口径）', () {
    test('等间隔 100ms 帧 → fps = 10（滑动平均；假时钟驱动）', () {
      var t = 0.0;
      final m = QualityMeter(clock: () => t);
      for (var i = 1; i <= 10; i++) {
        t += 100; // 每帧间隔 100ms
        m.onFrame(1000);
      }
      expect(m.fps, closeTo(10, 0.01));
    });

    test('码率 = 1s 窗口字节累计 × 8 / 1000', () {
      var t = 0.0;
      final m = QualityMeter(clock: () => t);
      m.onFrame(100000); // 100KB 单帧
      expect(m.kbps, (100000 * 8 / 1000).round()); // 800 Kbps
    });

    test('StatsRtt 延迟透传 + 文案组装', () {
      final m = QualityMeter();
      expect(m.label.contains('—'), isTrue); // 无 rtt → 占位
      m.onRtt(42);
      expect(m.label.contains('42ms'), isTrue);
    });

    test('1s 窗口外旧帧剔除后码率归零（滚动回收，假时钟驱动）', () {
      var t = 0.0;
      final m = QualityMeter(clock: () => t);
      m.onFrame(100000); // t=0 → 800 Kbps
      expect(m.kbps, 800);
      t += 1001; // 窗口过期（now - t > 1000）
      expect(m.kbps, 0);
    });
  });
}
