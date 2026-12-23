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
import 'dart:typed_data';

import '../log.dart';

/// Lets a console, a TV or another computer on the same network use this device's connection: one
/// port that speaks HTTP proxy and SOCKS5. A device has to be allowed first, and none can reach this
/// device itself or anything else on the local network through it.
class Share {
  final int port;
  final Set<String> allowed;

  /// The local SOCKS port everything goes through, or null to go straight out.
  int? through;
  Share({required this.port, required this.allowed, this.through});

  final _servers = <ServerSocket>[];
  final _open = <Socket>{};
  final asking = <String, DateTime>{}; // turned away lately
  final used = <String, int>{}; // bytes each device got

  /// [on]: only for tests, the addresses to listen on instead of the local network's.
  Future<void> start({List<InternetAddress>? on}) async {
    for (final a in on ?? await localAddresses()) {
      try {
        final s = await ServerSocket.bind(a, port);
        _servers.add(s);
        s.listen((c) => _serve(c).catchError((Object _) {}).whenComplete(() => _drop(c)), onError: (Object _) {});
      } catch (e) {
        Log.add('share', 'could not listen on ${a.address}:$port: $e');
      }
    }
    if (_servers.isEmpty) throw StateError('No local network to share on, or port $port is taken');
    Log.add('share', 'sharing on port $port');
  }

  List<String> get addresses => [for (final s in _servers) s.address.address];

  Future<void> stop() async {
    for (final s in _servers) {
      await s.close();
    }
    _servers.clear();
    for (final s in _open.toList()) {
      s.destroy();
    }
    _open.clear();
  }

  static final _virtual = RegExp(r'^(lo|utun|tun|tap|wg|awdl|llw|docker|br-|virbr|veth|zt|tailscale|vEthernet|xray)', caseSensitive: false);

  static Future<List<InternetAddress>> localAddresses() async => [
    for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4))
      if (!_virtual.hasMatch(i.name))
        for (final a in i.addresses)
          if (isLocal(a) && !a.isLoopback && !a.address.startsWith('172.19.0.') && !a.address.startsWith('198.18.')) a,
  ];

  static bool isLocal(InternetAddress a) {
    var b = a.rawAddress;
    if (b.length == 16) {
      // an IPv4 address in IPv6 clothes
      final mapped = b.take(10).every((x) => x == 0) && b[10] == 0xFF && b[11] == 0xFF;
      if (!mapped) return a.isLoopback || a.isLinkLocal || a.isMulticast || (b[0] & 0xFE) == 0xFC || b.every((x) => x == 0);
      b = b.sublist(12);
    }
    return b[0] == 0 ||
        b[0] == 10 ||
        b[0] == 127 ||
        (b[0] == 172 && (b[1] & 0xF0) == 16) ||
        (b[0] == 192 && b[1] == 168) ||
        (b[0] == 169 && b[1] == 254) ||
        (b[0] == 100 && (b[1] & 0xC0) == 64) ||
        (b[0] == 198 && (b[1] & 0xFE) == 18) ||
        b[0] >= 224;
  }

  void _drop(Socket s) {
    _open.remove(s);
    s.destroy();
  }

  Future<void> _serve(Socket c) async {
    _open.add(c);
    c.setOption(SocketOption.tcpNoDelay, true);
    c.done.catchError((Object _) => c);
    final who = c.remoteAddress.address;
    final r = _Reader(c);
    final first = await r.byte();
    if (first == null) return;
    final ok = allowed.contains(who);
    if (!ok) {
      if (asking.length > 50) asking.clear();
      if (asking[who] == null) Log.add('share', '$who wants to use the shared connection');
      asking[who] = DateTime.now();
    }
    if (first == 5) return ok ? _socks(c, r, who) : null;
    if (first < 0x41 || first > 0x5A) return; // not the start of an HTTP request
    await _http(c, r, who, ok, first);
  }

  // ------------------------------------------------------------ SOCKS5

  Future<void> _socks(Socket c, _Reader r, String who) async {
    final n = await r.byte();
    if (n == null || await r.exactly(n) == null) return;
    c.add([5, 0]);
    final head = await r.exactly(4);
    if (head == null || head[0] != 5) return;
    String host;
    switch (head[3]) {
      case 1 || 4:
        final a = await r.exactly(head[3] == 1 ? 4 : 16);
        if (a == null) return;
        host = InternetAddress.fromRawAddress(a).address;
      case 3:
        final len = await r.byte();
        final name = len == null ? null : await r.exactly(len);
        if (name == null) return;
        host = utf8.decode(name, allowMalformed: true);
      default:
        return;
    }
    final p = await r.exactly(2);
    if (p == null) return;
    void answer(int code) => c.add([5, code, 0, 1, 0, 0, 0, 0, 0, 0]);
    if (head[1] != 1) return answer(7);
    final up = await _connect(host, (p[0] << 8) | p[1]);
    answer(up == null ? 5 : 0);
    if (up == null) return c.flush();
    await _pipe(c, r, up, who);
  }

  // ------------------------------------------------------------ HTTP

  Future<void> _http(Socket c, _Reader r, String who, bool ok, int first) async {
    final head = await r.head(first);
    if (head == null) return;
    final lines = head.split('\r\n');
    final parts = lines.first.split(' ');
    if (parts.length != 3) return;
    final [method, target, version] = parts;

    Future<void> page(String status, String type, String body) async {
      final b = utf8.encode(body);
      c.write('HTTP/1.1 $status\r\nContent-Type: $type\r\nContent-Length: ${b.length}\r\nConnection: close\r\n\r\n');
      c.add(b);
      await c.flush();
      await c.close();
    }

    if (!ok) {
      return page('403 Forbidden', 'text/plain; charset=utf-8',
          'OpenAir: this device ($who) isn\'t allowed yet. Allow it in OpenAir under Advanced, Share with other devices.\n');
    }
    if (method != 'CONNECT' && target.startsWith('/')) {
      final at = '${c.address.address}:$port';
      if (target == '/proxy.pac') {
        return page('200 OK', 'application/x-ns-proxy-autoconfig',
            'function FindProxyForURL(url, host) {\n  if (isPlainHostName(host) || isInNet(host, "10.0.0.0", "255.0.0.0") || '
            'isInNet(host, "172.16.0.0", "255.240.0.0") || isInNet(host, "192.168.0.0", "255.255.0.0")) return "DIRECT";\n'
            '  return "PROXY $at";\n}\n');
      }
      return page('200 OK', 'text/plain; charset=utf-8', 'OpenAir is sharing its connection here. Use $at as the proxy.\n');
    }

    final uri = Uri.tryParse(method == 'CONNECT' ? 'https://$target' : target);
    if (uri == null || uri.host.isEmpty || (method != 'CONNECT' && !uri.isScheme('http'))) return page('400 Bad Request', 'text/plain', '');
    final up = await _connect(uri.host, uri.hasPort || method != 'CONNECT' ? uri.port : 443);
    if (up == null) return page('502 Bad Gateway', 'text/plain', 'OpenAir could not reach ${uri.host}\n');
    if (method == 'CONNECT') {
      c.write('HTTP/1.1 200 OK\r\n\r\n');
    } else {
      // one request a connection: the next may be for another site
      final path = '${uri.path.isEmpty ? '/' : uri.path}${uri.hasQuery ? '?${uri.query}' : ''}';
      final keep = lines.skip(1).where((l) => l.isNotEmpty && !RegExp(r'^(proxy-|connection:)', caseSensitive: false).hasMatch(l));
      up.write('$method $path $version\r\n${keep.map((l) => '$l\r\n').join()}Connection: close\r\n\r\n');
    }
    await _pipe(c, r, up, who);
  }

  // ------------------------------------------------------------ out

  Future<Socket?> _connect(String host, int to) async {
    Socket? s;
    try {
      var ip = InternetAddress.tryParse(host);
      if (ip == null) {
        if (host == 'localhost' || host.endsWith('.local') || host.endsWith('.localhost') || !host.contains('.')) return null;
        // the name's own address decides: a public name can point into the local network
        final all = await InternetAddress.lookup(host).timeout(const Duration(seconds: 8));
        if (all.any(isLocal)) return null;
        ip = all.where((a) => a.type == InternetAddressType.IPv4).firstOrNull ?? all.first;
      }
      if (isLocal(ip)) return null;
      final p = through;
      if (p == null) {
        s = await Socket.connect(ip, to, timeout: const Duration(seconds: 12));
      } else {
        s = await Socket.connect('127.0.0.1', p, timeout: const Duration(seconds: 3));
      }
      s.setOption(SocketOption.tcpNoDelay, true);
      _open.add(s);
      s.done.catchError((Object _) => s!);
      if (p != null) {
        final r = _readers[s] = _Reader(s);
        final v6 = ip.type == InternetAddressType.IPv6;
        s.add([5, 1, 0]);
        if ((await r.exactly(2))?[1] != 0) throw const SocketException('refused');
        // the address that was checked, not the name: looked up again it could be another
        s.add([5, 1, 0, v6 ? 4 : 1, ...ip.rawAddress, to >> 8, to & 0xFF]);
        final head = await r.exactly(4, const Duration(seconds: 20));
        if (head == null || head[1] != 0) throw const SocketException('could not connect');
        final rest = switch (head[3]) { 1 => 6, 4 => 18, _ => (await r.byte() ?? 0) + 2 };
        if (await r.exactly(rest) == null) throw const SocketException('closed');
      } else {
        _readers[s] = _Reader(s);
      }
      return s;
    } catch (_) {
      if (s != null) _drop(s);
      return null;
    }
  }

  final _readers = Expando<_Reader>();

  Future<void> _pipe(Socket c, _Reader fromC, Socket up, String who) async {
    final fromUp = _readers[up]!;
    Future<void> copy(_Reader from, Socket to, bool down) async {
      while (true) {
        final d = await from.some();
        if (d == null) break;
        if (down) used[who] = (used[who] ?? 0) + d.length;
        to.add(d);
        await to.flush();
      }
      await to.close();
    }

    try {
      await Future.wait([copy(fromC, up, false), copy(fromUp, c, true)], eagerError: true);
    } finally {
      _drop(up);
    }
  }

  Map<String, dynamic> toJson() => {
    'addresses': addresses,
    'port': port,
    'asking': [for (final e in asking.entries) if (!allowed.contains(e.key)) {'ip': e.key, 'at': e.value.toIso8601String()}],
    'used': used,
  };
}

class _Reader {
  final StreamIterator<Uint8List> _in;
  Uint8List _have = Uint8List(0);
  _Reader(Socket s) : _in = StreamIterator(s);

  Future<bool> _more(Duration? timeout) async {
    final next = _in.moveNext();
    final got = timeout == null ? await next : await next.timeout(timeout, onTimeout: () => false);
    if (got) _have = _have.isEmpty ? _in.current : Uint8List.fromList([..._have, ..._in.current]);
    return got;
  }

  Future<Uint8List?> exactly(int n, [Duration timeout = const Duration(seconds: 10)]) async {
    while (_have.length < n) {
      if (!await _more(timeout)) return null;
    }
    final d = Uint8List.sublistView(_have, 0, n);
    _have = Uint8List.sublistView(_have, n);
    return d;
  }

  Future<int?> byte() async => (await exactly(1))?[0];

  /// An HTTP head without its last blank line, given its [first] byte.
  Future<String?> head(int first) async {
    for (var from = 0; ; ) {
      for (var i = from; i + 3 < _have.length; i++) {
        if (_have[i] == 13 && _have[i + 1] == 10 && _have[i + 2] == 13 && _have[i + 3] == 10) {
          final text = String.fromCharCodes([first, ..._have.take(i)]);
          _have = Uint8List.sublistView(_have, i + 4);
          return text;
        }
      }
      if (_have.length > 32768) return null;
      from = _have.length > 3 ? _have.length - 3 : 0;
      if (!await _more(const Duration(seconds: 15))) return null;
    }
  }

  Future<Uint8List?> some() async {
    if (_have.isEmpty && !await _more(null)) return null;
    final d = _have;
    _have = Uint8List(0);
    return d;
  }
}
