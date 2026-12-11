import 'dart:math';

import 'package:material_ui/material_ui.dart';

/// The OpenAir mark: a ring that is open at the top right, with a dot escaping through it.
/// tools/make_icons.py draws the same shape.
class Logo extends StatelessWidget {
  final double size;
  final Color? color;
  final bool tile;
  const Logo({super.key, this.size = 28, this.color, this.tile = false});

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.primary;
    final mark = CustomPaint(size: Size.square(size), painter: _Mark(tile ? Colors.white : c));
    if (!tile) return mark;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(size * 0.23)),
      child: mark,
    );
  }
}

class _Mark extends CustomPainter {
  final Color color;
  _Mark(this.color);

  static const gapStart = -62.0, gapEnd = -8.0;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final c = Offset(s / 2, s / 2);
    final ring = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.088
      ..strokeCap = StrokeCap.round;
    const start = gapEnd * pi / 180;
    const sweep = (360 - (gapEnd - gapStart)) * pi / 180;
    canvas.drawArc(Rect.fromCircle(center: c, radius: s * 0.245), start, sweep, false, ring);
    const mid = (gapStart + gapEnd) / 2 * pi / 180;
    canvas.drawCircle(c + Offset(cos(mid), sin(mid)) * (s * 0.365), s * 0.06, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_Mark old) => old.color != color;
}
