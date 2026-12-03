import 'package:flutter/material.dart';

/// 线性图标 —— 复刻原型 IC 图标集（24×24 视窗 / stroke 1.7 / 圆角端点）。
/// SVG path 命令逐条映射为 Flutter Path；圆弧规则：SVG sweep=1 → clockwise=true。
class LineIcon extends StatelessWidget {
  final String name;
  final double size;
  final Color? color;
  const LineIcon(this.name, {super.key, this.size = 16, this.color});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(size),
      painter: _IconPainter(name, color ?? _currentColor(context)),
    );
  }

  /// 取当前文字色（与原型 svg.ic 的 currentColor 等价）
  static Color _currentColor(BuildContext context) {
    final s = DefaultTextStyle.of(context).style;
    return s.color ?? const Color(0xFF1c2430);
  }
}

class _IconPainter extends CustomPainter {
  final String name;
  final Color color;
  _IconPainter(this.name, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24, size.height / 24);
    final pb = _PB();
    _build(pb);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.7
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color;
    canvas.drawPath(pb.p, paint);
  }

  void _build(_PB b) {
    switch (name) {
      case 'monitor': // 首页
        b.rrect(3, 4, 18, 12, 2); b.l(8, 20, 16); b.l(12, 16, 12, 20);
      case 'key': // 设备
        b.circle(8, 15, 4); b.l(11, 12, 20, 3); b.l(17, 6, 19.5, 8.5); b.l(14, 9, 16, 11);
      case 'folder': // 传输
        b.m(3, 6); b.arc(5, 4, 2, cw: true); b.l(9, 4); b.l(11, 6.5); b.l(19, 6.5);
        b.arc(21, 8.5, 2, cw: true); b.v(17); b.arc(19, 19, 2, cw: true); b.l(5, 19);
        b.arc(3, 17, 2, cw: true); b.z();
      case 'users': // 分组
        b.circle(9, 8, 3.5);
        b.m(3.5, 19); b.c(4.1, 16, 6.3, 14.5, 9, 14.5); b.c(11.7, 14.5, 13.9, 16, 14.5, 19);
        b.circle(16.5, 9, 2.5);
        b.m(16, 14.6); b.c(18.4, 14.8, 20, 16.2, 20.5, 18.6);
      case 'chart': // 统计
        b.l(4, 20, 4, 10); b.l(10, 20, 10, 4); b.l(16, 20, 16, 13); b.l(21, 20, 3, 20);
      case 'gear': // 设置
        b.circle(12, 12, 3.2);
        b.l(12, 3, 12, 5.4); b.l(12, 18.6, 12, 21); b.l(3, 12, 5.4, 12); b.l(18.6, 12, 21, 12);
        b.l(5.6, 5.6, 7.3, 7.3); b.l(16.7, 16.7, 18.4, 18.4);
        b.l(18.4, 5.6, 16.7, 7.3); b.l(7.3, 16.7, 5.6, 18.4);
      case 'term':
        b.rrect(3, 4, 18, 16, 2); b.l(7, 9, 10, 12); b.l(10, 12, 7, 15); b.l(12.5, 15, 17, 15);
      case 'globe':
        b.circle(12, 12, 8.5); b.l(3.5, 12, 20.5, 12);
        b.m(12, 3.5); b.c(14.5, 5.8, 15.8, 8.6, 15.8, 12); b.c(15.8, 15.4, 14.5, 18.2, 12, 20.5);
        b.c(9.5, 18.2, 8.2, 15.4, 8.2, 12); b.c(8.2, 8.6, 9.5, 5.8, 12, 3.5); b.z();
      case 'printer':
        b.l(7, 8, 7, 4); b.l(7, 4, 17, 4); b.l(17, 4, 17, 8);
        b.m(5, 8); b.l(19, 8); b.arc(21, 10, 2, cw: true); b.v(15); b.l(17, 15, 17, 19);
        b.l(17, 19, 7, 19); b.l(7, 19, 7, 15); b.l(3, 15, 3, 10); b.arc(5, 8, 2, cw: true); b.z();
        b.rrect(9, 14, 6, 3);
      case 'plug':
        b.l(9, 3, 9, 8); b.l(15, 3, 15, 8);
        b.m(7, 8); b.l(17, 8); b.v(11); b.arc(12, 16, 5, cw: true); b.arc(7, 11, 5, cw: true); b.z();
        b.l(12, 16, 12, 21);
      case 'link':
        b.l(9.5, 14.5, 14.5, 9.5);
        b.m(8, 12); b.l(5.2, 14.8); b.arc(10.2, 19.8, 3.5, cw: false); b.l(13, 17);
        b.m(16, 12); b.l(18.8, 9.2); b.arc(13.8, 4.2, 3.5, cw: false); b.l(11, 7);
      case 'antenna':
        b.l(12, 21, 12, 11); b.l(12, 11, 7.5, 6); b.l(12, 11, 16.5, 6);
        b.l(4, 4, 7.5, 6); b.l(20, 4, 16.5, 6);
      case 'eye':
        b.m(2.5, 12); b.c(5.5, 6.5, 8.5, 5.5, 12, 5.5); b.c(15.5, 5.5, 18.5, 6.5, 21.5, 12);
        b.c(18.5, 17.5, 15.5, 18.5, 12, 18.5); b.c(8.5, 18.5, 5.5, 17.5, 2.5, 12); b.z();
        b.circle(12, 12, 2.8);
      case 'file':
        b.m(6, 3); b.l(14, 3); b.l(18, 7); b.v(21); b.l(6, 21, 6, 3); b.z();
        b.l(14, 3, 14, 7); b.l(14, 7, 18, 7);
      case 'shield':
        b.m(12, 3); b.l(19, 5.5); b.v(11.5); b.c(19, 16, 16, 19.3, 12, 21);
        b.c(8, 19.3, 5, 16, 5, 11.5); b.l(5, 5.5, 12, 3); b.z();
      case 'clock':
        b.circle(12, 12, 8.5); b.l(12, 7, 12, 12); b.l(12, 12, 15.5, 14);
      case 'refresh':
        b.m(20, 12); b.arc(17.7, 17.6, 8, large: true, cw: false);
        b.l(20, 12, 20, 17); b.l(20, 17, 15, 17);
      case 'copy':
        b.rrect(8, 8, 12, 12, 2);
        b.m(16, 8); b.v(6); b.arc(14, 4, 2, cw: false); b.l(6, 4); b.arc(4, 6, 2, cw: false);
        b.v(14); b.arc(6, 16, 2, cw: false); b.l(8, 16);
      case 'send':
        b.l(21, 3, 10, 14);
        b.m(21, 3); b.l(14, 21); b.l(10, 14); b.l(3, 10); b.z();
      case 'power':
        b.l(12, 3, 12, 11);
        b.m(6.2, 6.5); b.arc(17.8, 6.5, 8, large: true, cw: false);
      case 'mic':
        b.rrect(9, 3, 6, 11, 3);
        b.m(5, 11); b.arc(19, 11, 7, cw: false); b.l(12, 18, 12, 21);
      case 'emo':
        b.circle(12, 12, 8.5); b.dot(8.5, 10); b.dot(15.5, 10);
        b.m(8.5, 14.5); b.c(9.5, 15.7, 10.7, 16.3, 12, 16.3); b.c(13.3, 16.3, 14.5, 15.7, 15.5, 14.5);
      case 'bell':
        b.m(6, 9); b.arc(18, 9, 6, large: true, cw: true);
        b.c(18, 14, 20, 15, 20, 15); b.l(20, 15, 4, 15); b.c(4, 15, 6, 14, 6, 9);
        b.m(10, 20); b.arc(14, 20, 2, cw: false);
      case 'rocket':
        b.rrect(4, 3, 16, 18, 2); b.l(8, 7, 16, 7); b.l(8, 11, 16, 11); b.l(8, 15, 13, 15);
      case 'brush':
        b.m(12, 3); b.l(13.5, 8); b.l(18, 9.5); b.l(13.5, 11); b.l(12, 16);
        b.l(10.5, 11); b.l(6, 9.5); b.l(10.5, 8); b.z();
      case 'search':
        b.circle(11, 11, 7); b.l(16.5, 16.5, 21, 21);
      case 'play':
        b.m(7, 5); b.l(19, 12); b.l(7, 19); b.z();
      case 'chev':
        b.l(9, 6, 15, 12); b.l(15, 12, 9, 18);
      case 'plus':
        b.l(12, 5, 12, 19); b.l(5, 12, 19, 12);
      // 2026-12-03 UI 优化：窗口控制三钮 + 空态图标
      case 'min':
        b.l(7, 12, 17, 12);
      case 'max':
        b.rrect(7, 7, 10, 10, 2);
      case 'close':
        b.l(8, 8, 16, 16); b.l(16, 8, 8, 16);
      case 'inbox':
        b.rrect(5, 6, 14, 12, 2); b.l(5, 12, 10, 12); b.l(14, 12, 19, 12);
      default: // 兜底：圆点
        b.circle(12, 12, 8);
    }
  }

  @override
  bool shouldRepaint(covariant _IconPainter old) => old.name != name || old.color != color;
}

/// Path 构建器：把常用 SVG 命令收敛成短方法，图标定义保持一行一条可读性。
/// 内部跟踪当前点（Path API 无法回读），支持 v() 垂直线命令。
class _PB {
  final p = Path();
  double cx = 0, cy = 0; // 当前点游标

  void m(double x, double y) { p.moveTo(x, y); cx = x; cy = y; }
  void l(double x1, double y1, [double? x2, double? y2]) {
    if (x2 == null) {
      p.lineTo(x1, y1); cx = x1; cy = y1; // 单点：延续当前路径
    } else {
      p.moveTo(x1, y1); // 起点新开子路径；省略 y2 时画水平线到 x2
      p.lineTo(x2, y2 ?? y1); cx = x2; cy = y2 ?? y1;
    }
  }
  void v(double y) { p.lineTo(cx, y); cy = y; }
  void c(double x1, double y1, double x2, double y2, double x, double y) {
    p.cubicTo(x1, y1, x2, y2, x, y); cx = x; cy = y;
  }
  void arc(double x, double y, double r, {bool large = false, bool cw = true}) {
    p.arcToPoint(Offset(x, y), radius: Radius.circular(r), largeArc: large, clockwise: cw);
    cx = x; cy = y;
  }
  void circle(double cx2, double cy2, double r) =>
      p.addOval(Rect.fromCircle(center: Offset(cx2, cy2), radius: r));
  void dot(double x, double y) { p.moveTo(x, y); p.lineTo(x + .01, y); }
  void rrect(double x, double y, double w, double h, [double r = 0]) =>
      p.addRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h), Radius.circular(r)));
  void z() => p.close();
}
