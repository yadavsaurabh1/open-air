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

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:openair_engine/openair_engine.dart';

import '../../core/app_state.dart';
import '../shell.dart';
import '../theme.dart';
import '../widgets.dart';

/// What OpenAir does while a game runs. The engine says which parts this system has.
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
    if (Platform.isAndroid) return;
    final names = <String>{for (final (_, name) in runningPrograms()) name};
    if (Platform.isWindows) names.removeWhere((n) => !n.toLowerCase().endsWith('.exe'));
    final sorted = names.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    if (mounted) setState(() => _running = sorted);
  }

  /// On without a game: for one the list doesn't know, or to try the settings out.
  Widget _force(AppState a, GamingSettings g) {
    final until = DateTime.fromMillisecondsSinceEpoch(g.forceUntil);
    final on = until.isAfter(DateTime.now());
    void force(int minutes) => a.change(
      (s) => s.gaming.forceUntil = minutes == 0
          ? 0
          : DateTime.now().add(Duration(minutes: minutes)).millisecondsSinceEpoch,
    );
    return Row2(
      title: on ? 'On until ${TimeOfDay.fromDateTime(until).format(context)}' : 'Turn on without a game',
      subtitle: on ? 'Whether or not a game runs.' : 'Goes off by itself when the time is up.',
      trailing: on
          ? TextButton(onPressed: () => force(0), child: const Text('Stop'))
          : Wrap(
              children: [
                for (final (label, minutes) in const [('30 min', 30), ('1 h', 60), ('3 h', 180)])
                  TextButton(onPressed: () => force(minutes), child: Text(label)),
              ],
            ),
    );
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
    final forced = state['forced'] == true || g.forceUntil > DateTime.now().millisecondsSinceEpoch;
    final can = {...?(state['can'] as List?)};
    bool has(GamingHelp h) => can.contains(h.name);
    final android = a.platform == 'android', windows = a.platform == 'windows', mac = a.platform == 'macos';
    final known = {for (final e in gamesHere.keys) e.toLowerCase()};
    final ours = {...known, for (final e in g.games) e.toLowerCase()};
    void set(void Function(GamingSettings s) edit) => a.change((s) => edit(s.gaming));

    return PageBody(
      title: 'Gaming mode',
      lead: android
          ? 'Steadier, quicker connections for games. Android doesn\'t tell apps which game is open, so this works '
                'the whole time it is on.'
          : 'While a game runs, OpenAir keeps its own work out of the way and can hold other programs back. '
                'It never touches the game itself, so anti-cheat has nothing to see.',
      children: [
        if (note.isNotEmpty) Note(note, warn: true),
        Section(
          footer: !g.enabled || android
              ? null
              : playing != null
              ? 'On while $playing runs.'
              : forced
              ? 'On for now, without a game.'
              : 'Waiting for a game to start.',
          children: [
            SwitchRow(title: 'Gaming mode', value: g.enabled, onChanged: (v) => set((s) => s.enabled = v)),
            if (g.enabled && !android) _force(a, g),
          ],
        ),
        Section(
          title: 'Ping',
          footer:
              'Works through Unblock, so Unblock has to be on${mac ? ', with "Cover every program" on as well' : ''}. '
              'It can\'t tell a game from other programs, so it does this for every program while Gaming mode is on. '
              'Turn it off if calls or torrents misbehave.',
          children: [
            SwitchRow(
              title: 'Faster route',
              subtitle:
                  'Some networks send half of all connections the long way round, and a match stays on the way '
                  'it started. Each new connection tries a few ways out and keeps the quickest.',
              value: g.fastRoute,
              onChanged: g.enabled ? (v) => set((s) => s.fastRoute = v) : null,
            ),
            Row2(
              title: Spot.ping.label,
              subtitle: 'How far Mumbai, Singapore and other game servers are right now.',
              opens: true,
              onTap: () => Shell.go(context, Spot.ping),
            ),
          ],
        ),
        Section(
          title: android ? 'Wi-Fi' : 'While a game runs',
          footer: android
              ? 'Android does this only while the screen is on and Unblock or WARP is running. It uses more battery.'
              : 'OpenAir always pauses its update checks and traffic counting during a game.'
                    '${windows ? ' The upload cap and the marking match programs by name, so with WARP on the whole PC '
                              'they can\'t tell the game\'s traffic apart and leave everything alone.' : ''}',
          children: [
            if (has(GamingHelp.wifi))
              SwitchRow(
                title: 'Keep the Wi-Fi awake',
                subtitle: mac
                    ? 'Turns AirDrop\'s radio link off, which otherwise pulls the Wi-Fi off its channel many times a '
                          'minute and makes ping jump. AirDrop, AirPlay to a TV and Sidecar stop until the game closes.'
                    : android
                    ? 'Stops the Wi-Fi from napping between packets, so ping stays even.'
                    : 'Stops the Wi-Fi card from napping between packets, so ping stays even. Uses a little more battery.',
                value: g.wifi,
                onChanged: g.enabled ? (v) => set((s) => s.wifi = v) : null,
              ),
            if (has(GamingHelp.capUpload))
              SwitchRow(
                title: 'Cap other programs\' upload',
                subtitle: 'Cloud sync or a stream can\'t fill your upload. Downloads can\'t be capped this way.',
                value: g.capUpload,
                onChanged: g.enabled ? (v) => set((s) => s.capUpload = v) : null,
              ),
            if (has(GamingHelp.capUpload) && g.capUpload)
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
            if (has(GamingHelp.priority))
              SwitchRow(
                title: 'Game first for the processor',
                subtitle: !windows
                    ? 'Browsers, cloud sync, indexing and torrents step back until the game closes. The game itself is '
                          'left alone.'
                    : 'Windows starts the game at high priority, and browsers, cloud sync and torrents drop below '
                          'normal until it closes. A game that is already running gets it next time.',
                value: g.priority,
                onChanged: g.enabled ? (v) => set((s) => s.priority = v) : null,
              ),
            if (has(GamingHelp.power))
              SwitchRow(
                title: 'Full performance, on battery too',
                subtitle: mac
                    ? 'Turns Low Power Mode off, and High Power Mode on where the Mac has it, until the game closes. '
                          'The battery drains faster.'
                    : !windows
                    ? 'Switches to the performance power profile, and back when the game closes. The battery drains faster.'
                    : 'Switches Windows to a high performance power plan that holds the processor at its full rated '
                          'speed even on battery, and back when the game closes. Nothing is pushed past its limits. '
                          'The battery drains faster.',
                value: g.power,
                onChanged: g.enabled ? (v) => set((s) => s.power = v) : null,
              ),
            if (has(GamingHelp.mark))
              SwitchRow(
                title: 'Mark game packets as urgent',
                subtitle: 'Helps only on networks that honour the mark; most, campus ones included, ignore it.',
                value: g.mark,
                onChanged: g.enabled ? (v) => set((s) => s.mark = v) : null,
              ),
          ],
        ),
        if (!android)
          Section(
            title: 'Games',
            footer: 'OpenAir knows these. Add any other by its program name.',
            children: [
              for (final MapEntry(key: exe, value: name) in gamesHere.entries) Row2(title: name, subtitle: exe),
              for (final exe in g.games)
                Row2(
                  title: exe,
                  trailing: TextButton(onPressed: () => _game(a, exe, false), child: const Text('Remove')),
                ),
              Padding(
                padding: const EdgeInsets.all(12),
                child: Field(
                  value: '',
                  hint: windows ? 'Add a program, like game.exe' : 'Add a program by name',
                  onDone: (v) {
                    final exe = v.trim();
                    if (exe.isEmpty || ours.contains(exe.toLowerCase())) return;
                    _game(a, !windows || exe.toLowerCase().endsWith('.exe') ? exe : '$exe.exe', true);
                  },
                ),
              ),
            ],
          ),
        if (!android)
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
