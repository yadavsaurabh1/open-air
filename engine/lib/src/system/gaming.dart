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
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import '../log.dart';
import '../settings.dart';
import 'gaming_unix.dart';
import 'system.dart';

/// Games OpenAir knows without being told, by the file name of the program that draws the game.
const knownGames = {
  'VALORANT-Win64-Shipping.exe': 'Valorant',
  'cs2.exe': 'Counter-Strike 2',
  'dota2.exe': 'Dota 2',
  'League of Legends.exe': 'League of Legends',
  'r5apex.exe': 'Apex Legends',
  'r5apex_dx12.exe': 'Apex Legends',
  'FortniteClient-Win64-Shipping.exe': 'Fortnite',
  'RainbowSix.exe': 'Rainbow Six Siege',
  'Overwatch.exe': 'Overwatch 2',
  'RocketLeague.exe': 'Rocket League',
  'TslGame.exe': 'PUBG',
  'cod.exe': 'Call of Duty',
  'GenshinImpact.exe': 'Genshin Impact',
  'project8.exe': 'Deadlock',
  'Marvel-Win64-Shipping.exe': 'Marvel Rivals',
};

/// The same for games with a Mac or Linux version of their own. Under Proton and Wine a Windows game
/// keeps its .exe name, so on Linux the list above counts too.
const _macGames = {
  'LeagueofLegends': 'League of Legends',
  'dota2': 'Dota 2',
  'RobloxPlayer': 'Roblox',
  'World of Warcraft': 'World of Warcraft',
};
const _linuxGames = {'cs2': 'Counter-Strike 2', 'dota2': 'Dota 2', 'tf_linux64': 'Team Fortress 2'};

/// The games known on this system, by program name.
final Map<String, String> gamesHere = Platform.isWindows
    ? knownGames
    : Platform.isMacOS
    ? _macGames
    : Platform.isLinux
    ? {...knownGames, ..._linuxGames}
    : const {};

/// What gaming mode can do on a system; the app shows only these.
enum GamingHelp { fastRoute, capUpload, priority, power, mark, wifi }

final Set<GamingHelp> _help = switch (Platform.operatingSystem) {
  'windows' => {GamingHelp.fastRoute, GamingHelp.capUpload, GamingHelp.priority, GamingHelp.power, GamingHelp.mark},
  'macos' || 'linux' => {GamingHelp.fastRoute, GamingHelp.priority, GamingHelp.power, GamingHelp.wifi},
  'android' => {GamingHelp.fastRoute, GamingHelp.wifi},
  _ => {},
};

/// Programs that do heavy work in the background and can wait while a game runs.
const _background = [
  'OneDrive.exe',
  'Dropbox.exe',
  'GoogleDriveFS.exe',
  'SearchIndexer.exe',
  'msedge.exe',
  'chrome.exe',
  'firefox.exe',
  'brave.exe',
  'opera.exe',
  'qbittorrent.exe',
  'uTorrent.exe',
  'BitTorrent.exe',
  'EpicGamesLauncher.exe',
];

/// The programs OpenAir's own traffic leaves from: with WARP on the whole PC, a game's traffic does too.
const _ours = ['xray.exe', 'usque.exe', 'ciadpi.exe', 'openair-divert.exe'];

const _ifeo = r'HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options';
const _policyPrefix = 'OpenAir gaming';

/// Gaming mode. Nothing here opens the game's own process, which anti-cheat watches for: on Windows
/// its priority is set by the system itself when the game starts (Image File Execution Options), and
/// the network rules match the game by its file name. On macOS and Linux only other programs are
/// touched (gaming_unix.dart). Android doesn't let an app see which others run, so there it is on
/// for as long as its switch is.
class Gaming {
  final String dataDir;
  final WifiKeeper? wifiKeeper;
  Gaming(this.dataDir, {this.wifiKeeper});

  late final _unix = UnixGaming(dataDir);
  bool _androidWifi = false;

  String? playing; // the game's program name while one runs
  bool _forced = false; // on without a game, for the time the user picked
  String note = '';
  int _missed = 0;
  bool _busy = false;
  final _lowered = <int>{};
  bool _policies = false;

  bool get active => playing != null || _forced;

  static bool _forceWanted(GamingSettings g) =>
      g.enabled && g.forceUntil > DateTime.now().millisecondsSinceEpoch;

  // the power plan that was active before the game, kept on disk so a crash can't strand the PC on ours
  File get _planFile => File('$dataDir${Platform.pathSeparator}gaming-power.json');
  static const _highPerformance = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c';
  static final _guid = RegExp(r'[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}', caseSensitive: false);

  /// A copy of Windows' High performance plan, with its on-battery processor settings raised to
  /// match plugged-in: the processor keeps its full rated speed either way, instead of slowing down
  /// to save power. Nothing runs past what the hardware is rated for.
  Future<void> _fullPower() async {
    if (_planFile.existsSync()) return;
    try {
      final before = _guid.firstMatch('${(await Process.run('powercfg', ['/getactivescheme'])).stdout}')?[0];
      if (before == null) throw StateError('could not read the current plan');
      final copy = await Process.run('powercfg', ['/duplicatescheme', _highPerformance]);
      final made = _guid.firstMatch('${copy.stdout}')?[0];
      if (made == null) throw StateError('this PC has no High performance plan');
      writeWhole(_planFile.path, jsonEncode({'before': before, 'made': made}));
      await Process.run('powercfg', ['/changename', made, 'OpenAir gaming']);
      // on battery: never below full speed, and turbo as eager as when plugged in
      for (final (setting, value) in [('PROCTHROTTLEMIN', '100'), ('PROCTHROTTLEMAX', '100'), ('PERFBOOSTMODE', '2')]) {
        await Process.run('powercfg', ['/setdcvalueindex', made, 'SUB_PROCESSOR', setting, value]);
      }
      if ((await Process.run('powercfg', ['/setactive', made])).exitCode != 0) {
        await _restorePower();
        throw StateError('Windows did not switch plans');
      }
      Log.add('gaming', 'power plan: full performance, on battery too');
    } catch (e) {
      note = 'Could not switch the power plan: ${e is StateError ? e.message : e}';
      Log.add('gaming', note);
    }
  }

  Future<void> _restorePower() async {
    if (!_planFile.existsSync()) return;
    try {
      final j = jsonDecode(_planFile.readAsStringSync()) as Map;
      await Process.run('powercfg', ['/setactive', '${j['before']}']);
      if (j['made'] != null) await Process.run('powercfg', ['/delete', '${j['made']}']);
      Log.add('gaming', 'power plan put back');
    } catch (_) {}
    try {
      _planFile.deleteSync();
    } catch (_) {}
  }

  File get _ifeoFile => File('$dataDir${Platform.pathSeparator}gaming-priority.json');

  static Set<String> gamesFor(GamingSettings g) => {...gamesHere.keys, ...g.games};

  static String label(String exe) => gamesHere[exe] ?? exe.replaceAll(RegExp(r'\.exe$', caseSensitive: false), '');

  /// Clear what a run that ended without warning left: network rules live until reboot.
  Future<void> cleanUp() async {
    if (Platform.isMacOS || Platform.isLinux) return _unix.restore();
    if (!Platform.isWindows) return;
    await _removePolicies(force: true);
    await _restorePower();
  }

  /// The game priority setting, kept in step with the settings. Windows reads it when a game starts,
  /// so a game already running gets it next time.
  Future<void> sync(GamingSettings g) async {
    if (!Platform.isWindows) return;
    final want = g.enabled && g.priority ? gamesFor(g) : <String>{};
    Set<String> have;
    try {
      have = (jsonDecode(_ifeoFile.readAsStringSync()) as List).cast<String>().toSet();
    } catch (_) {
      have = {};
    }
    if (want.length == have.length && want.containsAll(have)) return;
    final done = <String>{};
    for (final exe in have.difference(want)) {
      await Process.run('reg', ['delete', '$_ifeo\\$exe\\PerfOptions', '/f']);
    }
    for (final exe in want) {
      final r = await Process.run('reg', [
        'add',
        '$_ifeo\\$exe\\PerfOptions',
        '/v',
        'CpuPriorityClass',
        '/t',
        'REG_DWORD',
        '/d',
        '3',
        '/f',
      ]);
      if (r.exitCode == 0) done.add(exe);
    }
    writeWhole(_ifeoFile.path, jsonEncode(done.toList()));
    if (want.isNotEmpty && done.isEmpty) note = 'Could not set game priority: the engine needs administrator rights';
  }

  /// Called every few seconds: notice a game starting or ending.
  Future<void> tick(GamingSettings g) async {
    if (_busy) return;
    _busy = true;
    try {
      if (Platform.isAndroid) return await _tickAndroid(g);
      if (!g.enabled) {
        if (active) await _end();
        return;
      }
      final games = {for (final e in gamesFor(g)) e.toLowerCase(): e};
      final running = runningPrograms();
      final found = running.map((p) => games[p.$2.toLowerCase()]).whereType<String>().firstOrNull;
      final force = _forceWanted(g);
      if (found != null) {
        _missed = 0;
        if (playing == null) {
          if (_forced) await _end();
          await _start(found, g, running);
        }
      } else if (playing != null) {
        if (++_missed >= 2) await _end();
      } else if (force != _forced) {
        force ? await _start(null, g, running) : await _end();
      }
      if (active && g.wifi) await _unix.holdWifi();
    } finally {
      _busy = false;
    }
  }

  Future<void> _tickAndroid(GamingSettings g) async {
    final want = g.enabled && g.wifi;
    if (want == _androidWifi || wifiKeeper == null) return;
    await wifiKeeper!.keepWifiAwake(want);
    _androidWifi = want;
    Log.add('gaming', want ? 'Wi-Fi held in its low-latency mode' : 'Wi-Fi may save power again');
  }

  /// [exe] is null when the user turned it on without a game.
  Future<void> _start(String? exe, GamingSettings g, List<(int, String)> running) async {
    playing = exe;
    _forced = exe == null;
    note = '';
    Log.add('gaming', exe == null ? 'gaming mode on for a while, without a game' : '${label(exe)} started; gaming mode on');
    if (!Platform.isWindows) {
      note = await _unix.start(g, running);
      return;
    }
    if (g.priority) {
      final heavy = _background.map((e) => e.toLowerCase()).toSet();
      for (final (pid, name) in running) {
        if (heavy.contains(name.toLowerCase()) && _setPriority(pid, _belowNormal)) _lowered.add(pid);
      }
    }
    if (g.power) await _fullPower();
    if (g.capUpload || g.mark) unawaited(_addPolicies(exe, g));
  }

  Future<void> _end() async {
    Log.add('gaming', playing == null ? 'gaming mode off again' : '${label(playing!)} closed; gaming mode off');
    playing = null;
    _forced = false;
    _missed = 0;
    if (!Platform.isWindows) return _unix.restore();
    for (final pid in _lowered) {
      _setPriority(pid, _normal, onlyIf: _belowNormal);
    }
    _lowered.clear();
    await _restorePower();
    await _removePolicies();
  }

  /// Windows QoS rules that last until reboot: other programs' uploads capped, the game left alone
  /// (and its packets marked when asked). The more specific rule wins, so the game's beats the cap.
  Future<void> _addPolicies(String? exe, GamingSettings g) async {
    final bits = g.capMbps.clamp(1, 1000) * 1000 * 1000;
    final mark = g.mark ? '-DSCPAction 46' : '-ThrottleRateActionBitsPerSecond 10000000000';
    final lines = [
      if (g.capUpload)
        "New-NetQosPolicy -Name '$_policyPrefix: others' -Default -ThrottleRateActionBitsPerSecond $bits "
            '-PolicyStore ActiveStore',
      if (exe != null)
        "New-NetQosPolicy -Name '$_policyPrefix: game' -AppPathNameMatchCondition '${exe.replaceAll("'", "''")}' "
            '$mark -PolicyStore ActiveStore',
      if (g.capUpload)
        for (final (i, own) in _ours.indexed)
          "New-NetQosPolicy -Name '$_policyPrefix: openair $i' -AppPathNameMatchCondition '$own' "
              '-ThrottleRateActionBitsPerSecond 10000000000 -PolicyStore ActiveStore',
    ];
    if (lines.isEmpty) return;
    _policies = true;
    final ok = await _powershell(lines.map((l) => '$l | Out-Null').join('; '));
    if (!ok) {
      note = 'Windows did not take the network rules';
      Log.add('gaming', note);
    }
  }

  Future<void> _removePolicies({bool force = false}) async {
    if (!_policies && !force) return;
    _policies = false;
    await _powershell(
      "Get-NetQosPolicy -PolicyStore ActiveStore | ? Name -like '$_policyPrefix*' | "
      'Remove-NetQosPolicy -PolicyStore ActiveStore -Confirm:\$false',
    );
  }

  /// The QoS commands can hang on some PCs, so they get a deadline and are ended when they miss it.
  static Future<bool> _powershell(String command) async {
    try {
      final p = await Process.start('powershell', ['-NoProfile', '-NonInteractive', '-Command', command]);
      unawaited(p.stdout.drain<void>());
      unawaited(p.stderr.drain<void>());
      final code = await p.exitCode.timeout(
        const Duration(seconds: 20),
        onTimeout: () {
          p.kill();
          return -1;
        },
      );
      return code == 0;
    } catch (_) {
      return false;
    }
  }

  Map<String, dynamic> toJson() => {
    'can': [for (final h in _help) h.name],
    'playing': playing == null ? null : label(playing!),
    'forced': _forced,
    'note': note,
  };
}

// ---------------------------------------------------------------- Windows calls

const _normal = 0x20, _belowNormal = 0x4000;

final class _ProcessEntry extends Struct {
  @Uint32()
  external int size;
  @Uint32()
  external int usage;
  @Uint32()
  external int pid;
  @IntPtr()
  external int heapId;
  @Uint32()
  external int moduleId;
  @Uint32()
  external int threads;
  @Uint32()
  external int parentPid;
  @Int32()
  external int basePriority;
  @Uint32()
  external int flags;
  @Array(260)
  external Array<Uint16> exe;
}

final _kernel32 = Platform.isWindows ? DynamicLibrary.open('kernel32.dll') : null;
final _snapshot = _kernel32?.lookupFunction<IntPtr Function(Uint32, Uint32), int Function(int, int)>(
  'CreateToolhelp32Snapshot',
);
final _first = _kernel32
    ?.lookupFunction<Int32 Function(IntPtr, Pointer<_ProcessEntry>), int Function(int, Pointer<_ProcessEntry>)>(
      'Process32FirstW',
    );
final _next = _kernel32
    ?.lookupFunction<Int32 Function(IntPtr, Pointer<_ProcessEntry>), int Function(int, Pointer<_ProcessEntry>)>(
      'Process32NextW',
    );
final _close = _kernel32?.lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
final _open = _kernel32?.lookupFunction<IntPtr Function(Uint32, Int32, Uint32), int Function(int, int, int)>(
  'OpenProcess',
);
final _getPriority = _kernel32?.lookupFunction<Uint32 Function(IntPtr), int Function(int)>('GetPriorityClass');
final _setPriorityClass = _kernel32?.lookupFunction<Int32 Function(IntPtr, Uint32), int Function(int, int)>(
  'SetPriorityClass',
);

/// Every running program's id and file name, without starting another program to ask.
List<(int, String)> runningPrograms() {
  if (Platform.isMacOS || Platform.isLinux) return unixPrograms();
  if (_kernel32 == null) return const [];
  final snap = _snapshot!(2, 0); // TH32CS_SNAPPROCESS
  if (snap == -1) return const [];
  final e = calloc<_ProcessEntry>();
  final out = <(int, String)>[];
  try {
    e.ref.size = sizeOf<_ProcessEntry>();
    var ok = _first!(snap, e);
    while (ok != 0) {
      final units = <int>[];
      for (var i = 0; i < 260; i++) {
        final c = e.ref.exe[i];
        if (c == 0) break;
        units.add(c);
      }
      out.add((e.ref.pid, String.fromCharCodes(units)));
      ok = _next!(snap, e);
    }
  } finally {
    calloc.free(e);
    _close!(snap);
  }
  return out;
}

bool _setPriority(int pid, int to, {int? onlyIf}) {
  if (_kernel32 == null) return false;
  // PROCESS_SET_INFORMATION | PROCESS_QUERY_LIMITED_INFORMATION
  final h = _open!(0x0200 | 0x1000, 0, pid);
  if (h == 0) return false;
  try {
    if (onlyIf != null && _getPriority!(h) != onlyIf) return false;
    return _setPriorityClass!(h, to) != 0;
  } finally {
    _close!(h);
  }
}
