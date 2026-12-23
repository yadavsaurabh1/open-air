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
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../log.dart';
import 'doh.dart';
import 'fixer.dart';
import 'message.dart';

/// A local DNS server (UDP and TCP) that answers through DoH and, optionally, the [Fixer].
class DnsServer {
  final String host;
  final int port;
  final Doh doh;
  final Fixer? fixer;
  RawDatagramSocket? _udp;
  ServerSocket? _tcp;
  bool _stopped = false;
  final _cache = <String, (DateTime, Uint8List)>{};
  int answered = 0;

  /// Set when nothing can carry IPv6 (Windows with the tunnel on): IPv6 lookups get an empty
  /// answer, so programs use IPv4 instead of trying an address that goes nowhere.
  bool ipv4Only = false;

  /// Names a rule is about. Their HTTPS records are left out: with one, a browser hides the site's name
  /// from the rule or goes over QUIC.
  bool Function(String name)? ruled;

  DnsServer({this.host = '127.0.0.1', required this.port, required this.doh, this.fixer}) {
    fixer?.onChange = clearCache;
  }

  static const maxUdp = 1232; // bigger answers: tell the client to retry over TCP

  Future<void> start() async {
    _stopped = false;
    await _bindUdp();
    try {
      _tcp = await ServerSocket.bind(host, port);
    } catch (_) {
      await stop();
      rethrow;
    }
    _tcp!.listen(_serveTcp);
    Log.add('dns', 'listening on $host:$port');
  }

  // a failed send or receive closes a UDP socket for good, so open a new one in its place
  Future<void> _bindUdp() async {
    final s = await RawDatagramSocket.bind(host, port);
    _udp = s;
    s.listen(
      (ev) {
        if (ev != RawSocketEvent.read) return;
        final d = s.receive();
        if (d == null) return;
        _answer(d.data)
            .then((a) {
              if (a.length > maxUdp) a = errorReply(d.data, code: 0, truncated: true);
              _udp?.send(a, d.address, d.port);
            })
            .catchError((_) {});
      },
      onError: (e) => Log.add('dns', 'UDP: $e'),
      onDone: () {
        if (_udp == s) _reopen();
      },
    );
  }

  void _reopen() {
    _udp = null;
    if (_stopped) return;
    Timer(const Duration(seconds: 1), () async {
      if (_stopped || _udp != null) return;
      try {
        await _bindUdp();
        Log.add('dns', 'reopened the UDP socket');
      } catch (e) {
        Log.add('dns', 'could not reopen the UDP socket: $e');
        _reopen();
      }
    });
  }

  void _serveTcp(Socket c) {
    final buf = BytesBuilder();
    var queue = Future<void>.value();
    Timer? idle;
    void close() {
      idle?.cancel();
      c.destroy();
    }

    // one chunk at a time, so a query split across chunks is put back together in order
    Future<void> serve(Uint8List chunk) async {
      buf.add(chunk);
      var data = buf.takeBytes();
      while (data.length >= 2) {
        final n = (data[0] << 8) | data[1];
        if (data.length < 2 + n) break;
        final q = Uint8List.fromList(data.sublist(2, 2 + n));
        data = data.sublist(2 + n);
        final a = await _answer(q);
        c.add([a.length >> 8, a.length & 0xFF, ...a]);
      }
      buf.add(data);
    }

    c.listen(
      (chunk) {
        idle?.cancel();
        idle = Timer(const Duration(seconds: 30), close);
        queue = queue.then((_) => serve(chunk)).catchError((_) => close());
      },
      onError: (_) => close(),
      onDone: () => queue.whenComplete(close),
      cancelOnError: true,
    );
  }

  /// How long past its TTL an answer is still handed out while a fresh one is fetched. Looking a
  /// name up again can take a second; the addresses behind it rarely change in that time.
  static const staleFor = Duration(hours: 6);
  static const staleTtl = 30;

  final _refreshing = <String>{};

  Future<Uint8List> _answer(Uint8List q) async {
    if (q.length < 12) return errorReply(Uint8List(12));
    if (ipv4Only && _asksIpv6(q)) return errorReply(q, code: 0);
    if (ruled != null && _asksRuled(q)) return errorReply(q, code: 0);
    final key = String.fromCharCodes(q.sublist(2));
    final hit = _cache[key];
    final now = DateTime.now();
    if (hit != null && hit.$1.isAfter(now.subtract(staleFor))) {
      final a = Uint8List.fromList(hit.$2);
      a[0] = q[0];
      a[1] = q[1];
      if (hit.$1.isAfter(now)) return a;
      if (_refreshing.add(key)) _lookUp(q, key).whenComplete(() => _refreshing.remove(key)).ignore();
      return _withTtl(a, staleTtl);
    }
    try {
      return await _lookUp(q, key);
    } catch (e) {
      return errorReply(q);
    }
  }

  Future<Uint8List> _lookUp(Uint8List q, String key) async {
    var (a, _) = await doh.resolve(q);
    answered++;
    var unsure = false;
    if (fixer != null) {
      try {
        final (name, type) = question(q);
        a = await fixer!.fix(a, name, type);
        unsure = fixer!.unsure(name);
      } catch (_) {}
    }
    final ttls = records(a).where((r) => r.type != 41).map((r) => r.ttl).toList();
    var ttl = rcode(a) == 3 || ttls.isEmpty ? 30 : min(ttls.reduce(min), 300);
    if (unsure) {
      ttl = min(ttl, 5);
      a = _withTtl(a, ttl);
    }
    if (ttl > 0 && (rcode(a) == 0 || rcode(a) == 3)) {
      if (_cache.length > 5000) _cache.clear();
      _cache[key] = (DateTime.now().add(Duration(seconds: ttl)), a);
    }
    return a;
  }

  static Uint8List _withTtl(Uint8List a, int ttl) {
    try {
      for (final r in records(a)) {
        if (r.type == 41) continue;
        final at = r.offset - 6;
        a.setRange(at, at + 4, [ttl >> 24 & 255, ttl >> 16 & 255, ttl >> 8 & 255, ttl & 255]);
      }
    } catch (_) {}
    return a;
  }

  static bool _asksIpv6(Uint8List q) {
    try {
      return question(q).$2 == 28;
    } catch (_) {
      return false;
    }
  }

  bool _asksRuled(Uint8List q) {
    try {
      final (name, type) = question(q);
      return (type == 64 || type == 65) && ruled!(name.toLowerCase());
    } catch (_) {
      return false;
    }
  }

  void clearCache() => _cache.clear();

  Future<void> stop() async {
    _stopped = true;
    _udp?.close();
    await _tcp?.close();
    _udp = null;
    _tcp = null;
  }
}
