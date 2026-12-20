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

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:openair_engine/openair_engine.dart';

import '../core/app_state.dart';
import 'status.dart';
import 'theme.dart';
import 'widgets.dart';

class Mode {
  final String id, title, about;
  final IconData icon;
  const Mode(this.id, this.title, this.icon, this.about);

  // on a PC the backup is a proxy, and only programs that follow the system proxy pass through it
  static final _pc = Platform.isWindows || Platform.isLinux;

  static final all = [
    Mode('unblock', 'Unblock', Icons.bolt_rounded, 'Opens blocked sites and apps over your own connection. The fastest.'),
    Mode(
      'backup',
      'Unblock with WARP backup',
      Icons.alt_route_rounded,
      _pc
          ? 'Unblock first. In browsers and other programs that follow the system proxy, whatever it can\'t open goes through WARP.'
          : 'Unblock first. Whatever it can\'t open goes through WARP by itself.',
    ),
    Mode('warp', 'WARP', Icons.cloud_rounded, 'Everything goes through Cloudflare. Opens the most, a little slower.'),
  ];

  static List<Mode> get available => [
    for (final m in all)
      if (m.id != 'backup' || Settings.backupAvailable) m,
  ];
}

/// The one switch: starts whichever mode is picked, or stops everything.
class PowerButton extends StatelessWidget {
  final double size;
  const PowerButton({super.key, this.size = 72});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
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
    return Semantics(
      button: true,
      label: on ? 'Disconnect' : 'Connect',
      child: Tooltip(
        message: on ? 'Disconnect' : 'Connect',
        child: SizedBox.square(
          dimension: size + halo * 2,
          child: Stack(
            alignment: Alignment.center,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 260),
                width: size + (solid ? halo * 2 : 0),
                height: size + (solid ? halo * 2 : 0),
                decoration: BoxDecoration(shape: BoxShape.circle, color: fill.withValues(alpha: solid ? 0.16 : 0)),
              ),
              Material(
                color: solid ? fill : p.card,
                shape: CircleBorder(
                  side: BorderSide(color: solid ? Colors.transparent : (busy ? p.line : p.idle), width: 1.5),
                ),
                elevation: solid ? 0 : 1,
                shadowColor: Colors.black.withValues(alpha: 0.35),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => a.change((s) => s.connect(!on)),
                  child: SizedBox.square(
                    dimension: size,
                    child: Icon(
                      Icons.power_settings_new_rounded,
                      size: size * 0.44,
                      color: solid ? onAccent(context) : (busy ? p.accent : p.muted),
                    ),
                  ),
                ),
              ),
              if (busy)
                IgnorePointer(
                  child: SizedBox.square(
                    dimension: size,
                    child: CircularProgressIndicator(strokeWidth: 2.5, color: p.accent),
                  ),
                ),
            ],
          ),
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
      duration: const Duration(milliseconds: 140),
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
