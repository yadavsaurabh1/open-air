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

/// openair-engine serve   --data DIR --bin DIR [--port N] (--token T | --token-file F) [--user NAME]
/// openair-engine install --from DIR [--user NAME]   as root: install the background service
///                                                   (--user, Linux: the account that may use it)
/// openair-engine uninstall                          as root: remove it (and restore the network)
/// openair-engine restore --data DIR      put back system proxy/DNS after a crash
/// openair-engine version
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
          user: opt('user'),
        );
      } catch (e, st) {
        failed.writeAsStringSync('$e\n$st');
        stderr.writeln(e);
        exit(1);
      }
    case 'install':
      Platform.isLinux ? await _installLinux(opt('from')!, opt('user')!) : await _install(opt('from')!);
    case 'uninstall':
      Platform.isLinux ? await _uninstallLinux() : await _uninstall();
    case 'version':
      stdout.writeln(engineVersion);
    case 'restore':
      await SystemNet.forPlatform(opt('data')!).restore();
      stdout.writeln('restored');
    default:
      stdout.writeln('usage: openair-engine serve|install|uninstall|restore|version (see source)');
  }
}

Future<void> _serve(
  String data,
  String bin,
  int port,
  String token,
  bool verbose, {
  bool noSystem = false,
  String? user,
}) async {
  Log.echo = verbose;
  // --no-system: run everything but leave system settings alone (apps-only use, or testing)
  final system = noSystem ? NoSystemNet() : SystemNet.forPlatform(data, user: user);
  try {
    await system.restore(); // whatever a crashed run left behind
  } catch (_) {}
  final engine = Engine(
    dataDir: data,
    binDir: bin,
    system: system,
    selfUpdate: !noSystem && runningAsRoot() && (bin == '$_root/bin' || bin == _linuxBin),
  );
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
  await engine.apply();
}

// ---------------------------------------------------------------- macOS background service

const _root = '/Library/Application Support/OpenAir';
const _plist = '/Library/LaunchDaemons/app.openair.engine.plist';

Future<void> _install(String from) async {
  if (!Platform.isMacOS) throw UnsupportedError('install is for macOS');
  final bin = Directory('$_root/bin')..createSync(recursive: true);
  for (final f in Directory(from).listSync().whereType<File>()) {
    final name = f.uri.pathSegments.last;
    // a new file renamed over the old one: writing into a running program's file can crash it
    final tmp = '${bin.path}/.$name.new';
    f.copySync(tmp);
    await Process.run('chown', ['root:wheel', tmp]);
    await Process.run('chmod', ['755', tmp]);
    await Process.run('xattr', ['-d', 'com.apple.quarantine', tmp]);
    File(tmp).renameSync('${bin.path}/$name');
  }
  final tokenFile = _newToken('$_root/token');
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

File _newToken(String path) {
  final f = File(path);
  if (!f.existsSync()) {
    final r = Random.secure();
    f.writeAsStringSync(List.generate(32, (_) => r.nextInt(16).toRadixString(16)).join());
  }
  return f;
}

// ---------------------------------------------------------------- Linux background service
// A systemd service, like tailscaled or warp-svc: DNS, openair-divert and WARP's tunnel need root,
// so the engine runs as root from root-owned files and the app talks to it over its local API.

const _linuxBin = '/opt/openair/bin';
const _linuxData = '/var/lib/openair';
const _unit = '/etc/systemd/system/openair-engine.service';

Future<String> _must(String exe, List<String> args) async {
  final r = await Process.run(exe, args);
  if (r.exitCode != 0) throw StateError('$exe ${args.join(' ')}: ${'${r.stderr}'.trim()}');
  return '${r.stdout}'.trim();
}

Future<void> _installLinux(String from, String user) async {
  if (!Directory('/run/systemd/system').existsSync()) throw StateError('the background service needs systemd');
  if (!RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_.-]*$').hasMatch(user)) throw ArgumentError('bad user name: $user');
  final home = (await _must('getent', ['passwd', user])).split(':')[5];
  await Process.run('systemctl', ['stop', 'openair-engine']);

  final bin = Directory(_linuxBin)..createSync(recursive: true);
  for (final f in Directory(from).listSync().whereType<File>()) {
    final name = f.uri.pathSegments.last;
    final tmp = '${bin.path}/.$name.new';
    f.copySync(tmp);
    await _must('chown', ['root:root', tmp]);
    await _must('chmod', ['755', tmp]);
    File(tmp).renameSync('${bin.path}/$name');
  }

  // the user may pass through the data folder to read the token, but not list or read the rest
  Directory(_linuxData).createSync(recursive: true);
  await _must('chmod', ['711', _linuxData]);
  final old = Directory('$home/.local/share/app.openair.openair/engine');
  if (!File('$_linuxData/settings.json').existsSync() && old.existsSync()) {
    for (final name in ['settings.json', 'warp-account.json', 'warp-account-2.json', 'warp-last.json']) {
      final f = File('${old.path}/$name');
      if (!f.existsSync()) continue;
      f.copySync('$_linuxData/$name');
      await _must('chmod', ['600', '$_linuxData/$name']);
    }
  }
  final tokenFile = _newToken('$_linuxData/token');
  await _must('chown', ['$user:root', tokenFile.path]);
  await _must('chmod', ['600', tokenFile.path]);

  File(_unit).writeAsStringSync('''[Unit]
Description=OpenAir engine (Unblock, DNS and WARP)
Wants=network-online.target
After=network-online.target

[Service]
ExecStart=$_linuxBin/openair-engine serve --data $_linuxData --bin $_linuxBin --token-file $_linuxData/token --user $user
Restart=always
RestartSec=2
UMask=0077

[Install]
WantedBy=multi-user.target
''');
  await _must('systemctl', ['daemon-reload']);
  await _must('systemctl', ['enable', '--now', 'openair-engine']);
  stdout.writeln('installed');
}

Future<void> _uninstallLinux() async {
  await Process.run('systemctl', ['disable', '--now', 'openair-engine']);
  try {
    await SystemNet.forPlatform(_linuxData).restore();
  } catch (_) {}
  if (File(_unit).existsSync()) File(_unit).deleteSync();
  await Process.run('systemctl', ['daemon-reload']);
  for (final d in ['/opt/openair', _linuxData]) {
    if (Directory(d).existsSync()) Directory(d).deleteSync(recursive: true);
  }
  stdout.writeln('uninstalled');
}
