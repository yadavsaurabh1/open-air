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
  final _cache = <String, (DateTime, Uint8List)>{};
  int answered = 0;

  DnsServer({this.host = '127.0.0.1', required this.port, required this.doh, this.fixer});

  static const maxUdp = 1232; // bigger answers: tell the client to retry over TCP

  Future<void> start() async {
    _udp = await RawDatagramSocket.bind(host, port);
    _udp!.listen((ev) {
      if (ev != RawSocketEvent.read) return;
      final d = _udp!.receive();
      if (d == null) return;
      _answer(d.data).then((a) {
        if (a.length > maxUdp) a = errorReply(d.data, code: 0, truncated: true);
        _udp?.send(a, d.address, d.port);
      });
    });
    _tcp = await ServerSocket.bind(host, port);
    _tcp!.listen(_serveTcp);
    Log.add('dns', 'listening on $host:$port');
  }

  void _serveTcp(Socket c) {
    final buf = BytesBuilder();
    c.listen(
      (chunk) async {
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
      },
      onError: (_) => c.destroy(),
      onDone: () => c.destroy(),
      cancelOnError: true,
    );
  }

  Future<Uint8List> _answer(Uint8List q) async {
    if (q.length < 12) return errorReply(Uint8List(12));
    final key = String.fromCharCodes(q.sublist(2));
    final hit = _cache[key];
    if (hit != null && hit.$1.isAfter(DateTime.now())) {
      final a = Uint8List.fromList(hit.$2);
      a[0] = q[0];
      a[1] = q[1];
      return a;
    }
    try {
      var (a, _) = await doh.resolve(q);
      answered++;
      if (fixer != null) {
        try {
          final (name, type) = question(q);
          a = await fixer!.fix(a, name, type);
        } catch (_) {}
      }
      final ttls = records(a).map((r) => r.ttl).toList();
      final ttl = rcode(a) == 3 || ttls.isEmpty ? 30 : min(ttls.reduce(min), 300);
      if (ttl > 0) {
        if (_cache.length > 5000) _cache.clear();
        _cache[key] = (DateTime.now().add(Duration(seconds: ttl)), a);
      }
      return a;
    } catch (e) {
      return errorReply(q);
    }
  }

  void clearCache() => _cache.clear();

  Future<void> stop() async {
    _udp?.close();
    await _tcp?.close();
    _udp = null;
    _tcp = null;
  }
}
