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

import '../../core/app_state.dart';
import '../connect.dart';
import '../motion.dart';
import '../shell.dart';
import '../status.dart';
import '../theme.dart';
import '../widgets.dart';
import 'outages.dart' show HealthBanner;

class OverviewPage extends StatelessWidget {
  const OverviewPage({super.key});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final sysNote = '${a.system['note'] ?? ''}';
    return PageBody(
      title: 'Overview',
      children: [
        if (sysNote.isNotEmpty) Note(sysNote, warn: true),
        const HealthBanner(),
        const _Panel(),
        const SizedBox(height: 14),
        const _Stats(),
        const SizedBox(height: 26),
        const _Head('Set up'),
        const _Features(),
        const SizedBox(height: 26),
        _Head('Recent activity', action: 'See all', onAction: () => Shell.go(context, Spot.log)),
        const _Recent(),
      ],
    );
  }
}

class _Head extends StatelessWidget {
  final String title;
  final String? action;
  final VoidCallback? onAction;
  const _Head(this.title, {this.action, this.onAction});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 2, bottom: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: p.muted),
            ),
          ),
          if (action != null)
            InkWell(
              borderRadius: BorderRadius.circular(5),
              onTap: onAction,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      action!,
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: p.accent),
                    ),
                    Icon(Icons.chevron_right_rounded, size: 16, color: p.accent),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// The button, what it is doing, and the choice of how.
class _Panel extends StatelessWidget {
  const _Panel();

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final state = overallState(a);
    final t = a.traffic;
    final glow = switch (state) {
      'on' => p.accent,
      'failed' => p.bad,
      _ => null,
    };
    return Material(
      color: p.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: p.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: AnimatedContainer(
        duration: motion(context, 300),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: const Alignment(0.2, 1),
            colors: [(glow ?? p.card).withValues(alpha: glow == null ? 0 : 0.11), p.card.withValues(alpha: 0)],
          ),
        ),
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const PowerButton(size: 64),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SwapText(
                        overallHead(a),
                        style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600, letterSpacing: -0.3),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        state == 'off' ? offLine(a, 'Press the button') : overallLine(a),
                        style: TextStyle(fontSize: 13.5, color: p.muted),
                      ),
                    ],
                  ),
                ),
                if (t != null && state == 'on')
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(onTime(t), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      Text('connected', style: TextStyle(fontSize: 12, color: p.muted)),
                    ],
                  ),
                if (a.settings.connected) const Padding(padding: EdgeInsets.only(left: 10), child: PauseButton()),
                const SizedBox(width: 4),
              ],
            ),
            const SizedBox(height: 18),
            Padding(
              padding: const EdgeInsets.only(left: 2, bottom: 8),
              child: Text(
                'How to connect',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: p.muted),
              ),
            ),
            LayoutBuilder(builder: (_, c) => ModePicker(across: c.maxWidth >= 620)),
          ],
        ),
      ),
    );
  }
}

/// Lays cards out in as many equal columns as fit, never leaving one alone on a row.
class _Cells extends StatelessWidget {
  final double minWidth;
  final List<Widget> children;
  const _Cells({required this.minWidth, required this.children});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, c) {
      const gap = 12.0;
      var cols = ((c.maxWidth + gap) ~/ (minWidth + gap)).clamp(1, children.length);
      while (children.length % cols != 0) {
        cols--;
      }
      return Column(
        children: [
          for (var i = 0; i < children.length; i += cols)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : gap),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var j = i; j < i + cols; j++) ...[
                      if (j > i) const SizedBox(width: gap),
                      Expanded(child: children[j]),
                    ],
                  ],
                ),
              ),
            ),
        ],
      );
    },
  );
}

class _Stats extends StatelessWidget {
  const _Stats();

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final t = a.traffic;
    final tr = a.trace;
    final viaWarp = warpState(a) == 'on' && tr != null;
    final dnsOn = a.settings.unblock.enabled && a.settings.unblock.dns.enabled;
    return _Cells(
      minWidth: 168,
      children: [
        _Stat(
          icon: Icons.south_rounded,
          label: 'Download',
          value: t == null ? null : '${dataSize(t['down'] ?? 0)}/s',
          graph: [for (final s in a.speeds) s.$1],
          color: p.accent,
        ),
        _Stat(
          icon: Icons.north_rounded,
          label: 'Upload',
          value: t == null ? null : '${dataSize(t['up'] ?? 0)}/s',
          graph: [for (final s in a.speeds) s.$2],
          color: p.good,
        ),
        _Stat(
          icon: Icons.data_usage_rounded,
          label: 'This session',
          value: t == null ? null : dataSize((t['totalDown'] ?? 0) + (t['totalUp'] ?? 0)),
          note: t == null
              ? 'Nothing counted while off'
              : '${dataSize(t['totalDown'] ?? 0)} down · ${dataSize(t['totalUp'] ?? 0)} up',
        ),
        if (viaWarp)
          _Stat(
            icon: Icons.speed_rounded,
            label: 'WARP round trip',
            value: '${tr['ms']} ms',
            note: 'through ${a.warp['city'] ?? tr['colo']}',
          )
        else
          _Stat(
            icon: Icons.dns_rounded,
            label: 'DNS answers',
            value: dnsOn ? '${a.dns['answered'] ?? 0}' : null,
            note: dnsOn ? 'over encrypted DNS' : 'DNS fix is off',
          ),
      ],
    );
  }
}

class _Stat extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? value, note;
  final List<double>? graph;
  final Color? color;
  const _Stat({required this.icon, required this.label, this.value, this.note, this.graph, this.color});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.line),
      ),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: p.muted),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(fontSize: 12.5, color: p.muted, fontWeight: FontWeight.w500),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value ?? '–',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.3,
              color: value == null ? p.idle : p.text,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 6),
          if (graph != null)
            SizedBox(
              height: 26,
              width: double.infinity,
              child: CustomPaint(painter: _Spark(graph!, value == null ? p.idle : color ?? p.accent)),
            )
          else
            SizedBox(
              height: 26,
              child: Align(
                alignment: Alignment.bottomLeft,
                child: Text(
                  note ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: p.muted),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Spark extends CustomPainter {
  final List<double> values;
  final Color color;
  _Spark(this.values, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    final base = size.height - 1;
    if (values.length < 2) {
      canvas.drawLine(Offset(0, base), Offset(size.width, base), line..color = color.withValues(alpha: 0.35));
      return;
    }
    final top = max(values.reduce(max), 1.0);
    const slots = 59;
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = size.width * (slots - (values.length - 1 - i)) / slots;
      final y = base - (base - 2) * values[i] / top;
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    final first = size.width * (slots - (values.length - 1)) / slots;
    final fill = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(first, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withValues(alpha: 0.22), color.withValues(alpha: 0)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(path, line);
  }

  @override
  bool shouldRepaint(_Spark old) => true;
}

class _Features extends StatelessWidget {
  const _Features();

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final u = a.settings.unblock, w = a.settings.warp;
    final ws = warpState(a);
    final by = standby(a);
    return _Cells(
      minWidth: 300,
      children: [
        _Feature(
          spot: Spot.unblock,
          state: unblockState(a),
          pill: stateWord(unblockState(a)),
          line: u.enabled ? unblockLine(a) : 'Split proxy and DNS fix, for sites and apps the network blocks.',
          facts: [
            if (u.enabled && u.proxy.enabled) 'Proxy 127.0.0.1:${u.proxy.port}',
            if (u.enabled && u.dns.enabled) 'DNS 127.0.0.1:${u.dns.port}',
          ],
        ),
        _Feature(
          spot: Spot.warp,
          state: ws,
          pill: by && ws == 'on' ? 'Standing by' : stateWord(ws),
          line: w.enabled
              ? warpLine(a)
              : by
              ? backupLine(a)
              : 'A tunnel through Cloudflare, for anything Unblock can\'t open.',
          facts: [
            if (ws == 'on') 'Proxy 127.0.0.1:${w.port}',
            if (ws == 'on' && a.warp['endpoint'] != null) 'via ${a.warp['endpoint']}',
            if (w.enabled && ws == 'on' && a.trace?['ip'] != null) 'exit ${a.trace!['ip']}',
          ],
        ),
      ],
    );
  }
}

class _Feature extends StatelessWidget {
  final Spot spot;
  final String state, pill, line;
  final List<String> facts;
  const _Feature({required this.spot, required this.state, required this.pill, required this.line, required this.facts});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Tile(
      onTap: () => Shell.go(context, spot),
      padding: const EdgeInsets.fromLTRB(14, 14, 10, 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Badge2(spot.icon, color: state == 'off' ? p.muted : p.accent),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(spot.label, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                    const SizedBox(width: 9),
                    Pill(pill, p.forState(state == 'off' ? null : state)),
                  ],
                ),
                const SizedBox(height: 5),
                Text(line, style: TextStyle(fontSize: 13, height: 1.4, color: p.muted)),
                if (facts.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 14,
                    runSpacing: 2,
                    children: [for (final f in facts) Text(f, style: mono(context, size: 11.5, color: p.muted))],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 6),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Icon(Icons.chevron_right_rounded, size: 20, color: p.muted),
          ),
        ],
      ),
    );
  }
}

class _Recent extends StatelessWidget {
  const _Recent();

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final lines = a.log.reversed.take(5).toList();
    return Tile(
      onTap: () => Shell.go(context, Spot.log),
      padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
      child: lines.isEmpty
          ? Text('Nothing yet. What OpenAir does shows up here.', style: TextStyle(fontSize: 13, color: p.muted))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final l in lines)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2.5),
                    child: Text.rich(
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      TextSpan(
                        children: [
                          TextSpan(
                            text: '${'${l['t']}'.substring(11, 16)}   ',
                            style: mono(context, size: 11.5, color: p.muted),
                          ),
                          TextSpan(
                            text: '${l['src']}'.padRight(8),
                            style: mono(context, size: 11.5, color: p.accent),
                          ),
                          TextSpan(text: '${l['msg']}', style: TextStyle(fontSize: 12.5, color: p.text)),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}
