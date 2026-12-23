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

  /// Start a background engine that has stopped answering, where nothing else would.
  Future<void> revive() async {}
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
/// task that starts at logon with highest privileges. Setting it up asks for admin once: that copies
/// the engine into its own folder under Program Files, which only administrators can change, so
/// nothing running as the user can swap what the task runs. After that the app starts it without a
/// prompt, and it keeps running when the window is closed.
class WindowsHost extends EngineHost {
  static const _task = 'OpenAir Engine';

  @override
  bool get runsInBackground => true;

  @override
  String get setUpLabel => 'Set up the background service';

  String get _bundled => '${File(Platform.resolvedExecutable).parent.path}\\bin';
  late final String _root = windowsServiceDir();
  String get _bin => '$_root\\bin';
  String get _tokenPath => '$_root\\data\\token';

  /// Where the engine kept its settings before it had its own folder.
  Future<String> _oldData() async => '${(await getApplicationSupportDirectory()).path}\\engine';

  EngineClient? _clientFor(String tokenPath) {
    try {
      return EngineClient(_local(defaultApiPort), File(tokenPath).readAsStringSync().trim());
    } catch (_) {
      return null;
    }
  }

  Future<bool> _gone(EngineClient client, Duration within) async {
    final until = DateTime.now().add(within);
    while (DateTime.now().isBefore(until)) {
      if (!await client.alive()) return true;
      await Future.delayed(const Duration(milliseconds: 300));
    }
    return false;
  }

  Future<bool> _startTask() async => (await Process.run('schtasks', ['/Run', '/TN', _task])).exitCode == 0;

  @override
  Future<EngineClient?> connect() async {
    final client = _clientFor(_tokenPath);
    if (client == null) return null;
    // A task left by an earlier setup runs the engine from the app's own folder: set up again instead.
    final task = await Process.run('schtasks', ['/Query', '/TN', _task, '/XML']);
    if (task.exitCode != 0 || !'${task.stdout}'.toLowerCase().contains('$_bin\\openair-engine.exe'.toLowerCase())) {
      client.close();
      return null;
    }
    if (await client.alive()) {
      final s = await client.get('/state');
      if (s['version'] == engineVersion) return client;
      // OpenAir was updated: the service takes the engine from this copy, after checking every file
      // against the release's signed list, and stops. No prompt, unlike setting it up again.
      onStatus?.call('Updating the background service…');
      try {
        if (s['selfUpdate'] != true || appVersion.isEmpty) throw EngineError('needs setting up again');
        await client.post('/update/engine', {'version': appVersion, 'from': _bundled}, const Duration(minutes: 3));
      } catch (_) {
        client.close();
        return null;
      }
      await _gone(client, const Duration(seconds: 30));
    }
    if (!await _startTask()) {
      client.close();
      return null;
    }
    // each failed connect to a closed port takes about 2 s on Windows, so count time rather than tries
    final until = DateTime.now().add(const Duration(seconds: 20));
    while (DateTime.now().isBefore(until)) {
      await Future.delayed(const Duration(milliseconds: 300));
      try {
        if ((await client.get('/state'))['version'] == engineVersion) return client;
        client.close();
        return null;
      } catch (_) {}
    }
    client.close();
    throw EngineError('The background service did not start: ${await _whyNotRunning()}');
  }

  /// The engine stopped answering: start its task again. Does nothing while it is running.
  @override
  Future<void> revive() async {
    await _startTask();
  }

  Future<String> _whyNotRunning() async {
    final failed = File('$_root\\data\\engine-error.txt');
    try {
      if (failed.existsSync()) return failed.readAsLinesSync().firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
    } catch (_) {}
    if (!File('$_bin\\openair-engine.exe').existsSync()) return 'openair-engine.exe is missing from $_bin';
    final q = await Process.run('schtasks', ['/Query', '/TN', _task, '/V', '/FO', 'LIST']);
    final last = RegExp(r'Last Result:\s*(\S+)').firstMatch('${q.stdout}')?.group(1);
    return last == null ? 'no reason given' : 'the task ended with code $last';
  }

  /// Run this copy's engine as administrator; Windows shows its permission prompt.
  Future<void> _asAdmin(List<String> args) async {
    // Start-Process joins its arguments with bare spaces, so quote each one ourselves.
    final line = args.map((a) => '"$a"').join(' ').replaceAll("'", "''");
    final exe = '$_bundled\\openair-engine.exe'.replaceAll("'", "''");
    final r = await Process.run('powershell', [
      '-NoProfile',
      '-Command',
      "\$p = Start-Process '$exe' -Verb RunAs -WindowStyle Hidden -Wait -PassThru -ArgumentList '$line'; "
          'exit \$p.ExitCode',
    ]);
    if (r.exitCode != 0) {
      final err = '${r.stderr}'.trim();
      if (err.contains('cancel')) throw EngineError('Cancelled');
      throw EngineError(err.isEmpty ? 'Setup failed (exit code ${r.exitCode})' : 'Setup failed ($err)');
    }
  }

  /// The account's SID: unlike DOMAIN\name it can't come out wrong (Microsoft accounts, SSH, renamed PCs).
  Future<String> _userId() async {
    final r = await Process.run('whoami', ['/user', '/fo', 'csv', '/nh']);
    final sid = '${r.stdout}'.split(',').last.replaceAll('"', '').trim();
    if (r.exitCode != 0 || !sid.startsWith('S-1-')) throw EngineError('Could not read this account\'s ID');
    return sid;
  }

  /// Ask a running engine to put the network back and stop; it does that best as the user it runs as.
  Future<void> _quit() async {
    for (final path in [_tokenPath, '${await _oldData()}\\token']) {
      final client = _clientFor(path);
      if (client == null) continue;
      try {
        await client.post('/restore');
        await client.post('/quit');
        await _gone(client, const Duration(seconds: 15));
      } catch (_) {}
      client.close();
    }
  }

  @override
  Future<void> setUp() async {
    final user = await _userId();
    await _quit();
    await _asAdmin(['install', '--from', _bundled, '--user', user, '--old-data', await _oldData()]);
  }

  @override
  Future<void> remove() async {
    await _quit();
    await _asAdmin(['uninstall', '--old-data', await _oldData()]);
  }
}

/// Linux: the engine runs as a root service, as on macOS: DNS, openair-divert and WARP's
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
    ], errorsAreFatal: false);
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
  try {
    await engine.apply();
  } catch (e) {
    Log.add('engine', 'could not apply the settings: $e');
  }
}
