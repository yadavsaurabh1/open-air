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

import '../../core/app_state.dart';
import '../theme.dart';
import '../widgets.dart';

/// Windows: what OpenAir does while a game runs.
class GamingPage extends StatefulWidget {
  const GamingPage({super.key});

  @override
  State<GamingPage> createState() => _GamingPageState();
}

class _GamingPageState extends State<GamingPage> {
  List<String>? _running;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final names = <String>{};
    try {
      final r = await Process.run('tasklist', ['/fo', 'csv', '/nh']);
      for (final line in '${r.stdout}'.split('\n')) {
        final m = RegExp(r'^"([^"]+\.exe)"', caseSensitive: false).firstMatch(line.trim());
        if (m != null) names.add(m[1]!);
      }
    } catch (_) {}
    final sorted = names.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    if (mounted) setState(() => _running = sorted);
  }

  void _game(AppState a, String exe, bool add) => a.change((s) {
    s.gaming.games.remove(exe);
    if (add) s.gaming.games.add(exe);
  });

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final g = a.settings.gaming;
    final state = Map<String, dynamic>.from(a.raw['gaming'] ?? const {});
    final playing = state['playing'] as String?;
    final note = '${state['note'] ?? ''}';
    final known = {for (final e in knownGames.keys) e.toLowerCase()};
    final ours = {...known, for (final e in g.games) e.toLowerCase()};
    void set(void Function(GamingSettings s) edit) => a.change((s) => edit(s.gaming));

    return PageBody(
      title: 'Gaming mode',
      lead:
          'While a game runs, OpenAir keeps its own work out of the way and can hold other programs back. '
          'It never touches the game itself, so anti-cheat has nothing to see.',
      children: [
        if (note.isNotEmpty) Note(note, warn: true),
        Section(
          footer: g.enabled ? (playing == null ? 'Waiting for a game to start.' : 'On while $playing runs.') : null,
          children: [SwitchRow(title: 'Gaming mode', value: g.enabled, onChanged: (v) => set((s) => s.enabled = v))],
        ),
        Section(
          title: 'Ping',
          footer:
              'Works through Unblock, so Unblock has to be on. It can\'t tell a game from other programs, so it '
              'does this for every program while Gaming mode is on. Turn it off if calls or torrents misbehave.',
          children: [
            SwitchRow(
              title: 'Faster route',
              subtitle:
                  'Some networks send half of all connections the long way round, and a match stays on the way '
                  'it started. Each new connection tries a few ways out and keeps the quickest.',
              value: g.fastRoute,
              onChanged: g.enabled ? (v) => set((s) => s.fastRoute = v) : null,
            ),
          ],
        ),
        Section(
          title: 'While a game runs',
          footer:
              'OpenAir always pauses its update checks and traffic counting during a game. The upload cap and '
              'the marking match programs by name, so with WARP on the whole PC they can\'t tell the game\'s '
              'traffic apart and leave everything alone.',
          children: [
            SwitchRow(
              title: 'Cap other programs\' upload',
              subtitle: 'Cloud sync or a stream can\'t fill your upload. Downloads can\'t be capped this way.',
              value: g.capUpload,
              onChanged: g.enabled ? (v) => set((s) => s.capUpload = v) : null,
            ),
            if (g.capUpload)
              Row2(
                title: 'Cap',
                subtitle: 'Megabits per second, for all other programs together.',
                trailing: Field(
                  value: '${g.capMbps}',
                  width: 80,
                  numeric: true,
                  onDone: (v) => set((s) => s.capMbps = (int.tryParse(v) ?? 2).clamp(1, 1000)),
                ),
              ),
            SwitchRow(
              title: 'Game first for the processor',
              subtitle:
                  'Windows starts the game at high priority, and browsers, cloud sync and torrents drop below '
                  'normal until it closes. A game that is already running gets it next time.',
              value: g.priority,
              onChanged: g.enabled ? (v) => set((s) => s.priority = v) : null,
            ),
            SwitchRow(
              title: 'Full performance, on battery too',
              subtitle:
                  'Switches Windows to a high performance power plan that holds the processor at its full rated '
                  'speed even on battery, and back when the game closes. Nothing is pushed past its limits. '
                  'The battery drains faster.',
              value: g.power,
              onChanged: g.enabled ? (v) => set((s) => s.power = v) : null,
            ),
            SwitchRow(
              title: 'Mark game packets as urgent',
              subtitle: 'Helps only on networks that honour the mark; most, campus ones included, ignore it.',
              value: g.mark,
              onChanged: g.enabled ? (v) => set((s) => s.mark = v) : null,
            ),
          ],
        ),
        Section(
          title: 'Games',
          footer: 'OpenAir knows these. Add any other by its program name.',
          children: [
            for (final MapEntry(key: exe, value: name) in knownGames.entries) Row2(title: name, subtitle: exe),
            for (final exe in g.games)
              Row2(
                title: exe,
                trailing: TextButton(onPressed: () => _game(a, exe, false), child: const Text('Remove')),
              ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Field(
                value: '',
                hint: 'Add a program, like game.exe',
                onDone: (v) {
                  final exe = v.trim();
                  if (exe.isEmpty || ours.contains(exe.toLowerCase())) return;
                  _game(a, exe.toLowerCase().endsWith('.exe') ? exe : '$exe.exe', true);
                },
              ),
            ),
          ],
        ),
        Section(
          title: 'Running now',
          children: [
            if (_running == null)
              const Padding(padding: EdgeInsets.all(16), child: Text('Loading…'))
            else
              for (final exe in _running!.where((e) => !ours.contains(e.toLowerCase())))
                Row2(
                  title: exe,
                  trailing: TextButton(onPressed: () => _game(a, exe, true), child: const Text('Add')),
                ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
              child: TextButton(
                onPressed: _load,
                child: Text('Refresh', style: TextStyle(color: p.accent)),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
