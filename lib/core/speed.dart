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

import 'package:flutter/foundation.dart';
import 'package:openair_engine/openair_engine.dart';
import 'package:path_provider/path_provider.dart';

import 'app_state.dart';

const speedRoutes = {'auto': 'What apps use now', 'unblock': 'Unblock', 'warp': 'WARP', 'direct': 'The plain network'};
const viaNames = {'unblock': 'Unblock', 'warp': 'WARP', 'direct': 'the plain network'};

/// The local port that leads through [route] (null: no port needed) and what it goes through; or, as
/// a string, why this route can't be tested right now.
Object speedWay(AppState a, String route) {
  final proxy = a.proxy, warp = a.warp;
  final unblocks = proxy['state'] == 'on', all = proxy['everyProgram'] == true;
  final warps = warp['state'] == 'on', warpAll = warp['systemWide'] == true;
  final unblockPort = a.settings.unblock.proxy.port, warpPort = a.settings.warp.port;
  // on Windows and Linux Unblock works on the packets themselves and opens no port
  final packets = all && a.platform != 'macos';
  switch (route) {
    case 'unblock':
      if (!unblocks) return 'Unblock is off';
      if (warpAll && a.platform != 'android') return 'WARP covers this whole computer';
      if (packets) return (null, 'unblock');
      return (unblockPort, 'unblock');
    case 'warp':
      return warps ? (warpPort, 'warp') : 'WARP is off';
    case 'direct':
      // OpenAir's own traffic stays out of the phone's VPN
      if (a.platform == 'android') return (null, 'direct');
      if (warpAll) return 'WARP covers this whole computer';
      if (all) return 'Unblock covers every program';
      return (null, 'direct');
    default:
      if (warpAll) return (a.platform == 'android' ? warpPort : null, 'warp');
      if (a.platform == 'android') return unblocks ? (unblockPort, 'unblock') : (null, 'direct');
      if (all) return (null, 'unblock');
      final port = a.system['proxyPort'];
      if (port == warpPort && warps) return (warpPort, 'warp');
      if (port == unblockPort && unblocks) return (unblockPort, 'unblock');
      return (null, 'direct');
  }
}

/// Speed test settings, the test that is running and the ones before it. It outlives the page, so a
/// test goes on while the user looks at something else.
class SpeedStore extends ChangeNotifier {
  static final it = SpeedStore();

  SpeedServer server = SpeedServer.cloudflare;
  String route = 'auto';
  String size = 'standard';
  int connections = 1;
  bool loss = true;
  bool megabytes = false;

  final history = <SpeedResult>[];
  SpeedResult? shown;
  bool running = false;

  /// While routes are compared: how each did, in order, by what it went through.
  final compared = <String, SpeedResult?>{};
  bool comparing = false;

  StreamSubscription<SpeedResult>? _sub;
  Completer<void>? _ended;
  File? _file;

  Future<void> load() async {
    if (_file != null) return;
    try {
      _file = File('${(await getApplicationSupportDirectory()).path}/speed.json');
      final j = jsonDecode(await _file!.readAsString()) as Map;
      server = SpeedServer.fromJson(j['server']) ?? SpeedServer.cloudflare;
      if (speedRoutes.containsKey(j['route'])) route = j['route'];
      if (const ['quick', 'standard', 'long'].contains(j['size'])) size = j['size'];
      connections = (j['connections'] as int? ?? 1).clamp(1, 8);
      loss = j['loss'] ?? true;
      megabytes = j['megabytes'] ?? false;
      history.addAll([for (final r in j['history'] as List? ?? const []) SpeedResult.fromJson(r)]);
      shown ??= history.firstOrNull;
      notifyListeners();
    } catch (_) {
      // nothing saved yet
    }
  }

  Future<void> _save() async {
    try {
      await _file?.writeAsString(
        jsonEncode({
          'server': server.toJson(),
          'route': route,
          'size': size,
          'connections': connections,
          'loss': loss,
          'megabytes': megabytes,
          'history': [for (final r in history) r.toJson()],
        }),
      );
    } catch (_) {
      // the next change tries again
    }
  }

  void change(void Function(SpeedStore s) edit) {
    edit(this);
    notifyListeners();
    _save();
  }

  /// Null when it could start, otherwise why not.
  String? start(AppState a) {
    if (running) return null;
    final way = speedWay(a, route);
    if (way is! (int?, String)) return '$way';
    compared.clear();
    _run(way, size, server);
    return null;
  }

  Future<void> _run((int?, String) way, String size, SpeedServer server) {
    final (port, via) = way;
    final ended = _ended = Completer<void>();
    running = true;
    shown = SpeedResult()
      ..server = server.name
      ..via = via;
    notifyListeners();
    final plan = SpeedPlan(server: server, socksPort: port, size: size, connections: connections, loss: loss);
    _sub = speedTest(plan).listen(
      (r) {
        shown = r..via = via;
        notifyListeners();
      },
      onDone: () {
        if (!ended.isCompleted) _finish();
      },
    );
    return ended.future;
  }

  void _finish() {
    running = false;
    _sub = null;
    final r = shown;
    if (r != null && (r.downs.isNotEmpty || r.ups.isNotEmpty)) {
      history.insert(0, r);
      if (history.length > 50) history.removeLast();
      _save();
    }
    notifyListeners();
    _ended?.complete();
  }

  void stop() {
    comparing = false;
    if (!running) return;
    _sub?.cancel();
    running = false;
    // half a test would pass for a slow network later on
    shown = history.firstOrNull;
    notifyListeners();
    if (_ended?.isCompleted == false) _ended!.complete();
  }

  /// A quick test through everything that is on, one after the other.
  Future<void> compare(AppState a) async {
    if (running) return;
    final ways = <String, (int?, String)>{};
    for (final route in const ['direct', 'unblock', 'warp']) {
      final way = speedWay(a, route);
      if (way is (int?, String)) ways[way.$2] = way;
    }
    comparing = true;
    compared
      ..clear()
      ..addAll({for (final via in ways.keys) via: null});
    for (final way in ways.values) {
      await _run(way, 'quick', server);
      if (!comparing) break;
      compared[way.$2] = shown;
      // let the line go quiet, so one test doesn't slow the next
      await Future.delayed(const Duration(seconds: 1));
      if (!comparing) break;
    }
    if (!comparing) compared.clear();
    comparing = false;
    notifyListeners();
  }

  void remove(SpeedResult r) => change((s) {
    s.history.remove(r);
    if (s.shown == r) s.shown = s.history.firstOrNull;
  });

  void clear() => change((s) {
    s.history.clear();
    if (!running) s.shown = null;
  });

  String get unit => megabytes ? 'MB/s' : 'Mbps';

  String speed(double? bps) {
    if (bps == null) return '–';
    final v = bps / (megabytes ? 8e6 : 1e6);
    return v >= 100 ? v.toStringAsFixed(0) : v >= 10 ? v.toStringAsFixed(1) : v.toStringAsFixed(2);
  }
}

String milliseconds(double? v) => v == null ? '–' : v >= 10 ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

String lossText(double? v) => v == null ? '–' : '${(v * 100).toStringAsFixed(v == 0 || v >= 0.1 ? 0 : 1)}%';

String speedProblem(SpeedResult r, {bool short = false}) => switch (r.error) {
  null => '',
  'reset' when r.via == 'direct' && short => 'This network blocks the test server.',
  'reset' when r.via == 'direct' =>
    'This network blocks the test server. Turn on Unblock or WARP and test through that, or pick another server.',
  'reset' => 'The connection was cut before the test finished.',
  'timeout' => 'The test server stopped answering.',
  'refused' when r.via != 'direct' => '${viaNames[r.via]} isn\'t answering on this device.',
  'refused' => 'The test server refused the connection.',
  'alert' => 'The test server\'s certificate isn\'t right, so the test stopped.',
  'error' => 'The test could not reach the server.',
  final other => other,
};

/// One result in words, for the clipboard.
String speedSummary(SpeedResult r, SpeedStore s) => [
  'Speed test, ${r.at.toString().substring(0, 16)}',
  '${r.server}${r.place == null || r.place == r.server ? '' : ', ${r.place}'}, through ${viaNames[r.via]}',
  'Download ${s.speed(r.down)} ${s.unit}, upload ${s.speed(r.up)} ${s.unit}',
  'Latency ${milliseconds(r.latency)} ms, ${milliseconds(r.downLatency)} ms while downloading, '
      '${milliseconds(r.upLatency)} ms while uploading',
  'Jitter ${milliseconds(r.jitter)} ms, packet loss ${lossText(r.loss)}',
].join('\n');

/// Every kept result, for a spreadsheet.
String speedTable(List<SpeedResult> all) => [
  'time,server,location,through,download_mbps,upload_mbps,latency_ms,latency_down_ms,latency_up_ms,jitter_ms,loss_percent',
  for (final r in all)
    [
      r.at.toIso8601String().substring(0, 19),
      '"${r.server}"',
      '"${r.place ?? ''}"',
      r.via,
      for (final v in [r.down, r.up]) v == null ? '' : (v / 1e6).toStringAsFixed(2),
      for (final v in [r.latency, r.downLatency, r.upLatency, r.jitter]) v?.toStringAsFixed(1) ?? '',
      r.loss == null ? '' : (r.loss! * 100).toStringAsFixed(2),
    ].join(','),
].join('\n');
