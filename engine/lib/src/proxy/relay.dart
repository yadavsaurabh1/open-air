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

import '../dns/probe.dart' show directSource;
import '../log.dart';

/// The WARP backup on Windows and Linux, where Unblock works on packets and there is no proxy of
/// its own to decide. A SOCKS5 proxy the system points at: each connection goes out directly first
/// (the packet helper disguises it), and when that fails the same first message goes through WARP.
/// The rules are the ones openair-divert's proxy follows on macOS and Android (divert/proxy.c);
/// tools/test_relay.py checks both.
class Relay {
  final int port;
  final (String, int)? warp;

  /// Tests only: a SOCKS proxy standing in for the direct path.
  final (String, int)? direct;
  final String? memoFile;
  final Duration stall;

  Relay({required this.port, this.warp, this.direct, this.memoFile, this.stall = const Duration(seconds: 10)});

  static const _short = Duration(minutes: 30);
  static const _long = Duration(hours: 24);

  ServerSocket? _server;
  final _memo = <String, DateTime>{};
  final _open = <Socket>{};

  Future<void> start() async {
    _load();
    final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    _server = s;
    s.listen((c) {
      _serve(c).catchError((Object _) {});
    }, onError: (Object _) {});
  }

  Future<void> stop() async {
    await _server?.close();
    _server = null;
    for (final s in _open.toList()) {
      s.destroy();
    }
    _open.clear();
  }

  // ------------------------------------------------------------ what needed WARP before

  String? _portKey(int port) => port == 80 || port == 443 ? null : ':$port';

  bool _has(String key) {
    final until = _memo[key];
    final now = DateTime.now();
    if (until == null || !until.isAfter(now)) return false;
    // a day-long entry still in use stays: going back to Unblock would cost the app another failure
    final left = until.difference(now);
    if (left > _short && left < _long - const Duration(hours: 1)) {
      _memo[key] = now.add(_long);
      _save();
    }
    return true;
  }

  bool _remembered(String host, int port) {
    final p = _portKey(port);
    return _has(host) || (p != null && _has(p));
  }

  void _remember(String host, int port, Duration? how) {
    if (how == null) {
      if (_memo.remove(host) == null) return;
    } else {
      final until = DateTime.now().add(how);
      _memo[host] = until;
      final p = _portKey(port);
      if (how == _long && p != null) _memo[p] = until;
    }
    _save();
  }

  void _save() {
    final path = memoFile;
    if (path == null) return;
    final now = DateTime.now();
    _memo.removeWhere((_, until) => !until.isAfter(now));
    try {
      final tmp = File('$path.new');
      tmp.writeAsStringSync([for (final e in _memo.entries) '${e.value.millisecondsSinceEpoch ~/ 1000} ${e.key}\n'].join());
      tmp.renameSync(path);
    } catch (_) {}
  }

  void _load() {
    final path = memoFile;
    if (path == null) return;
    try {
      final now = DateTime.now();
      for (final line in File(path).readAsLinesSync()) {
        final at = line.indexOf(' ');
        final secs = at > 0 ? int.tryParse(line.substring(0, at)) : null;
        if (secs == null || at + 1 >= line.length) continue;
        final until = DateTime.fromMillisecondsSinceEpoch(secs * 1000);
        if (until.isAfter(now)) _memo[line.substring(at + 1)] = until;
      }
    } catch (_) {}
  }

  // ------------------------------------------------------------ connecting

  static bool _local(String host) {
    final a = InternetAddress.tryParse(host);
    if (a == null) return host == 'localhost' || host.endsWith('.local');
    if (a.type != InternetAddressType.IPv4) return a.isLoopback || a.isLinkLocal;
    final b = a.rawAddress;
    return b[0] == 10 ||
        b[0] == 127 ||
        (b[0] == 172 && (b[1] & 0xF0) == 16) ||
        (b[0] == 192 && b[1] == 168) ||
        (b[0] == 169 && b[1] == 254) ||
        (b[0] == 100 && (b[1] & 0xC0) == 64) ||
        (b[0] == 198 && (b[1] & 0xFE) == 18) ||
        b[0] >= 224;
  }

  /// The connection, or null and whether a direct attempt failed because the name didn't resolve:
  /// then the network or DNS is down, which says nothing about the filter.
  Future<(_Side?, bool)> _connect(bool viaWarp, String host, int port) async {
    final through = viaWarp ? warp : direct;
    Socket? s;
    try {
      if (through == null) {
        // with a backup waiting, long enough for one lost SYN to be sent again and no longer
        s = await Socket.connect(host, port, sourceAddress: directSource, timeout: Duration(milliseconds: warp != null ? 2000 : 10000));
        s.setOption(SocketOption.tcpNoDelay, true);
        return (_track(s), false);
      }
      s = await Socket.connect(through.$1, through.$2, timeout: const Duration(seconds: 5));
      s.setOption(SocketOption.tcpNoDelay, true);
      final side = _track(s);
      final name = utf8.encode(host);
      s.add([5, 1, 0]);
      s.add([5, 1, 0, 3, name.length, ...name, port >> 8, port & 0xFF]);
      final hello = await side.exactly(2, const Duration(seconds: 5));
      if (hello == null || hello[1] != 0) throw const SocketException('proxy refused');
      final head = await side.exactly(4, const Duration(seconds: 15));
      if (head == null || head[1] != 0) throw const SocketException('proxy could not connect');
      final rest = switch (head[3]) {
        1 => 6,
        4 => 18,
        _ => ((await side.exactly(1, const Duration(seconds: 5)))?[0] ?? 0) + 2,
      };
      if (await side.exactly(rest, const Duration(seconds: 5)) == null) throw const SocketException('proxy closed');
      return (side, false);
    } catch (e) {
      if (s != null) _drop(s);
      return (null, through == null && e is SocketException && e.message.contains('host lookup'));
    }
  }

  _Side _track(Socket s) {
    _open.add(s);
    return _Side(s);
  }

  void _drop(Socket s) {
    _open.remove(s);
    s.destroy();
  }

  static bool _isHello(Uint8List d) => d.length >= 6 && d[0] == 0x16 && d[1] == 0x03 && d[5] == 0x01;

  static bool _isHttp(Uint8List d) {
    const verbs = ['GET ', 'POST ', 'HEAD ', 'PUT ', 'DELETE ', 'OPTIONS ', 'PATCH ', 'CONNECT '];
    final start = String.fromCharCodes(d.take(8));
    return verbs.any(start.startsWith);
  }

  static final _blockPage = ascii.encode('Web Page Blocked');

  static bool _good(Uint8List first, Uint8List? ans) {
    if (ans == null || ans.isEmpty) return false;
    if (_isHello(first)) return ans.length >= 2 && ans[0] == 0x16 && ans[1] == 0x03;
    outer:
    for (var i = 0; i + _blockPage.length <= ans.length; i++) {
      for (var j = 0; j < _blockPage.length; j++) {
        if (ans[i + j] != _blockPage[j]) continue outer;
      }
      return false;
    }
    return true;
  }

  /// Sends the first message and waits for the server's first answer. The answer, or null with
  /// [_Side.why] saying how it ended.
  Future<Uint8List?> _tryFirst(bool viaWarp, _Side up, Uint8List first) async {
    up.send(first);
    final wait = _isHello(first)
        ? const Duration(seconds: 5)
        : viaWarp || _isHttp(first)
        ? null
        : stall;
    await up.ready(wait);
    return up.take();
  }

  static String _name(bool viaWarp) => viaWarp ? 'WARP' : 'Unblock';

  // ------------------------------------------------------------ one connection

  Future<void> _serve(Socket socket) async {
    socket.setOption(SocketOption.tcpNoDelay, true);
    final c = _track(socket);
    _Side? up;
    try {
      const wait = Duration(seconds: 10);
      final version = await c.exactly(1, wait);
      if (version == null) return;
      String host;
      final int port;
      // Windows speaks SOCKS4 to its system proxy, everything else SOCKS5
      final v4 = version[0] == 4;
      if (v4) {
        final head = await c.exactly(7, wait);
        if (head == null || head[0] != 1) return;
        port = (head[1] << 8) | head[2];
        host = InternetAddress.fromRawAddress(Uint8List.sublistView(head, 3, 7)).address;
        if (await _untilNul(c) == null) return;
        if (head[3] == 0 && head[4] == 0 && head[5] == 0 && head[6] != 0) {
          final name = await _untilNul(c);
          if (name == null) return;
          host = name;
        }
      } else {
        if (version[0] != 5) return;
        final n = await c.exactly(1, wait);
        if (n == null || await c.exactly(n[0], wait) == null) return;
        c.send([5, 0]);
        final head = await c.exactly(4, wait);
        if (head == null) return;
        switch (head[3]) {
          case 1:
            final a = await c.exactly(4, wait);
            if (a == null) return;
            host = InternetAddress.fromRawAddress(a).address;
          case 4:
            final a = await c.exactly(16, wait);
            if (a == null) return;
            host = InternetAddress.fromRawAddress(a).address;
          case 3:
            final n = await c.exactly(1, wait);
            final a = n == null ? null : await c.exactly(n[0], wait);
            if (a == null) return;
            host = utf8.decode(a, allowMalformed: true);
          default:
            return;
        }
        final p = await c.exactly(2, wait);
        if (p == null) return;
        port = (p[0] << 8) | p[1];
        if (head[1] != 1) {
          c.send([5, 7, 0, 1, 0, 0, 0, 0, 0, 0]);
          await c.flush();
          return;
        }
      }
      void answer(bool ok) => c.send(v4 ? [0, ok ? 0x5A : 0x5B, 0, 0, 0, 0, 0, 0] : [5, ok ? 0 : 5, 0, 1, 0, 0, 0, 0, 0, 0]);

      final fallback = warp != null && !_local(host);
      var viaWarp = fallback && _remembered(host, port);
      var tries = 1;
      bool noName;
      (up, noName) = await _connect(viaWarp, host, port);
      if (up == null && fallback) {
        Log.add('proxy', '$host:$port: ${_name(viaWarp)} did not connect, trying ${_name(!viaWarp)}');
        viaWarp = !viaWarp;
        tries = 2;
        (up, _) = await _connect(viaWarp, host, port);
      }
      if (up == null) {
        Log.add('proxy', 'could not connect to $host:$port');
        answer(false);
        await c.flush();
        return;
      }
      answer(true);

      // a ClientHello arrives at once; on a protocol where the server speaks first, just relay
      await Future.any([c.ready(const Duration(seconds: 3)), up.ready(null)]);
      if (!c.has || up.has || up.ended) {
        await _pipe(c, up);
        return;
      }
      var first = c.take()!;
      // a ClientHello too big for one packet (the post-quantum ones are) can arrive in pieces: the
      // server answers nothing until it has all of it
      if (_isHello(first)) {
        final want = 5 + ((first[3] << 8) | first[4]);
        while (first.length < want && first.length < 16384) {
          await c.ready(const Duration(seconds: 2));
          final more = c.take();
          if (more == null) break;
          first = Uint8List.fromList([...first, ...more]);
        }
      }
      if (!fallback) {
        up.send(first);
        await _pipe(c, up);
        return;
      }

      var ans = await _tryFirst(viaWarp, up, first);
      var good = _good(first, ans);
      if (!good && tries == 1) {
        final how = ans != null
            ? "not the server's answer"
            : up.why == 'closed'
            ? 'closed'
            : 'reset or no answer';
        Log.add('proxy', '$host:$port: ${_name(viaWarp)} failed ($how), trying ${_name(!viaWarp)}');
        _drop(up.socket);
        viaWarp = !viaWarp;
        tries = 2;
        (up, _) = await _connect(viaWarp, host, port);
        if (up == null) return;
        ans = await _tryFirst(viaWarp, up, first);
        good = _good(first, ans);
      }
      if (good && tries == 2 && !noName) _remember(host, port, viaWarp ? _short : null);
      if (ans == null || ans.isEmpty) return;
      c.send(ans);

      // a connection the filter cuts once it's under way can't be moved, but the next one can. TLS
      // is left out of the stall watch: its clients send things nobody answers.
      final since = DateTime.now();
      final watch = !viaWarp && !_isHello(first);
      final (cut, got) = await _pipe(
        c,
        up,
        onStall: !watch
            ? null
            : () {
                Log.add('proxy', '$host:$port: no answer on Unblock for ${stall.inSeconds} s, sending it through WARP next time');
                _remember(host, port, _long);
              },
      );
      if (cut && !viaWarp && DateTime.now().difference(since) < const Duration(seconds: 20) && got + ans.length < (1 << 20)) {
        Log.add('proxy', '$host:$port: cut off early on Unblock, sending it through WARP next time');
        _remember(host, port, _long);
      }
    } finally {
      _drop(socket);
      if (up != null) _drop(up.socket);
    }
  }

  static Future<String?> _untilNul(_Side c) async {
    final out = <int>[];
    while (out.length < 256) {
      final b = await c.exactly(1, const Duration(seconds: 10));
      if (b == null) return null;
      if (b[0] == 0) return utf8.decode(out, allowMalformed: true);
      out.add(b[0]);
    }
    return null;
  }

  /// Copies both ways until both sides are done. Whether the server's side broke off with a reset,
  /// and how much it sent. With [onStall], called once when something the app sent goes [stall]
  /// without any answer.
  Future<(bool, int)> _pipe(_Side a, _Side b, {void Function()? onStall}) async {
    var cut = false, got = 0;
    DateTime? waiting;
    Timer? timer;
    if (onStall != null) {
      timer = Timer.periodic(const Duration(seconds: 1), (t) {
        final w = waiting;
        if (w != null && DateTime.now().difference(w) >= stall) {
          t.cancel();
          onStall();
        }
      });
    }
    Future<void> copy(_Side from, _Side to, bool fromServer) async {
      while (true) {
        await from.ready(null);
        final d = from.take();
        if (d == null) {
          if (fromServer && from.why == 'reset') cut = true;
          break;
        }
        if (fromServer) {
          got += d.length;
          waiting = null;
        } else {
          waiting ??= DateTime.now();
        }
        to.send(d);
        if (!await to.flush()) return;
      }
      if (from.why == 'closed') {
        await to.finish();
      } else {
        to.socket.destroy();
      }
    }

    try {
      await Future.wait([copy(a, b, false), copy(b, a, true)]);
    } finally {
      timer?.cancel();
    }
    return (cut, got);
  }
}

/// One end of a relayed connection: what has arrived waits here until it is taken, and the socket
/// is paused meanwhile so a fast sender can't fill the memory.
class _Side {
  final Socket socket;
  late final StreamSubscription<Uint8List> _sub;
  final _buf = BytesBuilder(copy: false);
  Completer<void>? _wait;

  /// How the incoming side ended: 'closed', 'reset', or null while it is open.
  String? why;

  _Side(this.socket) {
    _sub = socket.listen(
      (d) {
        _buf.add(d);
        if (_buf.length >= 1 << 18) _sub.pause();
        _wake();
      },
      onError: (Object e) {
        why ??= 'reset';
        _wake();
      },
      onDone: () {
        why ??= 'closed';
        _wake();
      },
      cancelOnError: true,
    );
    // writes to a peer that has gone fail later through done; nothing to do about them here
    socket.done.catchError((Object _) => socket);
  }

  bool get has => _buf.isNotEmpty;
  bool get ended => why != null;

  void _wake() {
    final w = _wait;
    _wait = null;
    if (w != null && !w.isCompleted) w.complete();
  }

  /// Completes once there is something to take or the side has ended, or after [timeout].
  Future<void> ready(Duration? timeout) async {
    if (has || ended) return;
    final w = _wait ??= Completer<void>();
    if (timeout == null) return w.future;
    await w.future.timeout(timeout, onTimeout: () {});
  }

  /// Everything that has arrived, or null if nothing has.
  Uint8List? take() {
    if (!has) return null;
    final d = _buf.takeBytes();
    if (_sub.isPaused) _sub.resume();
    return d;
  }

  final _left = BytesBuilder(copy: false);

  /// The next [n] bytes, or null if the side ends or [timeout] passes first.
  Future<Uint8List?> exactly(int n, Duration timeout) async {
    final until = DateTime.now().add(timeout);
    while (_left.length < n) {
      final d = take();
      if (d != null) {
        _left.add(d);
        continue;
      }
      final rest = until.difference(DateTime.now());
      if (ended || rest <= Duration.zero) return null;
      await ready(rest);
    }
    final all = _left.takeBytes();
    if (all.length > n) {
      // hand the rest back to whoever reads next
      final extra = Uint8List.sublistView(all, n);
      final later = _buf.takeBytes();
      _buf.add(extra);
      if (later.isNotEmpty) _buf.add(later);
    }
    return Uint8List.sublistView(all, 0, n);
  }

  void send(List<int> d) {
    try {
      socket.add(d);
    } catch (_) {}
  }

  Future<bool> flush() async {
    try {
      await socket.flush();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// No more to send: the other end sees the close once what was sent has gone out.
  Future<void> finish() async {
    try {
      await socket.flush();
      unawaited(socket.close().catchError((Object _) {}));
    } catch (_) {}
  }
}
