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

import '../socks.dart';

class TraceResult {
  final String colo, ip, warp;
  final int ms;
  TraceResult(this.colo, this.ip, this.warp, this.ms);
  Map<String, dynamic> toJson() => {'colo': colo, 'ip': ip, 'warp': warp, 'ms': ms};
}

/// Ask Cloudflare (https://1.1.1.1/cdn-cgi/trace, through the SOCKS proxy on [port]) where we
/// come out, and time requests on one kept-alive connection: the round trip to that data centre.
Future<TraceResult> trace(int port, {Duration timeout = const Duration(seconds: 8)}) async {
  final c = await Conn.open('1.1.1.1', 443, socksPort: port, tlsSni: 'one.one.one.one', timeout: timeout);
  try {
    final req = utf8.encode('GET /cdn-cgi/trace HTTP/1.1\r\nHost: one.one.one.one\r\nConnection: keep-alive\r\n\r\n');
    final times = <int>[];
    var info = <String, String>{};
    for (var i = 0; i < 4; i++) {
      final sw = Stopwatch()..start();
      c.write(req);
      final (_, _, body) = await c.readHttp(timeout);
      times.add(sw.elapsedMilliseconds);
      info = {
        for (final l in utf8.decode(body).split('\n'))
          if (l.contains('=')) l.substring(0, l.indexOf('=')): l.substring(l.indexOf('=') + 1),
      };
    }
    final rest = times.skip(1).toList()..sort();
    return TraceResult(info['colo'] ?? '?', info['ip'] ?? '?', info['warp'] ?? '?', rest.first);
  } finally {
    c.close();
  }
}
