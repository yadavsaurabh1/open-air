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

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:openair_engine/openair_engine.dart';

/// openair-engine serve   --data DIR --bin DIR [--port N] (--token T | --token-file F)
/// openair-engine install --from DIR      macOS, as root: install the background service
/// openair-engine uninstall               macOS, as root: remove it (and restore the network)
/// openair-engine restore --data DIR      put back system proxy/DNS after a crash
Future<void> main(List<String> argv) async {
  final cmd = argv.isEmpty ? 'help' : argv.first;
  String? opt(String name) {
    final i = argv.indexOf('--$name');
    return i >= 0 && i + 1 < argv.length ? argv[i + 1] : null;
  }

  switch (cmd) {
    case 'serve':
      // When the engine runs unseen (Windows scheduled task), the app reads why it died from here.
      final failed = File('${opt('data')}${Platform.pathSeparator}engine-error.txt');
      if (failed.existsSync()) failed.deleteSync();
      try {
        await _serve(
          opt('data')!,
          opt('bin')!,
          int.tryParse(opt('port') ?? '') ?? defaultApiPort,
          opt('token') ?? File(opt('token-file')!).readAsStringSync().trim(),
          argv.contains('--verbose'),
          noSystem: argv.contains('--no-system'),
        );
      } catch (e, st) {
        failed.writeAsStringSync('$e\n$st');
        stderr.writeln(e);
        exit(1);
      }
    case 'install':
      await _install(opt('from')!);
    case 'uninstall':
      await _uninstall();
    case 'restore':
      await SystemNet.forPlatform(opt('data')!).restore();
      stdout.writeln('restored');
    default:
      stdout.writeln('usage: openair-engine serve|install|uninstall|restore (see source)');
  }
}

Future<void> _serve(String data, String bin, int port, String token, bool verbose, {bool noSystem = false}) async {
  Log.echo = verbose;
  // --no-system: run everything but leave system settings alone (apps-only use, or testing)
  final system = noSystem ? NoSystemNet() : SystemNet.forPlatform(data);
  try {
    await system.restore(); // whatever a crashed run left behind
  } catch (_) {}
  // an AppImage's files sit on a read-only mount that root can't read, so pkexec couldn't start
  // openair-divert and setcap couldn't mark xray: run the helpers from a copy instead
  if (Platform.environment['APPIMAGE'] != null) bin = _localCopy(bin, '$data/bin');
  final engine = Engine(dataDir: data, binDir: bin, system: system);
  late Api api;
  var quitting = false;
  Future<void> quit() async {
    if (quitting) return;
    quitting = true;
    await engine.shutdown();
    await api.stop();
    exit(0);
  }

  api = Api(engine, token: token, port: port, onQuit: quit);
  await api.start();
  for (final s in [ProcessSignal.sigint, if (!Platform.isWindows) ProcessSignal.sigterm]) {
    s.watch().listen((_) => quit());
  }
  // If the app that started us goes away (desktop child mode), stdin closes: clean up.
  if (Platform.environment['OPENAIR_WATCH_STDIN'] == '1') {
    stdin.listen((_) {}, onDone: quit);
  }
  try {
    await engine.apply();
  } finally {
    engine.ready = true;
  }
}

String _localCopy(String from, String to) {
  Directory(to).createSync(recursive: true);
  for (final f in Directory(from).listSync().whereType<File>()) {
    final name = f.uri.pathSegments.last;
    if (name == 'openair-engine') continue;
    final copy = File('$to/$name');
    final when = f.lastModifiedSync();
    if (copy.existsSync() && copy.lengthSync() == f.lengthSync() && copy.lastModifiedSync() == when) continue;
    try {
      f.copySync(copy.path);
      copy.setLastModifiedSync(when);
      Process.runSync('chmod', ['755', copy.path]);
    } catch (e) {
      Log.add('engine', 'could not copy $name out of the AppImage: $e');
    }
  }
  return to;
}

// ---------------------------------------------------------------- macOS background service

const _root = '/Library/Application Support/OpenAir';
const _plist = '/Library/LaunchDaemons/app.openair.engine.plist';

Future<void> _install(String from) async {
  if (!Platform.isMacOS) throw UnsupportedError('install is for macOS');
  final bin = Directory('$_root/bin')..createSync(recursive: true);
  for (final name in ['openair-engine', 'ciadpi', 'xray']) {
    File('$from/$name').copySync('${bin.path}/$name');
    await Process.run('chmod', ['755', '${bin.path}/$name']);
    await Process.run('xattr', ['-dr', 'com.apple.quarantine', '${bin.path}/$name']);
  }
  final tokenFile = File('$_root/token');
  if (!tokenFile.existsSync()) {
    final r = Random.secure();
    tokenFile.writeAsStringSync(List.generate(32, (_) => r.nextInt(16).toRadixString(16)).join());
  }
  await Process.run('chown', ['root:staff', tokenFile.path]); // the logged-in user can read it
  await Process.run('chmod', ['640', tokenFile.path]);
  File(_plist).writeAsStringSync('''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>app.openair.engine</string>
  <key>ProgramArguments</key><array>
    <string>$_root/bin/openair-engine</string><string>serve</string>
    <string>--data</string><string>$_root</string>
    <string>--bin</string><string>$_root/bin</string>
    <string>--token-file</string><string>$_root/token</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardErrorPath</key><string>/Library/Logs/OpenAir.log</string>
</dict></plist>
''');
  await Process.run('launchctl', ['bootout', 'system', _plist]);
  final r = await Process.run('launchctl', ['bootstrap', 'system', _plist]);
  if (r.exitCode != 0) throw StateError('launchctl: ${r.stderr}');
  stdout.writeln('installed');
}

Future<void> _uninstall() async {
  await Process.run('launchctl', ['bootout', 'system', _plist]);
  try {
    await SystemNet.forPlatform(_root).restore();
  } catch (_) {}
  for (final p in [_plist]) {
    if (File(p).existsSync()) File(p).deleteSync();
  }
  if (Directory(_root).existsSync()) Directory(_root).deleteSync(recursive: true);
  stdout.writeln('uninstalled');
}
