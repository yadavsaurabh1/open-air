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
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:openair_engine/openair_engine.dart';
import 'package:path_provider/path_provider.dart';

import 'client.dart';
import 'host.dart';

class Prefs {
  String theme; // system | light | dark
  bool startAtLogin;
  bool startHidden;
  bool turnOffOnQuit;

  Prefs({this.theme = 'system', this.startAtLogin = true, this.startHidden = true, this.turnOffOnQuit = false});

  Map<String, dynamic> toJson() => {
    'theme': theme,
    'startAtLogin': startAtLogin,
    'startHidden': startHidden,
    'turnOffOnQuit': turnOffOnQuit,
  };

  factory Prefs.fromJson(Map<String, dynamic> j) => Prefs(
    theme: j['theme'] ?? 'system',
    startAtLogin: j['startAtLogin'] ?? true,
    startHidden: j['startHidden'] ?? true,
    turnOffOnQuit: j['turnOffOnQuit'] ?? false,
  );
}

enum Phase { starting, needsSetup, ready, failed }

class AppState extends ChangeNotifier {
  final EngineHost host;
  EngineClient? _client;
  Phase phase = Phase.starting;
  String? problem;
  bool busySetup = false;
  bool registering = false;

  /// Bumped when WARP is switched on without an account, so the UI can show the Account page.
  final accountWanted = ValueNotifier(0);

  Map<String, dynamic> raw = const {};
  Settings settings = Settings();
  Prefs prefs = Prefs();
  final log = <Map<String, dynamic>>[];
  int _logSeq = 0;
  int _pending = 0;
  Timer? _timer;
  bool windowVisible = true;
  String? toast;
  late File _prefsFile;

  AppState(this.host);

  Future<void> start() async {
    _prefsFile = File('${(await getApplicationSupportDirectory()).path}/prefs.json');
    try {
      prefs = Prefs.fromJson(jsonDecode(await _prefsFile.readAsString()));
    } catch (_) {}
    await _connect();
  }

  Future<void> _connect() async {
    phase = Phase.starting;
    problem = null;
    notifyListeners();
    try {
      _client = await host.connect();
      if (_client == null) {
        phase = Phase.needsSetup;
      } else {
        phase = Phase.ready;
        await _refresh();
        _schedule();
      }
    } catch (e) {
      phase = Phase.failed;
      problem = '$e';
    }
    notifyListeners();
  }

  Future<void> setUp() async {
    busySetup = true;
    problem = null;
    notifyListeners();
    try {
      await host.setUp();
      await _connect();
    } catch (e) {
      problem = '$e';
    } finally {
      busySetup = false;
      notifyListeners();
    }
  }

  Future<void> removeService() async {
    _timer?.cancel();
    await host.remove();
    _client?.close();
    _client = null;
    phase = Phase.needsSetup;
    notifyListeners();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(Duration(milliseconds: windowVisible ? 1000 : 5000), () async {
      await _refresh();
      _schedule();
    });
  }

  /// On Linux the engine asks for the password while it first applies the settings. Waiting for
  /// that keeps the window from opening on top of the prompt.
  Future<void> engineSettled({Duration within = const Duration(minutes: 2)}) async {
    final end = DateTime.now().add(within);
    while (phase == Phase.ready && raw['ready'] == false && DateTime.now().isBefore(end)) {
      await Future.delayed(const Duration(milliseconds: 300));
      await _refresh();
    }
  }

  void setWindowVisible(bool v) {
    windowVisible = v;
    if (phase == Phase.ready) _schedule();
  }

  Future<void> _refresh() async {
    final c = _client;
    if (c == null) return;
    try {
      final s = Map<String, dynamic>.from(await c.get('/state'));
      raw = s;
      if (_pending == 0) settings = Settings.fromJson(Map<String, dynamic>.from(s['settings']));
      if (windowVisible) {
        final lines = await c.get('/log?since=$_logSeq') as List;
        for (final l in lines) {
          log.add(Map<String, dynamic>.from(l));
        }
        if (log.isNotEmpty) _logSeq = log.last['n'] as int;
        if (log.length > 800) log.removeRange(0, log.length - 800);
        final old = DateTime.now().subtract(Log.keep).toIso8601String();
        log.removeWhere((l) => (l['t'] as String).compareTo(old) < 0);
      }
      if (problem != null && phase == Phase.ready) problem = null;
    } catch (e) {
      problem = 'Lost the engine: $e';
    }
    notifyListeners();
  }

  void say(String message) {
    toast = message;
    notifyListeners();
  }

  /// Edit settings locally right away; the engine catches up in the background.
  Future<void> change(void Function(Settings s) edit) async {
    final next = settings.copy();
    edit(next);
    final firstWarp = !settings.warp.enabled && next.warp.enabled && warp['account'] == null;
    settings = next;
    _pending++;
    notifyListeners();
    try {
      raw = Map<String, dynamic>.from(await _client!.post('/settings', next.toJson()));
    } catch (e) {
      say('$e');
    } finally {
      _pending--;
      notifyListeners();
    }
    if (firstWarp) {
      accountWanted.value++;
      await register();
    }
  }

  /// Gets a WARP account from Cloudflare; WARP connects by itself once there is one.
  Future<void> register({bool exit = false}) async {
    if (registering) return;
    registering = true;
    notifyListeners();
    await run('/warp/register', {'exit': exit}, 'Registered with Cloudflare');
    registering = false;
    notifyListeners();
  }

  Future<T?> run<T>(String path, [Object? body, String? done]) async {
    try {
      final r = await _client!.post(path, body);
      if (done != null) say(done);
      await _refresh();
      return r as T?;
    } catch (e) {
      say('$e');
      return null;
    }
  }

  /// Linux: let xray create the system-wide tunnel without running as root.
  Future<void> allowSystemWide() async {
    final bin = raw['bin'] as String? ?? '${File(Platform.resolvedExecutable).parent.path}/bin';
    final xray = '$bin/xray';
    final r = await Process.run('pkexec', ['setcap', 'cap_net_admin,cap_net_raw,cap_net_bind_service+ep', xray]);
    if (r.exitCode != 0) return say('Not allowed: ${'${r.stderr}'.trim()}');
    await run('/warp/reconnect', null, 'WARP is reconnecting for the whole device');
  }

  Future<Map<String, dynamic>?> check(String host) async {
    try {
      return Map<String, dynamic>.from(await _client!.post('/check', {'host': host}, const Duration(seconds: 60)));
    } catch (e) {
      say('$e');
      return null;
    }
  }

  Future<void> savePrefs(void Function(Prefs p) edit) async {
    edit(prefs);
    notifyListeners();
    await _prefsFile.parent.create(recursive: true);
    await _prefsFile.writeAsString(jsonEncode(prefs.toJson()));
  }

  Future<void> quit() async {
    _timer?.cancel();
    if (prefs.turnOffOnQuit && _client != null) {
      await change((s) {
        s.unblock.enabled = false;
        s.warp.enabled = false;
      });
    }
    await host.stop();
  }

  // shortcuts for the UI
  Map<String, dynamic> get proxy => Map<String, dynamic>.from(raw['proxy'] ?? const {});
  Map<String, dynamic> get dns => Map<String, dynamic>.from(raw['dns'] ?? const {});
  Map<String, dynamic> get warp => Map<String, dynamic>.from(raw['warp'] ?? const {});
  Map<String, dynamic> get system => Map<String, dynamic>.from(raw['system'] ?? const {});
  Map<String, dynamic>? get traffic => raw['traffic'] == null ? null : Map<String, dynamic>.from(raw['traffic']);
  Map<String, dynamic>? get trace => warp['trace'] == null ? null : Map<String, dynamic>.from(warp['trace']);
  String get platform => raw['platform'] ?? Platform.operatingSystem;
}

class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child}) : super(notifier: state);

  static AppState of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
}
