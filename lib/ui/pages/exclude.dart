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

import '../../core/app_state.dart';
import '../../core/host.dart';
import '../theme.dart';
import '../widgets.dart';

/// Apps that go around the tunnel. [warp] picks WARP's list, otherwise Unblock's (Android only).
class ExcludePage extends StatefulWidget {
  final bool warp;
  const ExcludePage({super.key, required this.warp});

  @override
  State<ExcludePage> createState() => _ExcludePageState();
}

class _ExcludePageState extends State<ExcludePage> {
  List<(String id, String name)>? _apps;
  String _search = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final apps = Platform.isAndroid ? await _androidApps() : await _runningPrograms();
    if (mounted) setState(() => _apps = apps);
  }

  Future<List<(String, String)>> _androidApps() async {
    final list = await AndroidHost.channel.invokeListMethod<Map>('apps') ?? [];
    return [for (final m in list) ('${m['id']}', '${m['name']}')];
  }

  /// Names as Xray sees them: the program file name (without .exe on Windows).
  Future<List<(String, String)>> _runningPrograms() async {
    final names = <String>{};
    try {
      if (Platform.isWindows) {
        final r = await Process.run('tasklist', ['/fo', 'csv', '/nh']);
        for (final line in '${r.stdout}'.split('\n')) {
          final m = RegExp(r'^"([^"]+)"').firstMatch(line.trim());
          if (m != null) names.add(m[1]!.replaceAll(RegExp(r'\.exe$', caseSensitive: false), ''));
        }
      } else if (Platform.isMacOS) {
        final r = await Process.run('ps', ['-axo', 'comm=']);
        for (final path in '${r.stdout}'.split('\n')) {
          if (path.contains('.app/Contents/')) names.add(path.trim().split('/').last);
        }
      } else {
        final r = await Process.run('ps', ['-eo', 'comm=']);
        names.addAll('${r.stdout}'.split('\n').map((s) => s.trim()).where((s) => s.isNotEmpty));
      }
    } catch (_) {}
    final sorted = names.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return [for (final n in sorted) (n, n)];
  }

  List<String> _list(AppState a) => widget.warp ? a.settings.warp.exclude : a.settings.unblock.exclude;

  void _set(AppState a, String id, bool excluded) => a.change((s) {
    final l = widget.warp ? s.warp.exclude : s.unblock.exclude;
    l.remove(id);
    if (excluded) l.add(id);
  });

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final excluded = _list(a);
    final android = Platform.isAndroid;
    final lead = widget.warp
        ? (android
              ? 'These apps skip WARP and use your normal connection. Changes apply when WARP reconnects.'
              : 'These programs skip WARP and use your normal connection. Use the program name, and add its '
                    'helpers too (for example Discord and Discord Helper).')
        : 'These apps skip Unblock and use your normal connection.';
    final q = _search.toLowerCase();
    final apps = (_apps ?? []).where((e) => q.isEmpty || e.$2.toLowerCase().contains(q) || e.$1.contains(q));

    return PageBody(
      title: 'Excluded apps',
      lead: lead,
      children: [
        if (android)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 22),
            child: Text(
              widget.warp
                  ? 'Android runs one VPN at a time. While WARP is on it carries the VPN, so this list applies; '
                        'Unblock\'s list applies when only Unblock is on.'
                  : 'Android runs one VPN at a time. This list applies while only Unblock is on; when WARP is on, '
                        'WARP\'s list applies.',
              style: TextStyle(color: p.muted, fontSize: 12.5),
            ),
          ),
        if (!android)
          Section(
            title: 'Excluded',
            footer: excluded.isEmpty ? 'Nothing is excluded.' : null,
            children: [
              for (final name in excluded)
                Row2(
                  title: name,
                  trailing: TextButton(onPressed: () => _set(a, name, false), child: const Text('Remove')),
                ),
              Padding(
                padding: const EdgeInsets.all(12),
                child: Field(
                  value: '',
                  hint: 'Add a program name',
                  onDone: (v) {
                    if (v.trim().isNotEmpty) _set(a, v.trim(), true);
                  },
                ),
              ),
            ],
          ),
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: TextField(
            decoration: InputDecoration(
              hintText: android ? 'Search apps' : 'Search running programs',
              prefixIcon: const Icon(Icons.search, size: 20),
              isDense: true,
            ),
            onChanged: (v) => setState(() => _search = v),
          ),
        ),
        Section(
          title: android ? 'Apps' : 'Running now',
          children: [
            if (_apps == null)
              const Padding(padding: EdgeInsets.all(16), child: Text('Loading…'))
            else
              for (final (id, name) in apps)
                if (android)
                  CheckboxListTile(
                    dense: true,
                    title: Text(name),
                    subtitle: Text(id, style: TextStyle(fontSize: 11.5, color: p.muted)),
                    value: excluded.contains(id),
                    onChanged: (v) => _set(a, id, v == true),
                  )
                else if (!excluded.contains(id))
                  Row2(
                    title: name,
                    trailing: TextButton(onPressed: () => _set(a, id, true), child: const Text('Exclude')),
                  ),
          ],
        ),
      ],
    );
  }
}
