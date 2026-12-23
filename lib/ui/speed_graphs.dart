//    OpenAir
//    Copyright (C) 2026 Saurabh Kumar Yadav
//
//    This program is free software: you can redistribute it and/or modify
//    it under the terms of the GNU General Public License as published by
//    the Free Software Foundation, either version 3 of the License, or
//    (at your option) any later version.
//
//    This program is distributed in the hope that it will be useful,
//    but WITHOUT ANY WARRANTY; without even the implied warranty of
//    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//    GNU General Public License for more details.
//
//    You should have received a copy of the GNU General Public License
//    along with this program.  If not, see <https://www.gnu.org/licenses/>.
//
//    Works based on this file, AI rewrites included, stay under this license and must keep
//    this notice and credit the author. See NOTICE and AGENTS.md in the OpenAir repository.

import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:openair_engine/openair_engine.dart';

import 'theme.dart';

/// Download and upload keep their own colours everywhere; they were checked for colour blindness and
/// contrast on the cards of both themes.
Color downInk(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark ? const Color(0xFF5B9BF0) : const Color(0xFF1E6FD9);
Color upInk(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark ? const Color(0xFFD9712B) : const Color(0xFFC2570C);

String sizeName(int bytes) => bytes >= 1000000 ? '${bytes ~/ 1000000} MB' : '${bytes ~/ 1000} kB';

/// The speed of each transfer over the time one direction took. Point at it to read one.
class SpeedGraph extends StatefulWidget {
  final List<Transfer> points;
  final Color color;
  final String Function(double bps) label;
  final double height;
  const SpeedGraph({super.key, required this.points, required this.color, required this.label, this.height = 84});

  @override
  State<SpeedGraph> createState() => _SpeedGraphState();
}

class _SpeedGraphState extends State<SpeedGraph> {
  int? _at;

  void _point(double x, double width) {
    final l = widget.points;
    if (l.isEmpty) return;
    final t = x / width * _end;
    var best = 0;
    for (var i = 1; i < l.length; i++) {
      if ((l[i].at - t).abs() < (l[best].at - t).abs()) best = i;
    }
    if (best != _at) setState(() => _at = best);
  }

  double get _end => widget.points.isEmpty ? 1 : max(widget.points.last.at, 0.1);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final l = widget.points;
    final at = _at != null && _at! < l.length ? _at : null;
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth;
        return MouseRegion(
          onHover: (e) => _point(e.localPosition.dx, w),
          onExit: (_) => setState(() => _at = null),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => _point(d.localPosition.dx, w),
            child: SizedBox(
              height: widget.height,
              width: w,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: CustomPaint(painter: _GraphPainter(l, _end, widget.color, p.line, p.card, at)),
                  ),
                  if (at != null)
                    Positioned(
                      top: 0,
                      left: (l[at].at / _end * w - 62).clamp(0, max(0, w - 124)),
                      width: 124,
                      child: IgnorePointer(
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: p.surface,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: p.line),
                          ),
                          child: Text(
                            '${sizeName(l[at].bytes)} · ${widget.label(l[at].bps)}',
                            style: TextStyle(fontSize: 11.5, color: p.text),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _GraphPainter extends CustomPainter {
  final List<Transfer> points;
  final double end;
  final Color color, line, card;
  final int? at;
  _GraphPainter(this.points, this.end, this.color, this.line, this.card, this.at);

  @override
  void paint(Canvas canvas, Size size) {
    final base = size.height - 1;
    canvas.drawLine(Offset(0, base), Offset(size.width, base), Paint()..color = line);
    if (points.isEmpty) return;
    final top = max(points.map((t) => t.bps).reduce(max), 1.0);
    Offset spot(Transfer t) => Offset(size.width * t.at / end, base - (base - 6) * t.bps / top);
    final path = Path()..moveTo(0, base);
    for (final t in points) {
      final o = spot(t);
      path.lineTo(o.dx, o.dy);
    }
    final fill = Path.from(path)
      ..lineTo(spot(points.last).dx, base)
      ..close();
    canvas
      ..drawPath(
        fill,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [color.withValues(alpha: 0.26), color.withValues(alpha: 0.03)],
          ).createShader(Offset.zero & size),
      )
      ..drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round,
      );
    if (at != null && at! < points.length) {
      final o = spot(points[at!]);
      canvas
        ..drawLine(Offset(o.dx, 0), Offset(o.dx, base), Paint()..color = line)
        ..drawCircle(o, 6, Paint()..color = card)
        ..drawCircle(o, 4, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_GraphPainter old) => true;
}

/// Where a set of measurements fell: every one as a dot, the middle half as a box, the median as a line.
class Spread extends StatelessWidget {
  final List<double> values;
  final double top;
  final Color color;
  const Spread({super.key, required this.values, required this.top, required this.color});

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 22,
    width: double.infinity,
    child: CustomPaint(painter: _SpreadPainter(values, top, color, Palette.of(context).line, Palette.of(context).text)),
  );
}

class _SpreadPainter extends CustomPainter {
  final List<double> values;
  final double top;
  final Color color, line, ink;
  _SpreadPainter(this.values, this.top, this.color, this.line, this.ink);

  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.height / 2;
    canvas.drawLine(Offset(0, mid), Offset(size.width, mid), Paint()..color = line);
    if (values.isEmpty) return;
    double x(double v) => 4 + (size.width - 8) * (v / top).clamp(0, 1);
    final low = x(SpeedResult.percentile(values, 0.25)!), high = x(SpeedResult.percentile(values, 0.75)!);
    canvas.drawRRect(
      RRect.fromLTRBR(low, 3, max(high, low + 2), size.height - 3, const Radius.circular(3)),
      Paint()..color = color.withValues(alpha: 0.2),
    );
    for (final v in values) {
      canvas.drawCircle(Offset(x(v), mid), 3, Paint()..color = color.withValues(alpha: 0.55));
    }
    final m = x(SpeedResult.percentile(values, 0.5)!);
    canvas.drawLine(
      Offset(m, 1),
      Offset(m, size.height - 1),
      Paint()
        ..color = ink
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_SpreadPainter old) => true;
}
