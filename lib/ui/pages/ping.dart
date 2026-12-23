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

import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:openair_engine/openair_engine.dart';

import '../../core/app_state.dart';
import '../motion.dart';
import '../shell.dart';
import '../theme.dart';
import '../widgets.dart';

/// Live ping to where games keep their servers, to look at before queueing.
class PingPage extends StatefulWidget {
  const PingPage({super.key});

  @override
  State<PingPage> createState() => _PingPageState();
}

class _PingPageState extends State<PingPage> {
  static const _first = 3;
  final _all = [for (final r in gameRegions) RegionPing(r)];
  bool _more = false;
  Timer? _timer;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _measure();
    _timer = Timer.periodic(const Duration(milliseconds: 1200), (_) => _measure());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _measure() async {
    if (_busy || !mounted) return;
    final a = context.getInheritedWidgetOfExactType<AppScope>()?.notifier;
    if (a != null && (!a.windowVisible || !a.online)) return;
    _busy = true;
    try {
      await Future.wait([for (final r in _more ? _all : _all.take(_first)) r.once()]);
    } finally {
      _busy = false;
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final shown = _more ? _all : _all.take(_first).toList();
    final warp = a.settings.warp.enabled && a.warp['state'] == 'on';
    // two levels well apart, both seen often, is what two routes look like
    final split = _all.take(_first).any(_twoLevels);

    return PageBody(
      title: Spot.ping.label,
      back: Shell.back(context, Spot.ping),
      lead: 'How far the usual game servers are right now. Look before you queue.',
      children: [
        if (warp) const Note('WARP is on, so apps that go through it get the ping WARP gives them, which is what this may show.'),
        Grow(
          child: !split
              ? const SizedBox(width: double.infinity)
              : Appear(
                  child: Note(
                    'The ping jumps between two levels: this network sends some connections the long way round. A match '
                    'stays on the way it started.${a.settings.gaming.fastRoute ? '' : ' Faster route in Gaming mode picks the quick one.'}',
                  ),
                ),
        ),
        Section(
          footer:
              'Measured to Amazon\'s data centres, where many games run their servers. A game\'s own number can be a '
              'little different. Every ping opens a new connection, as a match does.',
          children: [
            for (final r in shown) _RegionRow(r),
            if (!_more)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () {
                      setState(() => _more = true);
                      _measure();
                    },
                    child: Text('More places', style: TextStyle(color: p.accent)),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

bool _twoLevels(RegionPing r) {
  final t = r.answered..sort();
  if (t.length < 10) return false;
  var gap = 0, at = 0;
  for (var i = 1; i < t.length; i++) {
    if (t[i] - t[i - 1] > gap) (gap, at) = (t[i] - t[i - 1], i);
  }
  return gap > 35 && at >= 3 && t.length - at >= 3;
}

class _RegionRow extends StatelessWidget {
  final RegionPing r;
  const _RegionRow(this.r);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final ms = r.typical;
    final (word, color) = ms == null
        ? ('', p.muted)
        : ms <= 70
        ? ('Good', p.good)
        : ms <= 130
        ? ('Playable', p.wait)
        : ('Far', p.bad);
    final lost = r.times.isEmpty ? 0 : (100 * r.lost / r.times.length).round();
    final detail = ms == null
        ? (r.times.length > 2 ? 'No answer' : 'Measuring…')
        : '${r.least} to ${r.most} ms${r.jitter == null ? '' : ' · jitter ${r.jitter}'}${lost > 0 ? ' · $lost% lost' : ''}';
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: phone ? 16 : 14, vertical: phone ? 14 : 12),
      child: Row(
        children: [
          Expanded(
            flex: 5,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(child: Text(r.region.name, style: TextStyle(fontSize: phone ? 16 : 14, fontWeight: FontWeight.w500))),
                    if (word.isNotEmpty) ...[const SizedBox(width: 8), Pill(word, color)],
                  ],
                ),
                const SizedBox(height: 3),
                Text(detail, style: TextStyle(fontSize: phone ? 13 : 12, color: p.muted)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 4,
            child: SizedBox(
              height: 34,
              child: CustomPaint(size: Size.infinite, painter: _Bars(List.of(r.times), p.accent, p.bad, p.line)),
            ),
          ),
          SizedBox(
            width: phone ? 82 : 92,
            child: Text.rich(
              TextSpan(
                text: ms == null ? '–' : '$ms',
                style: TextStyle(
                  fontSize: phone ? 22 : 21,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.4,
                  color: ms == null ? p.idle : p.text,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
                children: [
                  if (ms != null) TextSpan(text: ' ms', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, letterSpacing: 0, color: p.muted)),
                ],
              ),
              textAlign: TextAlign.right,
            ),
          ),
        ],
      ),
    );
  }
}

// One bar for each ping, newest on the right; a lost one is a short mark in the other colour.
class _Bars extends CustomPainter {
  final List<int?> times;
  final Color ink, lost, base;
  _Bars(this.times, this.ink, this.lost, this.base);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Rect.fromLTWH(0, size.height - 1, size.width, 1), Paint()..color = base);
    const slot = 6.0, wide = 4.0;
    final fit = size.width ~/ slot;
    final show = times.length > fit ? times.sublist(times.length - fit) : times;
    final top = max(80, show.whereType<int>().fold(0, max)).toDouble();
    for (var i = 0; i < show.length; i++) {
      final x = size.width - (show.length - i) * slot + (slot - wide);
      final t = show[i];
      final h = t == null ? 5.0 : max(2.0, (size.height - 2) * t / top);
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTWH(x, size.height - 1 - h, wide, h),
          topLeft: const Radius.circular(1.5),
          topRight: const Radius.circular(1.5),
        ),
        Paint()..color = t == null ? lost : ink.withValues(alpha: i == show.length - 1 ? 1 : 0.55),
      );
    }
  }

  @override
  bool shouldRepaint(_Bars old) => true;
}
