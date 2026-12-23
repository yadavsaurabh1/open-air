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
import 'dart:io';

/// Takes everything that says who or where someone is out of text meant for a problem report. The same
/// thing always gets the same stand-in, so a log still reads as one story.
class Redactor {
  /// Exact strings to take out: keys, device ids, addresses, network names.
  final List<String> secrets;

  /// Leave site names and public addresses in. Needed when a problem is about one site.
  final bool sites;
  Redactor({this.secrets = const [], this.sites = false});

  final _names = <String, String>{}, _ips = <String, String>{};

  // where OpenAir itself goes: these say nothing about the user, and a report is useless without them
  static const _ours = [
    'cloudflare.com', 'cloudflareclient.com', 'cloudflare-dns.com', 'one.one.one.one', 'dns.google', 'quad9.net',
    'github.com', 'githubusercontent.com', 'www.google.com', 'www.microsoft.com', 'connectivitycheck.gstatic.com',
    'www.msftconnecttest.com', 'detectportal.firefox.com', 'api.aws', //
  ];

  static final _email = RegExp(r'[\w.+-]+@[\w-]+(\.[\w-]+)+');
  static final _home = RegExp(r'(/Users/|/home/|[A-Za-z]:\\{1,2}Users\\{1,2})[^/\\\s"' "'" r']+');
  static final _mac = RegExp(r'\b[0-9a-fA-F]{1,2}([:-])([0-9a-fA-F]{1,2}\1){4}[0-9a-fA-F]{1,2}\b');
  static final _long = RegExp(r'\b([A-Za-z0-9+/]{43}=|[0-9a-fA-F]{32,}|[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}|eyJ[\w-]+\.[\w-]+\.[\w-]*)');
  static final _sid = RegExp(r'S-1-5-21(-\d+)+');
  static final _v6 = RegExp(r'(?<![\w:.])(?:[0-9a-fA-F]{1,4}:){2,7}(?::?[0-9a-fA-F]{1,4}){1,7}(?![\w:])|(?<![\w:.])[0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{1,4})*::(?:[0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{1,4})*)?(?![\w:])');
  static final _v4 = RegExp(r'(?<![\d.])(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?![\d.]*\d)');
  static final _host = RegExp(r'(?<![\w@/.-])(?:[a-zA-Z0-9_](?:[a-zA-Z0-9_-]*[a-zA-Z0-9_])?\.)+(?:[a-zA-Z]{2,24}|xn--[a-zA-Z0-9-]+)(?![\w-])');
  static final _file = RegExp(r'\.(json|log|exe|dll|sys|dart|conf|yml|txt|dat|tmp|plist|service|pac|dmg|apk|gz)$', caseSensitive: false);

  String clean(String text) {
    var t = text;
    for (final s in secrets.toSet().toList()..sort((a, b) => b.length - a.length)) {
      if (s.length >= 4) t = t.replaceAll(s, '[removed]');
    }
    t = t
        .replaceAll(_email, '[email]')
        .replaceAllMapped(_home, (m) => '${m[1]}[user]')
        .replaceAll(_sid, '[user]')
        .replaceAll(_long, '[removed]')
        .replaceAll(_mac, '[mac]')
        .replaceAllMapped(_v6, (m) => RegExp(r'^\d{1,2}(:\d{2}){1,2}$').hasMatch(m[0]!) || m[0] == '::1' ? m[0]! : '[ipv6]');
    if (sites) return t;
    t = t.replaceAllMapped(_host, (m) {
      final h = m[0]!.toLowerCase();
      if (_file.hasMatch(h) || _ours.any((o) => h == o || h.endsWith('.$o'))) return m[0]!;
      return _names[h] ??= 'site-${_names.length + 1}';
    });
    return t.replaceAllMapped(_v4, (m) {
      final b = [for (var i = 1; i < 5; i++) int.parse(m[i]!)];
      if (b.any((x) => x > 255)) return m[0]!;
      // which local address says little, and it often is the clue; versions look like addresses too
      final local = b[0] == 10 || b[0] == 127 || b[0] == 0 || (b[0] == 192 && b[1] == 168) || (b[0] == 172 && b[1] >= 16 && b[1] < 32) || b[0] >= 224;
      final known = const ['1.1.1.1', '1.0.0.1', '8.8.8.8', '8.8.4.4', '9.9.9.9', '198.18.0.1', '198.18.0.2'].contains(m[0]) ||
          b[0] == 162 && b[1] == 159 || b[0] == 188 && b[1] == 114 || b[0] == 8 && const [6, 34, 35, 39, 47].contains(b[1]);
      return local || known ? m[0]! : _ips[m[0]!] ??= 'ip-${_ips.length + 1}';
    });
  }
}

/// The last [max] bytes of the log, from the start of a line.
String logTail(String? path, {int max = 300 * 1024}) {
  if (path == null) return '';
  String read(String p) {
    try {
      final f = File(p), n = f.lengthSync();
      final r = f.openSync()..setPositionSync(n > max ? n - max : 0);
      final text = utf8.decode(r.readSync(max), allowMalformed: true);
      r.closeSync();
      return n > max ? text.substring(text.indexOf('\n') + 1) : text;
    } catch (_) {
      return '';
    }
  }

  var t = read(path);
  if (t.length < max ~/ 4) t = read(path.replaceFirst(RegExp(r'\.log$'), '.1.log')) + t;
  if (t.length <= max) return t;
  final cut = t.substring(t.length - max);
  return cut.substring(cut.indexOf('\n') + 1);
}
