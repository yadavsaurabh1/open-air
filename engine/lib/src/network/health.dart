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

import '../log.dart';
import '../settings.dart';

/// Tells a broken network from a broken OpenAir, and remembers when it was down.
///
/// ok | portal (wants a sign-in first) | dns (names don't resolve, the rest works) | down (the router
/// answers, the internet behind it doesn't) | router (the router doesn't answer either)
class Health {
  final File file;

  /// Whether OpenAir answers this device's DNS right now: then "dns" is on us.
  final bool Function() ownDns;
  Health(String dataDir, {required this.ownDns}) : file = File('$dataDir${Platform.pathSeparator}outages.json') {
    try {
      history.addAll([for (final o in jsonDecode(file.readAsStringSync()) as List) Map<String, dynamic>.from(o)]);
    } catch (_) {}
  }

  String state = 'ok';
  DateTime since = DateTime.now();
  DateTime? checked;
  final history = <Map<String, dynamic>>[]; // newest first
  String gateway = '', network = '';
  Uri? portal;

  static const _keep = 200;
  int _bad = 0;
  bool _busy = false;
  DateTime _next = DateTime(0);

  static const said = {
    'portal': 'This Wi-Fi wants you to sign in before it lets anything through.',
    'dns': 'The network is up, but its DNS isn\'t answering.',
    'down': 'The network has no internet right now. Its router answers, so it isn\'t your device or OpenAir.',
    'router': 'The network isn\'t answering at all. It isn\'t OpenAir.',
  };

  String get note => state == 'dns' && ownDns()
      ? 'The network is up, but OpenAir\'s DNS fix isn\'t getting answers.'
      : said[state] ?? '';

  void soon() => _next = DateTime(0);

  /// Called every few seconds; looks once a minute, and more often while something is wrong.
  Future<void> tick({bool calm = false}) async {
    if (_busy || DateTime.now().isBefore(_next)) return;
    _busy = true;
    try {
      final now = await look();
      checked = DateTime.now();
      if (now == 'ok') {
        _bad = 0;
        _change('ok');
      } else if (++_bad >= 2) {
        // one miss is a lost packet, two in a row are a fault
        _change(now);
      }
      _next = DateTime.now().add(Duration(seconds: now != 'ok' ? (_bad < 2 ? 4 : 15) : calm ? 180 : 60));
    } finally {
      _busy = false;
    }
  }

  void _change(String to) {
    if (to == state) return;
    final now = DateTime.now();
    if (state != 'ok') _close(now);
    state = to;
    since = now;
    if (to != 'ok') {
      history.insert(0, {'from': now.toIso8601String(), 'kind': to, if (network.isNotEmpty) 'network': network});
      if (history.length > _keep) history.removeRange(_keep, history.length);
      Log.add('system', said[to] ?? to);
    } else {
      Log.add('system', 'the network works again');
    }
    _save();
  }

  // an outage still open belongs to an engine that stopped before it ended
  void _close(DateTime at) {
    final last = history.firstOrNull;
    if (last != null && last['to'] == null) last['to'] = at.toIso8601String();
  }

  /// The device left the network: whatever was wrong with it is over for us.
  void left() {
    _bad = 0;
    if (state == 'ok') return;
    _close(DateTime.now());
    state = 'ok';
    since = DateTime.now();
    _save();
  }

  void clear() {
    history.clear();
    _save();
  }

  void _save() {
    try {
      writeWhole(file.path, jsonEncode(history));
    } catch (_) {}
  }

  static final _pages = [
    ('http://connectivitycheck.gstatic.com/generate_204', (int s, String b) => s == 204),
    ('http://www.msftconnecttest.com/connecttest.txt', (int s, String b) => s == 200 && b.contains('Microsoft Connect Test')),
    ('http://detectportal.firefox.com/success.txt', (int s, String b) => s == 200 && b.contains('success')),
  ];

  Future<String> look() async {
    portal = null;
    final got = await Future.wait(_pages.take(1).map(_page));
    if (got.contains('ok')) return 'ok';
    got.addAll(await Future.wait(_pages.skip(1).map(_page)));
    if (got.contains('ok')) return 'ok';
    if (got.contains('portal')) return 'portal';
    final reached = await Future.wait([for (final ip in const ['8.8.8.8', '1.1.1.1', '9.9.9.9']) _connects(ip, 443)]);
    if (reached.contains(true)) return 'dns';
    return gateway.isEmpty || await _answers(gateway) ? 'down' : 'router';
  }

  Future<String> _page((String, bool Function(int, String)) p) async {
    final http = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5)
      ..findProxy = (_) => 'DIRECT';
    try {
      final req = await http.getUrl(Uri.parse(p.$1))
        ..followRedirects = false;
      final res = await req.close().timeout(const Duration(seconds: 6));
      final body = await res.take(4).expand((c) => c).take(4096).toList().timeout(const Duration(seconds: 6));
      if (p.$2(res.statusCode, String.fromCharCodes(body))) return 'ok';
      // anything else in place of these pages is the network talking; its answer says where to sign in
      final to = Uri.tryParse(res.headers.value('location') ?? '');
      if (to != null && (to.isScheme('http') || to.isScheme('https'))) portal = to;
      return res.statusCode < 500 ? 'portal' : 'fail';
    } catch (_) {
      return 'fail';
    } finally {
      http.close(force: true);
    }
  }

  static Future<bool> _connects(String ip, int port) async {
    try {
      (await Socket.connect(ip, port, timeout: const Duration(seconds: 4))).destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// A router that turns a connection down is there just as much as one that takes it.
  static Future<bool> _answers(String ip) async {
    final tries = await Future.wait([
      for (final port in const [53, 80, 443])
        Socket.connect(ip, port, timeout: const Duration(seconds: 3)).then((s) {
          s.destroy();
          return true;
        }, onError: (Object e) => '$e'.contains('refused')),
      if (!Platform.isAndroid)
        Process.run('ping', Platform.isWindows ? ['-n', '2', '-w', '1500', ip] : ['-c', '2', '-t', '3', ip])
            .timeout(const Duration(seconds: 6))
            .then((r) => r.exitCode == 0 && '${r.stdout}'.toLowerCase().contains('ttl='), onError: (_) => false),
    ]);
    return tries.contains(true);
  }

  Map<String, dynamic> toJson() => {
    'state': state,
    'since': since.toIso8601String(),
    'checked': checked?.toIso8601String(),
    'note': note,
    'portal': portal?.toString(),
    'history': history,
  };
}
