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

import 'host.dart';

/// An app or program to pick from a list.
class PickApp {
  /// What the engine matches on: the package on Android, the program file elsewhere (no .exe).
  final String id;
  final String name;
  final String? bundle; // macOS: its .app
  final bool running;
  const PickApp(this.id, this.name, {this.bundle, this.running = false});

  /// What its icon is looked up by.
  String get icon => bundle ?? id;

  /// For a rule: on macOS the whole .app, so the helpers inside it follow the same rule.
  String get forRule => bundle == null ? id : '$bundle/';
}

Future<List<PickApp>> pickableApps() async {
  if (Platform.isAndroid) {
    final list = await AndroidHost.channel.invokeListMethod<Map>('apps') ?? [];
    return [for (final m in list) PickApp('${m['id']}', '${m['name']}')];
  }
  final names = <String>{};
  final bundles = <String, String>{};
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
        final at = path.indexOf('.app/Contents/');
        if (at < 0) continue;
        final name = path.split('/').last.trim();
        names.add(name);
        bundles[name] = path.substring(0, at + 4);
      }
    } else {
      final r = await Process.run('ps', ['-eo', 'comm=']);
      names.addAll('${r.stdout}'.split('\n').map((s) => s.trim()).where((s) => s.isNotEmpty));
    }
  } catch (_) {}
  final running = {...names};
  if (Platform.isMacOS) {
    for (final app in await _installed()) {
      final name = programOf(app);
      if (names.add(name)) bundles[name] = app;
    }
  }
  final sorted = names.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  return [for (final n in sorted) PickApp(n, n, bundle: bundles[n], running: running.contains(n))];
}

// Every .app in the usual folders, one level of subfolders included (Utilities and the like).
Future<List<String>> _installed() async {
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

/// The program file inside a .app, or the file itself.
String programOf(String path) {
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
