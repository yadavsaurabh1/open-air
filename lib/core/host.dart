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
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:openair_engine/openair_engine.dart';
import 'package:path_provider/path_provider.dart';

import 'android_net.dart';
import 'client.dart';
import 'updates.dart';

/// Starts or finds the engine and hands back a client for it.
abstract class EngineHost {
  /// Ready to use, or null when [setUp] has to run first (macOS: the background service).
  Future<EngineClient?> connect();
  Future<void> setUp() async {}
  Future<void> remove() async {}
  Future<void> stop() async {}
  bool get runsInBackground;
  String get setUpLabel => '';

  /// Tells the loader what is going on while [connect] takes long.
  void Function(String line)? onStatus;

  static EngineHost forPlatform() {
    final dev = Platform.environment['OPENAIR_ENGINE'];
    if (dev != null) return _ExistingHost(Uri.parse(dev), Platform.environment['OPENAIR_TOKEN'] ?? '');
    if (Platform.isMacOS) return MacHost();
    if (Platform.isWindows) return WindowsHost();
    if (Platform.isAndroid) return AndroidHost();
    return LinuxHost();
  }
}

String _token() {
  final r = Random.secure();
  return List.generate(32, (_) => r.nextInt(16).toRadixString(16)).join();
}

Uri _local(int port) => Uri.parse('http://127.0.0.1:$port/');

class _ExistingHost extends EngineHost {
  final Uri base;
  final String token;
  _ExistingHost(this.base, this.token);

  @override
  bool get runsInBackground => true;

  @override
  Future<EngineClient?> connect() async => EngineClient(base, token);
}

/// macOS: the engine runs as a root LaunchDaemon (it needs port 53 and networksetup), so it
/// keeps working when the app is closed. Installed once with an admin password prompt.
class MacHost extends EngineHost {
  static const _root = '/Library/Application Support/OpenAir';

  @override
  bool get runsInBackground => true;

  @override
  String get setUpLabel => 'Install the background service';

  String get _bundled => '${File(Platform.resolvedExecutable).parent.parent.path}/Resources/bin';

  @override
  Future<EngineClient?> connect() => _service('$_root/token', this);

  Future<void> _asAdmin(String shell) async {
    final escaped = shell.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
    final r = await Process.run('osascript', [
      '-e',
      'do shell script "$escaped" with prompt "OpenAir needs to install its background service." with administrator privileges',
    ]);
    if (r.exitCode != 0) {
      final err = '${r.stderr}'.trim();
      throw EngineError(err.contains('-128') ? 'Cancelled' : err);
    }
  }

  String _q(String s) => "'${s.replaceAll("'", r"'\''")}'";

  @override
  Future<void> setUp() => _asAdmin('${_q('$_bundled/openair-engine')} install --from ${_q(_bundled)}');

  @override
  Future<void> remove() => _asAdmin('${_q('$_root/bin/openair-engine')} uninstall');
}

/// The root service's engine, or null when it isn't installed, isn't running or is from another
/// version it can't replace by itself.
Future<EngineClient?> _service(String tokenPath, EngineHost host) async {
  final String token;
  try {
    token = File(tokenPath).readAsStringSync().trim();
  } catch (_) {
    return null;
  }
  final client = EngineClient(_local(defaultApiPort), token);
  for (var i = 0; i < 20; i++) {
    try {
      final s = await client.get('/state');
      if (s['version'] == engineVersion) return client;
      if (s['selfUpdate'] == true && appVersion.isNotEmpty && await _updateService(client, host)) return client;
      break;
    } catch (_) {
      await Future.delayed(const Duration(milliseconds: 300));
    }
  }
  client.close();
  return null;
}

// OpenAir was updated: the service swaps in the engine from this app's release, after checking its
// signature, and restarts. No password, unlike installing it again.
Future<bool> _updateService(EngineClient client, EngineHost host) async {
  host.onStatus?.call('Updating the background service…');
  try {
    await client.post('/update/engine', {'version': appVersion}, const Duration(minutes: 3));
  } catch (_) {
    return false;
  }
  final until = DateTime.now().add(const Duration(seconds: 60));
  while (DateTime.now().isBefore(until)) {
    await Future.delayed(const Duration(milliseconds: 500));
    try {
      if ((await client.get('/state'))['version'] == engineVersion) return true;
    } catch (_) {}
  }
  return false;
}

/// Windows: the engine runs elevated (the system-wide WARP tunnel and DNS need it) from a scheduled
/// task that starts at logon with highest privileges. Registering the task asks for admin once; after
/// that the app starts it without a prompt, and it keeps running when the window is closed.
class WindowsHost extends EngineHost {
  static const _task = 'OpenAir Engine';

  @override
  bool get runsInBackground => true;

  @override
  String get setUpLabel => 'Set up the background service';

  String get _bin => '${File(Platform.resolvedExecutable).parent.path}\\bin';
  Future<String> _data() async => '${(await getApplicationSupportDirectory()).path}\\engine';

  @override
  Future<EngineClient?> connect() async {
    final tokenFile = File('${await _data()}\\token');
    if (!tokenFile.existsSync()) return null;
    final client = EngineClient(_local(defaultApiPort), tokenFile.readAsStringSync().trim());
    if (await client.alive()) {
      final s = await client.get('/state');
      if (s['version'] == engineVersion) return client;
      try {
        await client.post('/quit');
      } catch (_) {}
      await Future.delayed(const Duration(seconds: 2));
    }
    // A task left by a copy of OpenAir installed elsewhere would start that copy's engine: set up again instead.
    final task = await Process.run('schtasks', ['/Query', '/TN', _task, '/XML']);
    if (task.exitCode != 0 || !'${task.stdout}'.contains('$_bin\\openair-engine.exe')) {
      client.close();
      return null;
    }
    final run = await Process.run('schtasks', ['/Run', '/TN', _task]);
    if (run.exitCode != 0) {
      client.close();
      return null;
    }
    // each failed connect to a closed port takes about 2 s on Windows, so count time rather than tries
    final until = DateTime.now().add(const Duration(seconds: 20));
    while (DateTime.now().isBefore(until)) {
      await Future.delayed(const Duration(milliseconds: 300));
      if (await client.alive()) return client;
    }
    client.close();
    throw EngineError('The background service did not start: ${await _whyNotRunning()}');
  }

  Future<String> _whyNotRunning() async {
    final failed = File('${await _data()}\\engine-error.txt');
    if (failed.existsSync()) return failed.readAsLinesSync().firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
    if (!File('$_bin\\openair-engine.exe').existsSync()) return 'openair-engine.exe is missing from $_bin';
    final q = await Process.run('schtasks', ['/Query', '/TN', _task, '/V', '/FO', 'LIST']);
    final last = RegExp(r'Last Result:\s*(\S+)').firstMatch('${q.stdout}')?.group(1);
    return last == null ? 'no reason given' : 'the task ended with code $last';
  }

  /// Run schtasks as administrator; Windows shows its permission prompt.
  Future<void> _asAdmin(List<String> args) async {
    // Start-Process joins its arguments with bare spaces, so quote each one ourselves.
    final line = args.map((a) => '"$a"').join(' ').replaceAll("'", "''");
    final r = await Process.run('powershell', [
      '-NoProfile',
      '-Command',
      "\$p = Start-Process schtasks -Verb RunAs -WindowStyle Hidden -Wait -PassThru -ArgumentList '$line'; "
          'exit \$p.ExitCode',
    ]);
    if (r.exitCode != 0) {
      final err = '${r.stderr}'.trim();
      if (err.contains('cancel')) throw EngineError('Cancelled');
      throw EngineError(err.isEmpty ? 'Setup failed (schtasks exit code ${r.exitCode})' : 'Setup failed ($err)');
    }
  }

  /// The account's SID: unlike DOMAIN\name it can't come out wrong (Microsoft accounts, SSH, renamed PCs).
  Future<String> _userId() async {
    final r = await Process.run('whoami', ['/user', '/fo', 'csv', '/nh']);
    final sid = '${r.stdout}'.split(',').last.replaceAll('"', '').trim();
    if (r.exitCode == 0 && sid.startsWith('S-1-')) return sid;
    return '${Platform.environment['USERDOMAIN']}\\${Platform.environment['USERNAME']}';
  }

  String _xml(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

  @override
  Future<void> setUp() async {
    final data = await _data();
    await Directory(data).create(recursive: true);
    final tokenFile = File('$data\\token');
    if (!tokenFile.existsSync()) tokenFile.writeAsStringSync(_token());
    final user = _xml(await _userId());
    // conhost --headless keeps the engine's console window from showing.
    final args = _xml(
      '--headless "$_bin\\openair-engine.exe" serve --data "$data" --bin "$_bin" '
      '--port $defaultApiPort --token-file "${tokenFile.path}"',
    );
    final task =
        '''<?xml version="1.0" encoding="UTF-16"?>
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
    <Hidden>true</Hidden>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>%SystemRoot%\\System32\\conhost.exe</Command>
      <Arguments>$args</Arguments>
    </Exec>
  </Actions>
</Task>
''';
    // schtasks reads task files as UTF-16 with a byte order mark.
    final xml = File('$data\\engine-task.xml');
    xml.writeAsBytesSync([
      0xFF,
      0xFE,
      for (final c in task.codeUnits) ...[c & 0xFF, c >> 8],
    ]);
    await _asAdmin(['/Create', '/TN', _task, '/XML', xml.path, '/F']);
  }

  @override
  Future<void> remove() async {
    final tokenFile = File('${await _data()}\\token');
    if (tokenFile.existsSync()) {
      final client = EngineClient(_local(defaultApiPort), tokenFile.readAsStringSync().trim());
      try {
        await client.post('/restore');
        await client.post('/quit');
      } catch (_) {}
      client.close();
    }
    await _asAdmin(['/Delete', '/TN', _task, '/F']);
  }
}

/// Linux: the engine runs as a root systemd service, as on macOS: DNS, openair-divert and WARP's
/// tunnel need root. Installing it asks for the password once, through polkit.
class LinuxHost extends EngineHost {
  @override
  bool get runsInBackground => true;

  @override
  String get setUpLabel => 'Install the background service';

  @override
  Future<EngineClient?> connect() => _service('/var/lib/openair/token', this);

  Future<void> _asRoot(List<String> args) async {
    final r = await Process.run('pkexec', args);
    // 126: the prompt was dismissed or turned down, 127: the password was wrong
    if (r.exitCode == 126 || r.exitCode == 127) throw EngineError('Cancelled');
    if (r.exitCode != 0) {
      final err = '${r.stderr}'.trim().split('\n').last;
      throw EngineError(err.isEmpty ? 'Setup failed (exit code ${r.exitCode})' : err);
    }
  }

  @override
  Future<void> setUp() async {
    var from = '${File(Platform.resolvedExecutable).parent.path}/bin';
    Directory? staged;
    // root can't read inside a running AppImage, so hand the installer a copy
    if (Platform.environment['APPIMAGE'] != null) {
      staged = Directory('${(await getApplicationSupportDirectory()).path}/setup');
      if (staged.existsSync()) staged.deleteSync(recursive: true);
      staged.createSync(recursive: true);
      for (final f in Directory(from).listSync().whereType<File>()) {
        f.copySync('${staged.path}/${f.uri.pathSegments.last}');
      }
      await Process.run('chmod', ['-R', '755', staged.path]);
      from = staged.path;
    }
    final user = '${(await Process.run('id', ['-un'])).stdout}'.trim();
    try {
      await _asRoot(['$from/openair-engine', 'install', '--from', from, '--user', user]);
    } finally {
      if (staged != null && staged.existsSync()) staged.deleteSync(recursive: true);
    }
  }

  @override
  Future<void> remove() => _asRoot(['/opt/openair/bin/openair-engine', 'uninstall']);
}

Future<int> _freePort(int preferred) async {
  for (final p in [preferred, 0]) {
    try {
      final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, p);
      final port = s.port;
      await s.close();
      return port;
    } catch (_) {}
  }
  return preferred;
}

/// Android: the engine runs in a background isolate of this process; the VPN service keeps the
/// process alive, and its traffic goes to the engine's proxies.
class AndroidHost extends EngineHost {
  static const channel = MethodChannel('openair/android');

  @override
  bool get runsInBackground => true;

  @override
  Future<EngineClient?> connect() async {
    final info = Map<String, dynamic>.from(await channel.invokeMethod('paths'));
    final token = _token();
    final port = await _freePort(defaultApiPort);
    final ready = ReceivePort();
    await Isolate.spawn(androidEngineMain, [
      info['files'] as String,
      info['lib'] as String,
      port,
      token,
      RootIsolateToken.instance!,
      ready.sendPort,
    ]);
    await ready.first;
    return EngineClient(_local(port), token);
  }
}

Future<void> androidEngineMain(List<Object> args) async {
  final [data as String, lib as String, port as int, token as String, root as RootIsolateToken, ready as SendPort] =
      args;
  BackgroundIsolateBinaryMessenger.ensureInitialized(root);
  final engine = Engine(
    dataDir: '$data/engine',
    binDir: lib,
    system: AndroidNet(AndroidHost.channel),
    exeFor: (name) => '$lib/lib$name.so',
    checkUpdates: !fromPlay,
  );
  final api = Api(engine, token: token, port: port);
  await api.start();
  ready.send(true);
  await engine.apply();
}
