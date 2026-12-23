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
import 'dart:typed_data';

/// A raw (optionally TLS) connection, optionally through a local SOCKS5 proxy, with simple
/// await-able reads. Built on RawSocket because only a native socket can be upgraded to TLS
/// after the SOCKS exchange.
class Conn {
  final RawSocket _raw;
  late StreamSubscription<RawSocketEvent> _sub;
  final _buf = BytesBuilder();
  Completer<void>? _wait;
  bool closed = false;
  Object? error;

  Conn._(this._raw) {
    _sub = _raw.listen(
      _onEvent,
      onError: (e) {
        error = e;
        _wake();
      },
      onDone: () {
        closed = true;
        _wake();
      },
    );
  }

  void _onEvent(RawSocketEvent ev) {
    if (ev == RawSocketEvent.read) {
      final d = _raw.read();
      if (d != null) _buf.add(d);
    } else if (ev == RawSocketEvent.readClosed || ev == RawSocketEvent.closed) {
      closed = true;
    }
    _wake();
  }

  void _wake() {
    final w = _wait;
    _wait = null;
    w?.complete();
  }

  static Future<Conn> open(
    String host,
    int port, {
    int? socksPort,
    String? tlsSni,
    bool verify = false,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final raw = await RawSocket.connect(socksPort != null ? '127.0.0.1' : host, socksPort ?? port, timeout: timeout);
    var c = Conn._(raw);
    try {
      if (socksPort != null) await c._socks(host, port, timeout);
      if (tlsSni != null) {
        // the server says nothing before our ClientHello, so nothing can be left over here
        if (c._buf.length > 0) throw const SocketException('unexpected data before TLS');
        final secure = await RawSecureSocket.secure(
          raw,
          subscription: c._sub,
          host: tlsSni,
          onBadCertificate: verify ? null : (_) => true,
        ).timeout(timeout);
        c = Conn._(secure);
      }
      return c;
    } catch (e) {
      raw.close();
      rethrow;
    }
  }

  Future<void> _socks(String host, int port, Duration timeout) async {
    write([5, 1, 0]);
    final hello = await read(2, timeout);
    if (hello[0] != 5 || hello[1] != 0) throw const SocketException('socks: no acceptable auth');
    final req = BytesBuilder()..add([5, 1, 0]);
    if (RegExp(r'^\d+\.\d+\.\d+\.\d+$').hasMatch(host)) {
      req.addByte(1);
      req.add(host.split('.').map(int.parse).toList());
    } else {
      req.addByte(3);
      req.addByte(host.length);
      req.add(host.codeUnits);
    }
    req.add([port >> 8, port & 0xFF]);
    write(req.toBytes());
    final head = await read(4, timeout);
    if (head[1] != 0) throw SocketException('socks: connect failed (${head[1]})');
    final rest = switch (head[3]) {
      1 => 6,
      4 => 18,
      _ => (await read(1, timeout))[0] + 2,
    };
    await read(rest, timeout);
  }

  void write(List<int> data) {
    var off = 0;
    var spins = 0;
    while (off < data.length) {
      final n = _raw.write(data, off);
      off += n;
      if (n == 0 && ++spins > 100000) throw const SocketException('write stalled');
    }
  }

  /// Sends all of [data], waiting whenever the connection is full.
  Future<void> send(List<int> data, [Duration timeout = const Duration(seconds: 60)]) async {
    final end = DateTime.now().add(timeout);
    var off = 0;
    while (off < data.length) {
      if (error != null) throw error!;
      if (closed) throw const SocketException('connection closed');
      final n = _raw.write(data, off);
      off += n;
      if (n > 0) continue;
      final left = end.difference(DateTime.now());
      if (left.isNegative) throw TimeoutException('send');
      _wait = Completer<void>();
      _raw.writeEventsEnabled = true;
      await _wait!.future.timeout(left, onTimeout: () {});
    }
  }

  /// Whatever has arrived, or null when nothing did in time.
  Future<Uint8List?> take(Duration timeout) async {
    if (_buf.length == 0) {
      if (error != null) throw error!;
      if (closed) throw const SocketException('connection closed');
      _wait = Completer<void>();
      await _wait!.future.timeout(timeout, onTimeout: () {});
    }
    return _buf.length == 0 ? null : _buf.takeBytes();
  }

  /// Send [n] zeros, no faster than the connection takes them. False when [until] came first.
  Future<bool> pour(int n, DateTime until) async {
    final block = Uint8List(64 * 1024);
    while (n > 0) {
      if (error != null) throw error!;
      if (closed) throw const SocketException('connection closed');
      final sent = _raw.write(block, 0, n < block.length ? n : block.length);
      n -= sent;
      if (sent > 0) continue;
      final left = until.difference(DateTime.now());
      if (left.isNegative) return false;
      _wait = Completer<void>();
      _raw.writeEventsEnabled = true;
      await _wait!.future.timeout(left, onTimeout: () {});
    }
    return true;
  }

  /// Exactly [n] bytes.
  Future<Uint8List> read(int n, [Duration timeout = const Duration(seconds: 8)]) async {
    final end = DateTime.now().add(timeout);
    while (_buf.length < n) {
      if (error != null) throw error!;
      if (closed) throw const SocketException('connection closed');
      final left = end.difference(DateTime.now());
      if (left.isNegative) throw TimeoutException('read');
      _wait = Completer<void>();
      await _wait!.future.timeout(left, onTimeout: () {});
    }
    final all = _buf.takeBytes();
    _buf.add(all.sublist(n));
    return all.sublist(0, n);
  }

  /// One HTTP/1.1 response: (status, headers, body). Handles Content-Length and chunked bodies.
  Future<(int, Map<String, String>, Uint8List)> readHttp([Duration timeout = const Duration(seconds: 10)]) async {
    final end = DateTime.now().add(timeout);
    Future<void> more() async {
      if (error != null) throw error!;
      if (closed) throw const SocketException('connection closed');
      final left = end.difference(DateTime.now());
      if (left.isNegative) throw TimeoutException('http');
      _wait = Completer<void>();
      await _wait!.future.timeout(left, onTimeout: () {});
    }

    int headEnd() {
      final b = _buf.toBytes();
      for (var i = 0; i + 3 < b.length; i++) {
        if (b[i] == 13 && b[i + 1] == 10 && b[i + 2] == 13 && b[i + 3] == 10) return i;
      }
      return -1;
    }

    var he = headEnd();
    while (he < 0) {
      await more();
      he = headEnd();
    }
    final head = await read(he + 4, timeout);
    final lines = String.fromCharCodes(head).split('\r\n');
    final status = int.tryParse(lines.first.split(' ').elementAtOrNull(1) ?? '') ?? 0;
    final headers = <String, String>{};
    for (final l in lines.skip(1)) {
      final i = l.indexOf(':');
      if (i > 0) headers[l.substring(0, i).trim().toLowerCase()] = l.substring(i + 1).trim();
    }
    final body = BytesBuilder();
    if (headers['transfer-encoding']?.toLowerCase().contains('chunked') ?? false) {
      while (true) {
        var line = '';
        while (!line.endsWith('\r\n')) {
          line += String.fromCharCode((await read(1, end.difference(DateTime.now())))[0]);
        }
        final size = int.parse(line.trim().split(';').first, radix: 16);
        if (size == 0) {
          await read(2, end.difference(DateTime.now()));
          break;
        }
        body.add(await read(size, end.difference(DateTime.now())));
        await read(2, end.difference(DateTime.now()));
      }
    } else if (headers['content-length'] != null) {
      body.add(await read(int.parse(headers['content-length']!), end.difference(DateTime.now())));
    } else {
      while (!closed && error == null && DateTime.now().isBefore(end)) {
        await more().catchError((_) {});
      }
      body.add(_buf.takeBytes());
    }
    return (status, headers, body.toBytes());
  }

  void close() {
    _sub.cancel();
    _raw.close();
  }
}
