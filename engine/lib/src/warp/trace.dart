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
