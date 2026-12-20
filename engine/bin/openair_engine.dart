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
///                                                   (--user, Linux: the account that may use it;
///                                                   Windows: its SID, and --old-data DIR to move
///                                                   settings from an earlier setup)
/// openair-engine uninstall                          as root: remove it (and restore the network)
/// openair-engine restore --data DIR [--only dns]    put back system proxy/DNS after a crash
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
      // a slip in background work gets logged; it must not take the network settings down with it
      runZonedGuarded(
        () async {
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
        },
        (e, st) {
          Log.add('engine', 'unexpected error: $e');
          stderr.writeln('$e\n$st');
        },
      );
    case 'relay':
      // for tools/test_relay.py: the WARP backup's proxy by itself, between two SOCKS proxies
      (String, int)? at(String? v) => v == null ? null : (v.split(':').first, int.parse(v.split(':').last));
      await Relay(
        port: int.parse(opt('listen-port')!),
        warp: at(opt('fallback')),
        direct: at(opt('upstream')),
        memoFile: opt('memo'),
        stall: Duration(seconds: int.tryParse(opt('stall') ?? '') ?? 10),
      ).start();
    case 'install':
      if (Platform.isWindows) {
        await _installWindows(opt('from')!, opt('user')!, opt('old-data'));
      } else {
        Platform.isLinux ? await _installLinux(opt('from')!, opt('user')!) : await _install(opt('from')!);
      }
    case 'uninstall':
      if (Platform.isWindows) {
        await _uninstallWindows(opt('old-data'));
      } else {
        Platform.isLinux ? await _uninstallLinux() : await _uninstall();
      }
    case 'version':
      stdout.writeln(engineVersion);
    case 'restore':
      final net = SystemNet.forPlatform(opt('data')!);
      net is WindowsNet && opt('only') == 'dns' ? await net.restoreDns() : await net.restore();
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
  if (Platform.isWindows) {
    sweepOld(bin);
    // helpers of an engine that died keep running on Windows, on the ports this one needs
    await Process.run('powershell', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      "Get-Process ${_winHelpers.skip(1).join(',')} -ErrorAction SilentlyContinue | "
          "? { \$_.Path -like '${bin.replaceAll("'", "''")}\\*' } | Stop-Process -Force",
    ]);
  }
  // --no-system: run everything but leave system settings alone (apps-only use, or testing)
  final system = noSystem ? NoSystemNet() : SystemNet.forPlatform(data, user: user);
  try {
    await system.restore(); // whatever a crashed run left behind
  } catch (_) {}
  final engine = Engine(
    dataDir: data,
    binDir: bin,
    system: system,
    selfUpdate:
        !noSystem &&
        (Platform.isWindows
            ? bin.toLowerCase() == '${windowsServiceDir()}\\bin'.toLowerCase()
            : runningAsRoot() && (bin == '$_root/bin' || bin == _linuxBin)),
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
  try {
    await engine.apply();
  } catch (e) {
    Log.add('engine', 'could not apply the settings: $e');
  }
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

// ---------------------------------------------------------------- Windows background service
// The engine runs with administrator rights from a scheduled task, so it runs from its own folder
// under Program Files, which only administrators can change. Its settings sit beside it.

const _winTask = 'OpenAir Engine';
const _winBootTask = 'OpenAir DNS restore';
const _winHelpers = ['openair-engine', 'openair-divert', 'xray', 'usque', 'ciadpi'];

String _xml(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

/// schtasks reads task files as UTF-16 with a byte order mark.
Future<void> _winCreateTask(String name, String xml, String work) async {
  final f = File('$work\\task.xml');
  f.writeAsBytesSync([
    0xFF,
    0xFE,
    for (final c in xml.codeUnits) ...[c & 0xFF, c >> 8],
  ]);
  try {
    await _must('schtasks', ['/Create', '/TN', name, '/XML', f.path, '/F']);
  } finally {
    f.deleteSync();
  }
}

/// End the service and anything it started, and put the network settings back.
Future<void> _winStop(String data, String? oldData) async {
  await Process.run('schtasks', ['/End', '/TN', _winTask]);
  await Process.run('powershell', [
    '-NoProfile',
    '-NonInteractive',
    '-Command',
    'Get-Process ${_winHelpers.join(',')} -ErrorAction SilentlyContinue | ? Id -ne $pid | Stop-Process -Force',
  ]);
  await Future.delayed(const Duration(seconds: 1));
  for (final d in [data, ?oldData]) {
    if (!Directory(d).existsSync()) continue;
    try {
      await WindowsNet(d).restore();
    } catch (_) {}
  }
}

Future<void> _installWindows(String from, String user, String? oldData) async {
  if (!RegExp(r'^S-1-[0-9-]+$').hasMatch(user)) throw ArgumentError('bad user: $user');
  final root = windowsServiceDir(), bin = '$root\\bin', data = '$root\\data';
  await _winStop(data, oldData);

  Directory(bin).createSync(recursive: true);
  sweepOld(bin);
  for (final f in Directory(from).listSync().whereType<File>()) {
    swapIn(f.path, '$bin\\${f.uri.pathSegments.last}');
  }

  Directory(data).createSync(recursive: true);
  if (oldData != null && !File('$data\\settings.json').existsSync()) {
    for (final name in [
      'settings.json',
      'warp-account.json',
      'warp-account-2.json',
      'warp-last.json',
      'warp-masque.json',
      'warp-last-masque.json',
    ]) {
      final f = File('$oldData\\$name');
      if (f.existsSync()) f.copySync('$data\\$name');
    }
  }
  final token = _newToken('$data\\token');
  // administrators and the system only; the user may read the token and nothing else. An account
  // that isn't an administrator gets an engine without those rights, which has to write here itself.
  final admin = await Process.run('powershell', [
    '-NoProfile',
    '-NonInteractive',
    '-Command',
    "if ((Get-LocalGroupMember -SID S-1-5-32-544 -ErrorAction Stop).SID.Value -contains '$user') { 'yes' } else { 'no' }",
  ]);
  await _must('icacls', [
    data,
    '/inheritance:r',
    '/grant:r',
    '*S-1-5-32-544:(OI)(CI)F',
    '*S-1-5-18:(OI)(CI)F',
    if ('${admin.stdout}'.trim() == 'no') '*$user:(OI)(CI)M',
  ]);
  await _must('icacls', [token.path, '/grant', '*$user:R']);

  // conhost --headless keeps the engine's console window from showing. Tasks run below normal
  // priority unless told otherwise, which would slow every packet openair-divert handles.
  final args = _xml(
    '--headless "$bin\\openair-engine.exe" serve --data "$data" --bin "$bin" '
    '--port $defaultApiPort --token-file "${token.path}"',
  );
  await _winCreateTask(_winTask, '''<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>Keeps OpenAir's Unblock and WARP running.</Description></RegistrationInfo>
  <Triggers><LogonTrigger><Enabled>true</Enabled><UserId>$user</UserId></LogonTrigger></Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>$user</UserId>
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>HighestAvailable</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
    <Priority>4</Priority>
    <Hidden>true</Hidden>
    <RestartOnFailure><Interval>PT1M</Interval><Count>30</Count></RestartOnFailure>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>%SystemRoot%\\System32\\conhost.exe</Command>
      <Arguments>$args</Arguments>
    </Exec>
  </Actions>
</Task>
''', data);
  // DNS is set for the whole PC. If it was switched off without warning, put DNS back at boot, so
  // another account isn't left without it until this one logs in.
  await _winCreateTask(_winBootTask, '''<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>Puts DNS back if OpenAir was stopped without warning.</Description></RegistrationInfo>
  <Triggers><BootTrigger><Enabled>true</Enabled></BootTrigger></Triggers>
  <Principals>
    <Principal id="Author"><UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel></Principal>
  </Principals>
  <Settings>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <ExecutionTimeLimit>PT2M</ExecutionTimeLimit>
    <Hidden>true</Hidden>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>${_xml('$bin\\openair-engine.exe')}</Command>
      <Arguments>${_xml('restore --data "$data" --only dns')}</Arguments>
    </Exec>
  </Actions>
</Task>
''', data);
  await _must('schtasks', ['/Run', '/TN', _winTask]);
  stdout.writeln('installed');
}

Future<void> _uninstallWindows(String? oldData) async {
  final root = windowsServiceDir();
  await _winStop('$root\\data', oldData);
  final gaming = Gaming('$root\\data');
  await gaming.cleanUp();
  await gaming.sync(GamingSettings());
  for (final t in [_winTask, _winBootTask]) {
    await Process.run('schtasks', ['/Delete', '/TN', t, '/F']);
  }
  // a helper that was just ended can hold its file for a moment
  for (var i = 0; i < 10 && Directory(root).existsSync(); i++) {
    try {
      Directory(root).deleteSync(recursive: true);
    } catch (_) {
      await Future.delayed(const Duration(milliseconds: 500));
    }
  }
  stdout.writeln('uninstalled');
}
