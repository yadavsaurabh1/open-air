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

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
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
  final _bundles = <String, String>{}; // macOS: program name to its .app
  Set<String> _running = {};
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
          if (!path.contains('.app/Contents/')) continue;
          final name = path.trim().split('/').last;
          names.add(name);
          _bundles[name] = path.substring(0, path.indexOf('.app/Contents/') + 4);
        }
      } else {
        final r = await Process.run('ps', ['-eo', 'comm=']);
        names.addAll('${r.stdout}'.split('\n').map((s) => s.trim()).where((s) => s.isNotEmpty));
      }
    } catch (_) {}
    _running = {...names};
    if (Platform.isMacOS) {
      for (final app in await _installedApps()) {
        final name = _program(app);
        if (names.add(name)) _bundles[name] = app;
      }
    }
    final sorted = names.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return [for (final n in sorted) (n, n)];
  }

  // Every .app in the usual folders, one level of subfolders included (Utilities and the like).
  Future<List<String>> _installedApps() async {
    final found = <String>[];
    final home = Platform.environment['HOME'];
    for (final root in ['/Applications', '/System/Applications', if (home != null) '$home/Applications']) {
      try {
        await for (final e in Directory(root).list()) {
          if (e is! Directory) continue;
          if (e.path.endsWith('.app')) {
            found.add(e.path);
          } else {
            await for (final sub in e.list()) {
              if (sub is Directory && sub.path.endsWith('.app')) found.add(sub.path);
            }
          }
        }
      } catch (_) {}
    }
    return found;
  }

  /// The name the engine matches on: the program file inside the .app, or the file itself.
  String _program(String path) {
    final base = path.split(Platform.pathSeparator).last;
    if (Platform.isWindows) return base.replaceAll(RegExp(r'\.exe$', caseSensitive: false), '');
    if (!path.endsWith('.app')) return base;
    try {
      final inside = Directory('$path/Contents/MacOS').listSync().whereType<File>().toList();
      if (inside.length == 1) return inside.single.path.split('/').last;
      final r = Process.runSync('plutil', ['-extract', 'CFBundleExecutable', 'raw', '$path/Contents/Info.plist']);
      final name = '${r.stdout}'.trim();
      if (r.exitCode == 0 && name.isNotEmpty) return name;
    } catch (_) {}
    return base.substring(0, base.length - 4);
  }

  Future<void> _choose(AppState a) async {
    final f = await openFile(
      initialDirectory: Platform.isMacOS ? '/Applications' : null,
      acceptedTypeGroups: [
        if (Platform.isMacOS)
          const XTypeGroup(label: 'Apps', extensions: ['app'], uniformTypeIdentifiers: ['com.apple.application-bundle'])
        else if (Platform.isWindows)
          const XTypeGroup(label: 'Programs', extensions: ['exe']),
      ],
    );
    if (f == null || !mounted) return;
    final name = _program(f.path);
    if (f.path.endsWith('.app')) _bundles[name] = f.path;
    _set(a, name, true);
    showToast(context, '$name now skips ${widget.warp ? 'WARP' : 'Unblock'}');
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
                  leading: AppIcon(_bundles[name] ?? name, name),
                  title: name,
                  trailing: TextButton(onPressed: () => _set(a, name, false), child: const Text('Remove')),
                ),
              Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Expanded(
                      child: Field(
                        value: '',
                        width: double.infinity,
                        hint: 'Add a program name',
                        onDone: (v) {
                          if (v.trim().isNotEmpty) _set(a, v.trim(), true);
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton(onPressed: () => _choose(a), child: Text(Platform.isMacOS ? 'Choose an app…' : 'Choose a program…')),
                  ],
                ),
              ),
            ],
          ),
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: TextField(
            decoration: InputDecoration(
              hintText: android || Platform.isMacOS ? 'Search apps' : 'Search running programs',
              prefixIcon: const Icon(Icons.search, size: 20),
              isDense: true,
            ),
            onChanged: (v) => setState(() => _search = v),
          ),
        ),
        Section(
          title: android || Platform.isMacOS ? 'Apps' : 'Running now',
          children: [
            if (_apps == null)
              const Padding(padding: EdgeInsets.all(16), child: Text('Loading…'))
            else
              for (final (id, name) in apps)
                if (android)
                  CheckboxListTile(
                    dense: true,
                    secondary: AppIcon(id, name, size: 36),
                    title: Text(name),
                    subtitle: Text(id, style: TextStyle(fontSize: 11.5, color: p.muted)),
                    value: excluded.contains(id),
                    onChanged: (v) => _set(a, id, v == true),
                  )
                else if (!excluded.contains(id))
                  Row2(
                    leading: AppIcon(_bundles[id] ?? id, name),
                    title: name,
                    subtitle: Platform.isMacOS && _running.contains(id) ? 'Running' : null,
                    trailing: TextButton(onPressed: () => _set(a, id, true), child: const Text('Exclude')),
                  ),
          ],
        ),
      ],
    );
  }
}

/// An app's own icon where the system can give one (Android, macOS), or its first letter.
class AppIcon extends StatelessWidget {
  final String id, name;
  final double size;
  const AppIcon(this.id, this.name, {super.key, this.size = 26});

  static final _cache = <String, Future<Uint8List?>>{};
  static const _mac = MethodChannel('openair/mac');

  static Future<Uint8List?> _load(String id) async {
    try {
      if (Platform.isAndroid) return await AndroidHost.channel.invokeMethod<Uint8List>('appIcon', id);
      if (Platform.isMacOS) return await _mac.invokeMethod<Uint8List>('icon', id);
    } catch (_) {}
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final letter = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: p.muted.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(size * 0.26)),
      child: Text(
        name.isEmpty ? '?' : name[0].toUpperCase(),
        style: TextStyle(fontSize: size * 0.48, fontWeight: FontWeight.w600, color: p.muted),
      ),
    );
    return FutureBuilder<Uint8List?>(
      future: _cache[id] ??= _load(id),
      builder: (_, s) => s.data == null
          ? letter
          : Image.memory(s.data!, width: size, height: size, gaplessPlayback: true, filterQuality: FilterQuality.medium),
    );
  }
}
