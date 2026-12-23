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

/// Running byte totals from one source: (down, up).
typedef Counters = (int, int);

/// Current speed and this session's totals, worked out from counters sampled over time.
class Traffic {
  int down = 0, up = 0; // bytes a second
  int totalDown = 0, totalUp = 0;
  DateTime? since;
  String? _source;
  Counters? _last;
  DateTime? _at;

  bool get running => since != null;

  void start() => since ??= DateTime.now();

  void stop() {
    down = up = totalDown = totalUp = 0;
    since = null;
    _source = null;
    _last = null;
  }

  /// [source] names where [now] came from; totals from different sources can't be compared.
  void sample(String? source, Counters? now) {
    final t = DateTime.now();
    final last = source == _source ? _last : null, at = _at;
    _source = source;
    _last = now;
    _at = t;
    if (now == null || last == null || at == null) {
      down = up = 0;
      return;
    }
    final secs = t.difference(at).inMilliseconds / 1000;
    if (secs <= 0) return;
    // a helper that restarted counts from zero again
    final d = now.$1 >= last.$1 ? now.$1 - last.$1 : now.$1;
    final u = now.$2 >= last.$2 ? now.$2 - last.$2 : now.$2;
    down = (d / secs).round();
    up = (u / secs).round();
    totalDown += d;
    totalUp += u;
  }

  Map<String, dynamic>? toJson() => since == null || _source == null
      ? null
      : {
          'down': down,
          'up': up,
          'totalDown': totalDown,
          'totalUp': totalUp,
          'since': since!.toIso8601String(),
          'wholeDevice': _source == 'device',
        };
}

/// An Xray started on port p answers for its counters on p + this.
const statsPortOffset = 1000;

/// Added to an Xray config so [xrayCounters] can read what its inbounds carried.
Map<String, dynamic> xrayStats(int port) => {
  'stats': <String, dynamic>{},
  'policy': {
    'system': {'statsInboundUplink': true, 'statsInboundDownlink': true},
  },
  'metrics': {'tag': 'metrics', 'listen': '127.0.0.1:$port'},
};

Future<Counters?> xrayCounters(int port) async {
  final http = HttpClient()..connectionTimeout = const Duration(milliseconds: 800);
  try {
    final req = await http.getUrl(Uri.parse('http://127.0.0.1:$port/debug/vars'));
    final res = await req.close().timeout(const Duration(seconds: 1));
    final vars = jsonDecode(await utf8.decodeStream(res).timeout(const Duration(seconds: 1)));
    final inbound = (vars['stats']?['inbound'] as Map?) ?? const {};
    var down = 0, up = 0;
    for (final v in inbound.values) {
      down += (v['downlink'] as num?)?.toInt() ?? 0;
      up += (v['uplink'] as num?)?.toInt() ?? 0;
    }
    return (down, up);
  } catch (_) {
    return null;
  } finally {
    http.close(force: true);
  }
}

/// The whole device's traffic, for when nothing of ours carries it (the split proxy keeps no count).
Future<Counters?> deviceCounters() async {
  try {
    if (Platform.isLinux) {
      var down = 0, up = 0;
      for (final line in File('/proc/net/dev').readAsLinesSync().skip(2)) {
        final parts = line.split(':');
        final name = parts[0].trim();
        if (parts.length < 2 || !_physical(name)) continue;
        final n = parts[1].trim().split(RegExp(r'\s+'));
        down += int.parse(n[0]);
        up += int.parse(n[8]);
      }
      return (down, up);
    }
    if (Platform.isMacOS) {
      final out = (await Process.run('netstat', ['-ibn'])).stdout as String;
      var down = 0, up = 0;
      for (final line in out.split('\n')) {
        final c = line.trim().split(RegExp(r'\s+'));
        // one <Link#n> row per interface holds its totals; a row without a MAC address has 10 columns
        if (c.length < 10 || !c[2].startsWith('<Link') || !_physical(c[0])) continue;
        down += int.parse(c[c.length - 5]);
        up += int.parse(c[c.length - 2]);
      }
      return (down, up);
    }
    if (Platform.isWindows) {
      final out = (await Process.run('netstat', ['-e'])).stdout as String;
      // the first row of numbers is bytes received and sent, whatever language its label is in
      final m = RegExp(r'^\S.*?\s(\d+)\s+(\d+)\s*$', multiLine: true).firstMatch(out);
      return m == null ? null : (int.parse(m[1]!), int.parse(m[2]!));
    }
  } catch (_) {}
  return null;
}

bool _physical(String name) => RegExp(r'^(en|eth|wl|ww|pdp_ip)').hasMatch(name);
