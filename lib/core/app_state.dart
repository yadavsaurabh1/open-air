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
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:openair_engine/openair_engine.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'client.dart';
import 'host.dart';
import 'updates.dart';

class Prefs {
  String theme; // system | light | dark
  bool startAtLogin;
  bool startHidden;
  bool turnOffOnQuit;
  bool autoUpdate; // small updates install by themselves; off, they ask like bigger ones
  String skipVersion; // "Skip this version" on the update prompt
  String triedVersion; // the last update installed: if this copy is still older, it didn't take

  Prefs({
    this.theme = 'system',
    this.startAtLogin = true,
    this.startHidden = true,
    this.turnOffOnQuit = false,
    this.autoUpdate = true,
    this.skipVersion = '',
    this.triedVersion = '',
  });

  Map<String, dynamic> toJson() => {
    'theme': theme,
    'startAtLogin': startAtLogin,
    'startHidden': startHidden,
    'turnOffOnQuit': turnOffOnQuit,
    'autoUpdate': autoUpdate,
    'skipVersion': skipVersion,
    'triedVersion': triedVersion,
  };

  factory Prefs.fromJson(Map<String, dynamic> j) => Prefs(
    theme: j['theme'] ?? 'system',
    startAtLogin: j['startAtLogin'] ?? true,
    startHidden: j['startHidden'] ?? true,
    turnOffOnQuit: j['turnOffOnQuit'] ?? false,
    autoUpdate: j['autoUpdate'] ?? true,
    skipVersion: j['skipVersion'] ?? '',
    triedVersion: j['triedVersion'] ?? '',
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

  /// Download and upload speed over the last minute, for the graphs.
  final speeds = <(double, double)>[];
  int _logSeq = 0;
  String? _engineStarted;
  bool _refreshing = false;
  int _failures = 0;
  int _pending = 0;
  Timer? _timer;
  bool windowVisible = true;
  String? toast;
  late File _prefsFile;

  AppState(this.host) {
    host.onStatus = (line) {
      startLine = line;
      notifyListeners();
    };
  }

  Future<void> loadPrefs() async {
    _prefsFile = File('${(await getApplicationSupportDirectory()).path}/prefs.json');
    try {
      prefs = Prefs.fromJson(jsonDecode(await _prefsFile.readAsString()));
    } catch (_) {}
  }

  /// What the loader says while [phase] is starting.
  String startLine = 'Starting…';

  Future<void> start() async {
    phase = Phase.starting;
    startLine = 'Starting…';
    problem = null;
    notifyListeners();
    try {
      _client = await host.connect();
      if (_client == null) {
        phase = Phase.needsSetup;
      } else {
        await _refresh();
        await _checkOnOpen();
        phase = Phase.ready;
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
      await start();
    } catch (e) {
      problem = '$e';
    } finally {
      busySetup = false;
      notifyListeners();
    }
  }

  /// From Settings, where a refusal (no password given) would otherwise go unseen.
  Future<void> reinstall() async {
    await setUp();
    if (phase != Phase.ready) return;
    final failed = problem;
    problem = null;
    say(failed ?? 'Background service reinstalled');
  }

  Future<void> removeService() async {
    _timer?.cancel();
    try {
      await host.remove();
    } catch (e) {
      say('$e');
      _schedule();
      return;
    }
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

  void setWindowVisible(bool v) {
    windowVisible = v;
    if (phase == Phase.ready) _schedule();
  }

  Future<void> _refresh() async {
    final c = _client;
    if (c == null || _refreshing) return;
    _refreshing = true;
    try {
      // from the tray it only keeps the icon right; nobody is watching the traffic numbers
      final s = Map<String, dynamic>.from(await c.get(windowVisible ? '/state' : '/state?quiet=1'));
      raw = s;
      _failures = 0;
      // a restarted engine counts its log from zero again
      final started = s['started'] as String?;
      if (started != _engineStarted) {
        if (_engineStarted != null) {
          _logSeq = 0;
          log.clear();
        }
        _engineStarted = started;
      }
      if (_pending == 0) settings = Settings.fromJson(Map<String, dynamic>.from(s['settings']));
      final t = s['traffic'] as Map?;
      if (t != null && windowVisible) {
        speeds.add(((t['down'] as num? ?? 0).toDouble(), (t['up'] as num? ?? 0).toDouble()));
        if (speeds.length > 60) speeds.removeAt(0);
      }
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
      if (phase == Phase.ready) _watchUpdate();
    } catch (e) {
      problem = 'Lost the engine: $e';
      // what it last said is no longer true
      if (++_failures >= 3) raw = const {};
      if (_failures % 5 == 3) host.revive().ignore();
    } finally {
      _refreshing = false;
    }
    notifyListeners();
  }

  // ---------------------------------------------------------------- updates

  Map get update => raw['update'] as Map? ?? const {};

  /// The engine has [v] downloaded and checked. (An engine from before 1.2.2 doesn't say which.)
  bool _downloaded(String v) => update['state'] == 'ready' && (update['readyVersion'] ?? v) == v;

  /// The newest release, when it is newer than this copy.
  String? get newVersion {
    final v = update['latest'] as String?;
    return v != null && updatesItself && isNewer(v, appVersion) ? v : null;
  }

  // Android can't install by itself, so there every update asks. So does one that was installed
  // already but didn't take, rather than restarting over and over.
  bool _automatic(String v) =>
      prefs.autoUpdate && !Platform.isAndroid && isSmallUpdate(v, appVersion) && prefs.triedVersion != v;

  /// How much this copy downloads to update, in MB; null before the first check.
  int? get updateSize {
    final b = (update['sizes'] as Map?)?[updateKind()] as int?;
    return b == null ? null : (b / 1e6).ceil();
  }

  /// The release the update prompt is showing, if any.
  String? updatePrompt;
  String? _snoozed;
  String? _fetching;
  bool installing = false;
  String installLine = '';

  /// The opening check: a few seconds at most, so an unreachable GitHub doesn't hold the app. A small
  /// update that is already downloaded goes in right away.
  Future<void> _checkOnOpen() async {
    if (!updatesItself) return;
    startLine = 'Checking for updates…';
    notifyListeners();
    try {
      await _client!.post('/update/check', null, const Duration(seconds: 5));
      await _refresh();
    } catch (_) {}
    final v = newVersion;
    if (v != null && _automatic(v) && _downloaded(v)) {
      startLine = 'Updating to OpenAir $v…';
      notifyListeners();
      await installUpdate(hidden: !windowVisible);
    }
  }

  void _watchUpdate() {
    final v = newVersion;
    if (v == null || installing) return;
    if (!_automatic(v)) {
      if (v != prefs.skipVersion && v != _snoozed && updatePrompt == null) updatePrompt = v;
      return;
    }
    // small updates download quietly and go in once the window is closed, or at the next start
    if (_fetching != v) {
      _fetching = v;
      _client?.post('/update/download', {'kind': updateKind()}).catchError((_) => null);
    } else if (_downloaded(v) && !windowVisible) {
      installUpdate(hidden: true);
    }
  }

  /// The prompt's answer: remind me later (until OpenAir next opens) or skip this version.
  Future<void> dismissUpdate({required bool skip}) async {
    final v = updatePrompt;
    updatePrompt = null;
    _snoozed = v;
    if (skip && v != null) await savePrefs((p) => p.skipVersion = v);
    notifyListeners();
  }

  bool checking = false;

  Future<void> checkForUpdate() async {
    if (!updatesItself || checking) return;
    checking = true;
    notifyListeners();
    try {
      await _client!.post('/update/check', null, const Duration(seconds: 20));
      await _refresh();
      final v = newVersion, note = '${update['note'] ?? ''}';
      if (v == null) return say(note.isEmpty ? 'OpenAir is up to date' : note);
      if (!_automatic(v)) {
        updatePrompt = v;
        notifyListeners();
      }
    } catch (e) {
      say('$e');
    } finally {
      checking = false;
      notifyListeners();
    }
  }

  /// Download the newest release through the engine, which checks its signature, put it in place
  /// and restart into it.
  Future<void> installUpdate({bool hidden = false}) async {
    final v = newVersion, c = _client;
    if (v == null || c == null || installing) return;
    updatePrompt = null;
    final kind = updateKind();
    final files = update['files'] as Map? ?? const {};
    if (Platform.isAndroid) {
      final name = files[kind] ?? files['android-universal'];
      await launchUrl(Uri.parse('${Updater.releases}/download/v$v/$name'), mode: LaunchMode.externalApplication);
      return;
    }
    installing = true;
    installLine = 'Downloading OpenAir $v…';
    notifyListeners();
    try {
      await c.post('/update/download', {'kind': kind});
      while (true) {
        await Future.delayed(const Duration(milliseconds: 400));
        raw = Map<String, dynamic>.from(await c.get('/state'));
        final u = update;
        if (u['state'] == 'ready') break;
        if (u['state'] == 'failed') throw EngineError('${u['note']}');
        final total = u['total'] as int? ?? 0;
        if (total > 0) installLine = 'Downloading OpenAir $v… ${(100 * (u['received'] as int) / total).floor()}%';
        notifyListeners();
      }
      // the engine asks GitHub again before downloading, so this can be newer than what was offered
      final got = update['readyVersion'] as String? ?? v;
      final name = (update['files'] as Map?)?[kind] ?? files[kind];
      installLine = 'Installing OpenAir $got…';
      notifyListeners();
      await savePrefs((p) => p.triedVersion = got);
      final dir = await Directory.systemTemp.createTemp('openair-update');
      final file = File('${dir.path}${Platform.pathSeparator}$name');
      await c.download('/update/file?kind=$kind', file);
      await installAndRestart(kind, file, hidden: hidden);
      exit(0);
    } catch (e) {
      installing = false;
      installLine = '';
      say('Could not update: $e');
    }
  }

  void say(String message) {
    toast = message;
    notifyListeners();
  }

  /// Edit settings locally right away; the engine catches up in the background.
  Future<void> change(void Function(Settings s) edit) async {
    final next = settings.copy();
    edit(next);
    final noAccount = next.warp.protocol != 'masque' && warp['account'] == null;
    final firstWarp = !settings.warp.enabled && next.warp.enabled && noAccount;
    final firstBackup = next.unblock.enabled && next.mode == 'backup' && !_backup(settings) && noAccount;
    final firstRule = _warpRule(next) && !_warpRule(settings) && noAccount;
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
    if (firstWarp) accountWanted.value++;
    if (firstWarp || firstBackup || firstRule) await register();
  }

  static bool _warpRule(Settings s) => s.rules.any((r) => r.way == 'warp');
  static bool _backup(Settings s) => s.unblock.enabled && s.mode == 'backup';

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

  Future<Map<String, dynamic>?> check(String host) async {
    try {
      return Map<String, dynamic>.from(await _client!.post('/check', {'host': host}, const Duration(seconds: 60)));
    } catch (e) {
      say('$e');
      return null;
    }
  }

  /// Android took the VPN away, so nothing OpenAir does reaches the phone's apps any more.
  Future<void> vpnRevoked() async {
    try {
      await _client?.post('/android/revoked', const {});
    } catch (_) {}
    await _refresh();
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
      await change((s) => s.connect(false)).timeout(const Duration(seconds: 8), onTimeout: () {});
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
  Map<String, dynamic> get health => Map<String, dynamic>.from(raw['health'] ?? const {});

  /// Off for now, and on again at this time.
  DateTime? get pausedUntil {
    final t = DateTime.fromMillisecondsSinceEpoch(settings.pausedUntil);
    return !settings.connected && t.isAfter(DateTime.now()) ? t : null;
  }

  String get platform => raw['platform'] ?? Platform.operatingSystem;

  /// False while the device has no network: actions that need one are turned off.
  bool get online => (raw['network'] as Map?)?['online'] != false;
}

class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child}) : super(notifier: state);

  static AppState of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
}
