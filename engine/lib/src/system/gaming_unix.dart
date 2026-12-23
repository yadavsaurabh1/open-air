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

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import '../log.dart';
import '../settings.dart';
import 'system.dart';

/// Programs that do heavy work in the background and can wait while a game runs. A name also covers
/// its helpers ("Google Chrome Helper").
const _background = [
  'Google Chrome', 'Google Drive', 'Microsoft Edge', 'Brave Browser', 'Safari', 'com.apple.WebKit', //
  'Dropbox', 'OneDrive', 'Transmission', 'mds', 'mdworker', 'backupd', 'photoanalysisd', 'mediaanalysisd',
  'chrome', 'chromium', 'brave', 'firefox', 'msedge', 'dropbox', 'nextcloud', 'transmission', 'qbittorrent',
  'tracker-miner', 'localsearch', 'baloo_file', 'packagekitd',
];

const _nice = 10;

/// Gaming mode on macOS and Linux. The game is left alone; other programs step back, and the
/// computer stops saving power. What it changes is written down first, so a crash can't strand it.
class UnixGaming {
  final String dataDir;
  UnixGaming(this.dataDir);

  File get _saved => File('$dataDir/gaming-saved.json');

  Map<String, dynamic> _read() {
    try {
      return jsonDecode(_saved.readAsStringSync());
    } catch (_) {
      return {};
    }
  }

  void _keep(String key, Object value) => writeWhole(_saved.path, jsonEncode(_read()..putIfAbsent(key, () => value)));

  static Future<String?> _run(String exe, List<String> args) async {
    try {
      final r = await Process.run(exe, args);
      return r.exitCode == 0 ? '${r.stdout}'.trim() : null;
    } on ProcessException {
      return null;
    }
  }

  static String? _text(String path) {
    try {
      return File(path).readAsStringSync().trim();
    } catch (_) {
      return null;
    }
  }

  static bool _set(String path, String value) {
    try {
      File(path).writeAsStringSync(value);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Returns what could not be done, or ''.
  Future<String> start(GamingSettings g, List<(int, String)> running) async {
    if (!g.priority && !g.power && !g.wifi) return '';
    if (!runningAsRoot()) return 'This needs the background service (Settings → Reinstall).';
    await restore();
    final notes = <String>[];
    if (g.priority) _stepBack(running);
    if (g.power && !await _fullPower()) notes.add('This computer offers no performance setting to switch.');
    if (g.wifi && !await _wakeWifi()) notes.add('The Wi-Fi\'s power saving could not be turned off.');
    for (final n in notes) {
      Log.add('gaming', n);
    }
    return notes.join(' ');
  }

  Future<void> restore() async {
    _wifiHeld = false;
    final m = _read();
    if (m.isEmpty) return;
    for (final MapEntry(key: pid, value: name) in (m['niced'] as Map? ?? const {}).entries) {
      // a number that went to another program since is not ours to touch
      if (_nameOf(int.parse('$pid')) == name) _renice(int.parse('$pid'), from: _nice, to: 0);
    }
    if (Platform.isMacOS) {
      for (final MapEntry(key: source, value: was) in (m['pmset'] as Map? ?? const {}).entries) {
        for (final MapEntry(key: k, value: v) in (was as Map).entries) {
          await _run('/usr/bin/pmset', ['$source', '$k', '$v']);
        }
      }
      for (final i in (m['airdrop'] as List? ?? const [])) {
        await _run('/sbin/ifconfig', ['$i', 'up']);
      }
    } else {
      if (m['profile'] != null) await _run('powerprofilesctl', ['set', '${m['profile']}']);
      for (final MapEntry(key: path, value: v) in (m['cpu'] as Map? ?? const {}).entries) {
        _set('$path', '$v');
      }
      for (final i in (m['powersave'] as List? ?? const [])) {
        await _run('iw', ['dev', '$i', 'set', 'power_save', 'on']);
      }
    }
    try {
      _saved.deleteSync();
    } catch (_) {}
    Log.add('gaming', 'other programs, power and Wi-Fi are back as they were');
  }

  // ---------------------------------------------------------------- other programs

  void _stepBack(List<(int, String)> running) {
    final heavy = _background.map((e) => e.toLowerCase()).toList();
    final niced = <String, String>{
      for (final (pid, name) in running)
        if (heavy.any(name.toLowerCase().startsWith) && _niceOf(pid) == 0) '$pid': name,
    };
    if (niced.isEmpty) return;
    _keep('niced', niced);
    for (final pid in niced.keys) {
      _renice(int.parse(pid), from: 0, to: _nice);
    }
    Log.add('gaming', '${niced.length} background programs step back');
  }

  static final _libc = DynamicLibrary.process();
  static final _getpriority = _libc.lookupFunction<Int32 Function(Int32, Uint32), int Function(int, int)>(
    'getpriority',
  );
  static final _setpriority = _libc.lookupFunction<Int32 Function(Int32, Uint32, Int32), int Function(int, int, int)>(
    'setpriority',
  );

  static int _niceOf(int pid) => _getpriority(0, pid);

  // Linux gives every thread its own priority
  static void _renice(int pid, {required int from, required int to}) {
    final ids = <int>[pid];
    if (Platform.isLinux) {
      try {
        ids
          ..clear()
          ..addAll(
            Directory('/proc/$pid/task')
                .listSync()
                .map((d) => int.parse(d.uri.pathSegments.lastWhere((s) => s.isNotEmpty))),
          );
      } catch (_) {}
    }
    for (final id in ids) {
      if (_niceOf(id) == from) _setpriority(0, id, to);
    }
  }

  static String? _nameOf(int pid) {
    if (Platform.isLinux) return _linuxName(pid);
    final r = Process.runSync('/bin/ps', ['-p', '$pid', '-o', 'comm=']);
    return r.exitCode == 0 ? '${r.stdout}'.trim().split('/').last : null;
  }

  // ---------------------------------------------------------------- power

  Future<bool> _fullPower() async {
    if (Platform.isMacOS) {
      // Low Power Mode off on battery and on the charger, High Power Mode on where the Mac has it
      final out = await _run('/usr/bin/pmset', ['-g', 'custom']);
      if (out == null) return false;
      final was = <String, Map<String, int>>{};
      var source = '-b';
      for (final line in out.split('\n')) {
        if (line.startsWith('Battery')) source = '-b';
        if (line.startsWith('AC')) source = '-c';
        final m = RegExp(r'^\s+(lowpowermode|highpowermode)\s+(\d)').firstMatch(line);
        if (m == null) continue;
        final now = int.parse(m[2]!), want = m[1] == 'highpowermode' ? 1 : 0;
        if (now != want) (was[source] ??= {})[m[1]!] = now;
      }
      if (was.isEmpty) return true;
      _keep('pmset', was);
      for (final MapEntry(key: s, value: keys) in was.entries) {
        for (final k in keys.keys) {
          await _run('/usr/bin/pmset', [s, k, k == 'highpowermode' ? '1' : '0']);
        }
      }
      Log.add('gaming', 'Low Power Mode off');
      return true;
    }
    final profile = await _run('powerprofilesctl', ['get']);
    if (profile == 'performance') return true;
    if (profile != null && profile.isNotEmpty) {
      _keep('profile', profile);
      if (await _run('powerprofilesctl', ['set', 'performance']) != null) {
        Log.add('gaming', 'power profile: performance');
        return true;
      }
    }
    final was = <String, String>{};
    final cpus = Directory('/sys/devices/system/cpu/cpufreq');
    if (!cpus.existsSync()) return false;
    for (final d in cpus.listSync().whereType<Directory>()) {
      for (final (file, offered) in [
        ('scaling_governor', 'scaling_available_governors'),
        ('energy_performance_preference', 'energy_performance_available_preferences'),
      ]) {
        final now = _text('${d.path}/$file');
        final has = _text('${d.path}/$offered')?.split(' ') ?? const [];
        if (now != null && now != 'performance' && has.contains('performance')) was['${d.path}/$file'] = now;
      }
    }
    if (was.isEmpty) return cpus.listSync().any((d) => _text('${d.path}/scaling_governor') == 'performance');
    // the governor goes back before the preference, which it may not let anyone change
    _keep('cpu', was);
    var done = false;
    for (final path in was.keys) {
      done = _set(path, 'performance') || done;
    }
    if (done) Log.add('gaming', 'processor governor: performance');
    return done;
  }

  // ---------------------------------------------------------------- Wi-Fi

  // macOS: AirDrop's radio links share the Wi-Fi chip, which leaves the channel for them many times
  // a minute. Linux: a sleeping Wi-Fi card holds packets until it wakes.
  static const _airdrop = ['awdl0', 'llw0'];
  bool _wifiHeld = false;

  static Future<bool> _isUp(String link) async =>
      RegExp(r'flags=\w+<([^>]*)>')
          .firstMatch(await _run('/sbin/ifconfig', [link]) ?? '')?[1]
          ?.split(',')
          .contains('UP') ??
      false;

  Future<bool> _wakeWifi() async {
    if (Platform.isMacOS) {
      final up = [
        for (final i in _airdrop)
          if (await _isUp(i)) i,
      ];
      _wifiHeld = true;
      if (up.isEmpty) return true;
      _keep('airdrop', up);
      for (final i in up) {
        await _run('/sbin/ifconfig', [i, 'down']);
      }
      Log.add('gaming', 'AirDrop\'s radio links are down');
      return true;
    }
    final links = [
      for (final d in Directory('/sys/class/net').listSync())
        if (Directory('${d.path}/wireless').existsSync() || Directory('${d.path}/phy80211').existsSync())
          d.uri.pathSegments.lastWhere((s) => s.isNotEmpty),
    ];
    if (links.isEmpty) return true; // on a cable
    final asleep = <String>[];
    for (final i in links) {
      final now = await _run('iw', ['dev', i, 'get', 'power_save']);
      if (now == null) return false;
      if (now.endsWith('on')) asleep.add(i);
    }
    if (asleep.isEmpty) return true;
    _keep('powersave', asleep);
    var ok = true;
    for (final i in asleep) {
      ok = await _run('iw', ['dev', i, 'set', 'power_save', 'off']) != null && ok;
    }
    if (ok) Log.add('gaming', 'Wi-Fi power saving off');
    return ok;
  }

  /// macOS brings AirDrop's links back when something asks for them.
  Future<void> holdWifi() async {
    if (!Platform.isMacOS || !_wifiHeld || !runningAsRoot()) return;
    for (final i in _airdrop) {
      if (!await _isUp(i)) continue;
      final was = (_read()['airdrop'] as List? ?? const []).cast<String>();
      if (!was.contains(i)) writeWhole(_saved.path, jsonEncode(_read()..['airdrop'] = [...was, i]));
      await _run('/sbin/ifconfig', [i, 'down']);
    }
  }
}

String? _linuxName(int pid) {
  try {
    final args = File('/proc/$pid/cmdline').readAsBytesSync();
    if (args.isEmpty) return null; // one of the kernel's own
    final end = args.indexOf(0);
    // Chrome's helpers put their options in here too; Wine shows the Windows path, like Z:\games\cs2.exe
    final path = utf8.decode(end < 0 ? args : args.sublist(0, end), allowMalformed: true).split(' --').first;
    final first = path.split(RegExp(r'[/\\]')).last;
    return first.isEmpty ? null : first;
  } catch (_) {
    return null;
  }
}

/// Every running program's id and file name.
List<(int, String)> unixPrograms() {
  if (Platform.isLinux) {
    return [
      for (final d in Directory('/proc').listSync(followLinks: false))
        if (int.tryParse(d.uri.pathSegments.lastWhere((s) => s.isNotEmpty)) case final pid?)
          if (_linuxName(pid) case final name?) (pid, name),
    ];
  }
  final r = Process.runSync('/bin/ps', ['-axo', 'pid=,comm=']);
  return [
    for (final line in '${r.stdout}'.split('\n'))
      if (RegExp(r'^\s*(\d+)\s+(.+)$').firstMatch(line) case final m?) (int.parse(m[1]!), m[2]!.trim().split('/').last),
  ];
}
