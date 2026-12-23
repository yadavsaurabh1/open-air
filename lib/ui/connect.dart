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


import 'package:material_ui/material_ui.dart';
import 'package:openair_engine/openair_engine.dart';

import '../core/app_state.dart';
import 'motion.dart';
import 'status.dart';
import 'theme.dart';
import 'widgets.dart';

class Mode {
  final String id, title, about;
  final IconData icon;
  const Mode(this.id, this.title, this.icon, this.about);

  static final all = [
    Mode('unblock', 'Unblock', Icons.bolt_rounded, 'Opens blocked sites and apps over your own connection. The fastest.'),
    Mode(
      'backup',
      'Unblock with WARP backup',
      Icons.alt_route_rounded,
      'Unblock first. Whatever it can\'t open goes through WARP by itself.',
    ),
    Mode('warp', 'WARP', Icons.cloud_rounded, 'Everything goes through Cloudflare. Opens the most, a little slower.'),
  ];

  static List<Mode> get available => [
    for (final m in all)
      if (m.id != 'backup' || Settings.backupAvailable) m,
  ];
}

/// The one switch: starts whichever mode is picked, or stops everything. A single ring runs out from
/// it at the moment the connection is up.
class PowerButton extends StatefulWidget {
  final double size;
  const PowerButton({super.key, this.size = 72});

  @override
  State<PowerButton> createState() => _PowerButtonState();
}

class _PowerButtonState extends State<PowerButton> with SingleTickerProviderStateMixin {
  late final _ring = AnimationController(vsync: this, duration: const Duration(milliseconds: 750));
  String? _was;
  bool _down = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final state = overallState(AppScope.of(context));
    if (state == 'on' && _was != null && _was != 'on' && !MediaQuery.disableAnimationsOf(context)) _ring.forward(from: 0);
    _was = state;
  }

  @override
  void dispose() {
    _ring.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final size = widget.size;
    final state = overallState(a);
    final on = a.settings.connected;
    final busy = state == 'starting';
    final fill = switch (state) {
      'on' => p.accent,
      'failed' => p.bad,
      'waiting' => p.wait,
      _ => p.card,
    };
    final solid = on && !busy;
    final halo = size * 0.11;
    final change = motion(context, 260);
    return Semantics(
      button: true,
      label: on ? 'Disconnect' : 'Connect',
      child: Tooltip(
        message: on ? 'Disconnect' : 'Connect',
        child: SizedBox.square(
          dimension: size + halo * 2,
          child: Stack(
            alignment: Alignment.center,
            clipBehavior: Clip.none,
            children: [
              AnimatedBuilder(
                animation: _ring,
                builder: (_, _) => _ring.isAnimating
                    ? CustomPaint(
                        size: Size.square(size),
                        painter: _Ring(Curves.easeOutCubic.transform(_ring.value), p.accent, size * 0.3),
                      )
                    : const SizedBox.shrink(),
              ),
              AnimatedContainer(
                duration: motion(context, 420),
                curve: Curves.easeOutBack,
                width: size + (solid ? halo * 2 : 0),
                height: size + (solid ? halo * 2 : 0),
                decoration: BoxDecoration(shape: BoxShape.circle, color: fill.withValues(alpha: solid ? 0.16 : 0)),
              ),
              AnimatedScale(
                scale: _down ? 0.95 : 1,
                duration: motion(context, 110),
                curve: Curves.easeOut,
                child: AnimatedContainer(
                  duration: change,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: solid ? fill : p.card,
                    border: Border.all(color: solid ? fill : (busy ? p.line : p.idle), width: 1.5),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: solid ? 0 : 0.12),
                        blurRadius: 2,
                        offset: const Offset(0, 1),
                      ),
                    ],
                  ),
                  child: Material(
                    type: MaterialType.transparency,
                    shape: const CircleBorder(),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => a.change((s) => s.connect(!on)),
                      onHighlightChanged: (v) => setState(() => _down = v),
                      child: SizedBox.square(
                        dimension: size - 3,
                        child: TweenAnimationBuilder<Color?>(
                          tween: ColorTween(end: solid ? onAccent(context) : (busy ? p.accent : p.muted)),
                          duration: change,
                          builder: (_, ink, _) => Icon(Icons.power_settings_new_rounded, size: size * 0.44, color: ink),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              IgnorePointer(
                child: AnimatedSwitcher(
                  duration: motion(context, 200),
                  child: busy
                      ? SizedBox.square(
                          dimension: size,
                          child: CircularProgressIndicator(strokeWidth: 2.5, color: p.accent),
                        )
                      : const SizedBox.shrink(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Ring extends CustomPainter {
  final double t, reach;
  final Color color;
  _Ring(this.t, this.color, this.reach);

  @override
  void paint(Canvas canvas, Size size) => canvas.drawCircle(
    size.center(Offset.zero),
    size.width / 2 + reach * t,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5 * (1 - t) + 0.5
      ..color = color.withValues(alpha: 0.55 * (1 - t)),
  );

  @override
  bool shouldRepaint(_Ring old) => old.t != t || old.color != color;
}

/// Off for a while, then on again by itself.
class PauseButton extends StatelessWidget {
  final Color? color;
  const PauseButton({super.key, this.color});

  static const lengths = {5: '5 minutes', 15: '15 minutes', 60: '1 hour', 180: '3 hours'};

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final ink = color ?? Palette.of(context).muted;
    return PopupMenuButton<int>(
      tooltip: 'Pause for a while',
      position: PopupMenuPosition.under,
      onSelected: (m) => a.change((s) => s.pause(Duration(minutes: m))),
      itemBuilder: (_) => [
        for (final e in lengths.entries)
          PopupMenuItem(
            value: e.key,
            height: phone ? 48 : 34,
            child: Text('Pause for ${e.value}', style: TextStyle(fontSize: phone ? 15 : 13)),
          ),
      ],
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: phone ? 14 : 8, vertical: phone ? 10 : 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.pause_rounded, size: phone ? 20 : 16, color: ink),
            const SizedBox(width: 5),
            Text('Pause', style: TextStyle(fontSize: phone ? 14 : 13, fontWeight: FontWeight.w500, color: ink)),
          ],
        ),
      ),
    );
  }
}

/// Which of the ways to connect the button uses. Side by side when there is room.
class ModePicker extends StatelessWidget {
  final bool across;
  const ModePicker({super.key, this.across = false});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final tiles = [
      for (final m in Mode.available)
        _ModeTile(m, selected: a.settings.mode == m.id, onTap: () => a.change((s) => s.setMode(m.id)), p: p, stacked: across),
    ];
    if (!across) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, t) in tiles.indexed) Padding(padding: EdgeInsets.only(top: i == 0 ? 0 : 8), child: t),
        ],
      );
    }
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, t) in tiles.indexed) ...[if (i > 0) const SizedBox(width: 10), Expanded(child: t)],
        ],
      ),
    );
  }
}

class _ModeTile extends StatelessWidget {
  final Mode mode;
  final bool selected;
  final VoidCallback onTap;
  final Palette p;
  final bool stacked;
  const _ModeTile(this.mode, {required this.selected, required this.onTap, required this.p, this.stacked = false});

  @override
  Widget build(BuildContext context) {
    final icon = Icon(mode.icon, size: phone ? 22 : 18, color: selected ? p.accent : p.muted);
    final title = Text(
      stacked ? modeShort[mode.id]! : mode.title,
      maxLines: stacked ? 1 : null,
      overflow: stacked ? TextOverflow.ellipsis : null,
      style: TextStyle(fontSize: phone ? 16 : 13.5, fontWeight: FontWeight.w600, height: 1.25),
    );
    final about = Text(
      mode.about,
      style: TextStyle(fontSize: phone ? 14 : 12.5, height: 1.4, color: p.muted),
    );
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      child: Tile(
        selected: selected,
        onTap: onTap,
        padding: phone ? const EdgeInsets.fromLTRB(16, 14, 14, 14) : const EdgeInsets.fromLTRB(13, 12, 12, 13),
        child: stacked
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      icon,
                      const SizedBox(width: 8),
                      Expanded(child: title),
                      const SizedBox(width: 6),
                      _Radio(selected, p),
                    ],
                  ),
                  const SizedBox(height: 7),
                  about,
                ],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(padding: const EdgeInsets.only(top: 1), child: icon),
                  SizedBox(width: phone ? 14 : 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [title, const SizedBox(height: 3), about],
                    ),
                  ),
                  const SizedBox(width: 8),
                  _Radio(selected, p),
                ],
              ),
      ),
    );
  }
}

class _Radio extends StatelessWidget {
  final bool on;
  final Palette p;
  const _Radio(this.on, this.p);

  @override
  Widget build(BuildContext context) {
    final d = phone ? 22.0 : 17.0;
    return AnimatedContainer(
      duration: motion(context, 140),
      width: d,
      height: d,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: on ? p.accent : Colors.transparent,
        border: Border.all(color: on ? p.accent : p.idle, width: 1.5),
      ),
      child: on ? Icon(Icons.check_rounded, size: d * 0.7, color: onAccent(context)) : null,
    );
  }
}
