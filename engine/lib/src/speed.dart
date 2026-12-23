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
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'dns/doh.dart';
import 'dns/message.dart';
import 'dns/probe.dart';
import 'socks.dart';
import 'warp/xray.dart' show colos;

/// Somewhere to test against: Cloudflare, or a server that runs LibreSpeed.
class SpeedServer {
  final String id, name, by;
  final Uri down, up, ping;
  const SpeedServer({
    required this.id,
    required this.name,
    this.by = '',
    required this.down,
    required this.up,
    required this.ping,
  });

  static final cloudflare = SpeedServer(
    id: 'cloudflare',
    name: 'Cloudflare',
    by: 'The nearest one, picked by the network',
    down: Uri.parse('https://speed.cloudflare.com/__down'),
    up: Uri.parse('https://speed.cloudflare.com/__up'),
    ping: Uri.parse('https://speed.cloudflare.com/__down?bytes=0'),
  );

  bool get isCloudflare => id == 'cloudflare';

  /// LibreSpeed sends whole megabytes.
  Uri downFor(int bytes) => down.replace(
    queryParameters: isCloudflare ? {'bytes': '$bytes'} : {'ckSize': '${max(1, (bytes / 1048576).round())}'},
  );

  factory SpeedServer.libre(Map j) {
    var base = '${j['server']}';
    if (base.startsWith('//')) base = 'https:$base';
    if (!base.endsWith('/')) base = '$base/';
    final at = Uri.parse(base);
    // the list writes "Frankfurt, Germany (Clouvider)" and has the owner in a field as well
    final name = '${j['name']}';
    return SpeedServer(
      id: at.toString(),
      name: name.replaceFirst(RegExp(r'\s*\([^()]*\)$'), ''),
      by: '${j['sponsorName'] ?? ''}',
      down: at.resolve('${j['dlURL']}'),
      up: at.resolve('${j['ulURL']}'),
      ping: at.resolve('${j['pingURL']}'),
    );
  }

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'by': by, 'down': '$down', 'up': '$up', 'ping': '$ping'};

  static SpeedServer? fromJson(Object? j) {
    if (j is! Map || j['id'] == 'cloudflare') return null;
    try {
      return SpeedServer(
        id: j['id'],
        name: j['name'],
        by: j['by'] ?? '',
        down: Uri.parse(j['down']),
        up: Uri.parse(j['up']),
        ping: Uri.parse(j['ping']),
      );
    } catch (_) {
      return null;
    }
  }

  /// The servers LibreSpeed's own site offers.
  static Future<List<SpeedServer>> all({int? socksPort}) async {
    final link = _Link(Uri.parse('https://librespeed.org/'), socksPort);
    try {
      final a = await link.ask('GET', link.base.resolve('/backend-servers/servers.json'), text: true);
      if (a.status != 200) throw StateError('librespeed.org answered ${a.status}');
      return [for (final j in jsonDecode(a.body) as List) SpeedServer.libre(j)];
    } finally {
      link.close();
    }
  }

  /// A LibreSpeed address typed by the user. Its files are at the address itself or in backend/.
  static Future<SpeedServer> find(String address, {int? socksPort}) async {
    var text = address.trim();
    if (!text.contains('://')) text = 'https://$text';
    if (!text.endsWith('/')) text = '$text/';
    final at = Uri.parse(text);
    if (at.host.isEmpty) throw const FormatException('Not an address');
    final link = _Link(at, socksPort);
    try {
      for (final dir in ['backend/', '']) {
        final a = await link.ask('GET', at.resolve('${dir}garbage.php?ckSize=1'));
        if (a.status != 200 || a.got < 1000000) continue;
        return SpeedServer.libre({
          'server': text,
          'name': at.host,
          'sponsorName': 'Added by you',
          'dlURL': '${dir}garbage.php',
          'ulURL': '${dir}empty.php',
          'pingURL': '${dir}empty.php',
        });
      }
      throw StateError('No LibreSpeed server at ${at.host}');
    } finally {
      link.close();
    }
  }

  /// How far away this server is, in ms; null when it doesn't answer.
  Future<double?> distance({int? socksPort}) async {
    final link = _Link(ping, socksPort);
    try {
      var best = double.infinity;
      for (var i = 0; i < 3; i++) {
        final a = await link.ask('GET', ping, limit: const Duration(seconds: 4));
        if (a.status != 200) return null;
        best = min(best, a.wait);
      }
      return best;
    } catch (_) {
      return null;
    } finally {
      link.close();
    }
  }
}

class SpeedPlan {
  final SpeedServer server;
  final int? socksPort;

  /// quick, standard or long
  final String size;
  final int connections;
  final bool download, upload, loss;
  const SpeedPlan({
    required this.server,
    this.socksPort,
    this.size = 'standard',
    this.connections = 1,
    this.download = true,
    this.upload = true,
    this.loss = true,
  });

  // (bytes, how many times), growing until one takes a second, like Cloudflare's own test
  static const _down = {
    'quick': [(100000, 4), (1000000, 5), (10000000, 3)],
    'standard': [(100000, 10), (1000000, 8), (10000000, 6), (25000000, 4), (50000000, 3)],
    'long': [(100000, 10), (1000000, 8), (10000000, 8), (25000000, 8), (50000000, 8)],
  };
  static const _up = {
    'quick': [(100000, 4), (1000000, 4), (10000000, 2)],
    'standard': [(100000, 8), (1000000, 6), (10000000, 4), (25000000, 4), (50000000, 3)],
    'long': [(100000, 8), (1000000, 8), (10000000, 8), (25000000, 8), (50000000, 6)],
  };
  Duration get _budget => Duration(seconds: switch (size) { 'quick' => 6, 'long' => 40, _ => 15 });
}

/// One download or upload.
class Transfer {
  final int bytes;
  final double bps, ms;

  /// Seconds since this direction began.
  final double at;
  const Transfer(this.bytes, this.bps, this.ms, this.at);
}

class SpeedResult {
  DateTime at = DateTime.now();
  String server = 'Cloudflare';
  String via = 'direct';

  /// latency, download, loss, upload or done
  String stage = 'latency';
  double progress = 0;

  /// Why it ended early, as [classify] names it or in words.
  String? error;

  String? ip, city, network, place;
  var idle = <double>[], downPings = <double>[], upPings = <double>[];
  var downs = <Transfer>[], ups = <Transfer>[];
  int lossSent = 0, lossBack = 0;
  int used = 0;

  bool get done => stage == 'done';

  // very short transfers say more about the clock than the network
  static double? _speed(List<Transfer> l) => percentile([
    for (final t in l)
      if (t.ms >= 10) t.bps,
  ], 0.9);

  double? get down => _speed(downs);
  double? get up => _speed(ups);
  double? get latency => percentile(idle, 0.5);
  double? get downLatency => percentile(downPings, 0.5);
  double? get upLatency => percentile(upPings, 0.5);
  double? get jitter => jitterOf(idle);

  /// Null when it wasn't measured: no answer at all means UDP is blocked, not lost.
  double? get loss => lossSent == 0 || lossBack == 0 ? null : 1 - lossBack / lossSent;

  static double? percentile(List<double> values, double p) {
    if (values.isEmpty) return null;
    final s = [...values]..sort();
    final i = (s.length - 1) * p, lo = i.floor();
    return s[lo] + (s[i.ceil()] - s[lo]) * (i - lo);
  }

  static double? jitterOf(List<double> v) {
    if (v.length < 2) return null;
    var sum = 0.0;
    for (var i = 1; i < v.length; i++) {
      sum += (v[i] - v[i - 1]).abs();
    }
    return sum / (v.length - 1);
  }

  /// How it does for streaming, gaming and calls, from 0 (bad) to 4 (great). The points are the ones
  /// in Cloudflare's open source test (github.com/cloudflare/speedtest, MIT).
  Map<String, int> get grades {
    int step(double v, List<num> at, List<int> points) => points[at.where((t) => v >= t).length];
    const far = [10, 20, 50, 100, 500], farPoints = [20, 10, 5, 0, -10, -20];
    final l = latency, j = jitter;
    if (!done || l == null || j == null) return const {};
    final loaded = [downLatency, upLatency].whereType<double>();
    final lossPoints = loss == null ? 0 : step(loss!, const [.01, .05, .25, .5], const [10, 5, 0, -10, -20]);
    final near = step(l, far, farPoints);
    final jit = step(j, const [10, 20, 100, 500], const [10, 5, 0, -10, -20]);
    if (loaded.isEmpty) return const {};
    final load = step(loaded.reduce(max) - l, far, farPoints);
    int grade(int sum, List<int> at) => step(max(0, sum).toDouble(), at, const [0, 1, 2, 3, 4]);
    return {
      if (down != null)
        'streaming': grade(
          near + lossPoints + load + step(down!, const [1e6, 1e7, 5e7, 1e8], const [0, 5, 10, 20, 30]),
          const [15, 20, 40, 60],
        ),
      'gaming': grade(near + lossPoints + load, const [5, 15, 25, 30]),
      'calls': grade(near + jit + lossPoints + load, const [5, 15, 25, 40]),
    };
  }

  static List<double> _round(List<double> l) => [for (final v in l) (v * 100).round() / 100];
  static List<List<num>> _pack(List<Transfer> l) => [
    for (final t in l) [t.bytes, t.bps.round(), (t.ms * 10).round() / 10, (t.at * 100).round() / 100],
  ];

  Map<String, dynamic> toJson() => {
    'at': at.toIso8601String(),
    'server': server,
    'via': via,
    'ip': ip,
    'city': city,
    'network': network,
    'place': place,
    'idle': _round(idle),
    'downPings': _round(downPings),
    'upPings': _round(upPings),
    'downs': _pack(downs),
    'ups': _pack(ups),
    'lossSent': lossSent,
    'lossBack': lossBack,
    'used': used,
  };

  static SpeedResult fromJson(Map j) {
    List<double> nums(Object? l) => [for (final v in l as List? ?? const []) (v as num).toDouble()];
    List<Transfer> moves(Object? l) => [
      for (final t in l as List? ?? const [])
        Transfer((t[0] as num).toInt(), (t[1] as num).toDouble(), (t[2] as num).toDouble(), (t[3] as num).toDouble()),
    ];
    return SpeedResult()
      ..at = DateTime.parse(j['at'])
      ..stage = 'done'
      ..progress = 1
      ..server = j['server'] ?? ''
      ..via = j['via'] ?? 'direct'
      ..ip = j['ip']
      ..city = j['city']
      ..network = j['network']
      ..place = j['place']
      ..idle = nums(j['idle'])
      ..downPings = nums(j['downPings'])
      ..upPings = nums(j['upPings'])
      ..downs = moves(j['downs'])
      ..ups = moves(j['ups'])
      ..lossSent = j['lossSent'] ?? 0
      ..lossBack = j['lossBack'] ?? 0
      ..used = j['used'] ?? 0;
  }
}

/// Runs a test in an isolate of its own, so neither the screen nor the numbers suffer from the other.
/// Sends the result so far as it fills in; cancelling the subscription stops the test.
Stream<SpeedResult> speedTest(SpeedPlan plan) {
  late StreamController<SpeedResult> out;
  final port = ReceivePort();
  Isolate? worker;
  SendPort? stop;
  var over = false;

  void end() {
    if (over) return;
    over = true;
    port.close();
    worker?.kill(priority: Isolate.beforeNextEvent);
    if (!out.isClosed) out.close();
  }

  out = StreamController(
    onListen: () async {
      port.listen((m) {
        if (m is SendPort) stop = m;
        if (m is SpeedResult) {
          if (!out.isClosed) out.add(m);
          if (m.done) end();
        }
        if (m is List && !over) {
          out.add(SpeedResult()..stage = 'done'..error = '${m.first}');
          end();
        }
      });
      worker = await Isolate.spawn(_work, (plan, port.sendPort), onError: port.sendPort);
      if (over) worker!.kill(priority: Isolate.immediate);
    },
    onCancel: () {
      stop?.send(null);
      if (over) return;
      over = true;
      port.close();
      // long enough for it to hang up
      Timer(const Duration(milliseconds: 300), () => worker?.kill(priority: Isolate.immediate));
    },
  );
  return out.stream;
}

Future<void> _work((SpeedPlan, SendPort) job) async {
  final (plan, to) = job;
  final test = _Test(plan, to.send);
  final stop = ReceivePort();
  to.send(stop.sendPort);
  stop.listen((_) => test.hangUp());
  await test.run();
  stop.close();
}

class _Test {
  final SpeedPlan plan;
  final void Function(SpeedResult) tell;
  final r = SpeedResult();
  final _links = <_Link>[];
  _Test(this.plan, this.tell);

  _Link _link() {
    final l = _Link(plan.server.ping, plan.socksPort);
    _links.add(l);
    return l;
  }

  void hangUp() {
    for (final l in _links) {
      l.close();
    }
  }

  Future<void> run() async {
    r.server = plan.server.name;
    tell(r);
    try {
      final main = _link();
      // opening the connection is not part of the latency
      await _ping(main, _whereAmI);
      for (var i = 0; i < 20; i++) {
        r.idle.add(await _ping(main));
        r.progress = 0.1 * (i + 1) / 20;
        tell(r);
      }
      if (plan.download) await _direction(main, up: false);
      if (plan.loss) await _loss();
      if (plan.upload) await _direction(main, up: true);
    } catch (e) {
      r.error = e is StateError ? e.message : classify(e);
    }
    hangUp();
    r
      ..stage = 'done'
      ..progress = 1;
    tell(r);
  }

  Future<double> _ping(_Link l, [void Function(_Answer)? seen]) async {
    final a = await l.ask('GET', plan.server.ping, limit: const Duration(seconds: 8));
    if (a.status != 200) throw _refused(a.status);
    seen?.call(a);
    return a.wait;
  }

  static StateError _refused(int status) => StateError(
    status == 429 ? 'The test server says you have tested a lot. Try again in a few minutes.' : 'The test server answered $status.',
  );

  // Cloudflare says in its headers which of its cities answered, and what it sees of this side
  void _whereAmI(_Answer a) {
    if (!plan.server.isCloudflare) {
      r.place = plan.server.name;
      return;
    }
    final h = a.headers, colo = h['cf-meta-colo'] ?? h['cf-ray']?.split('-').last;
    r
      ..ip = h['cf-meta-ip']
      ..city = h['cf-meta-city']
      ..network = h['cf-meta-asn'] == null ? null : 'AS${h['cf-meta-asn']}'
      ..place = colo == null ? null : colos[colo] ?? colo;
  }

  Future<void> _direction(_Link main, {required bool up}) async {
    r.stage = up ? 'upload' : 'download';
    tell(r);
    final from = r.progress, share = plan.download && plan.upload ? 0.43 : 0.86;
    final sets = (up ? SpeedPlan._up : SpeedPlan._down)[plan.size]!;
    final steps = sets.fold(0, (n, s) => n + s.$2);
    final list = up ? r.ups : r.downs, pings = up ? r.upPings : r.downPings;
    final lines = [main, for (var i = 1; i < plan.connections; i++) _link()];
    await Future.wait([for (final l in lines.skip(1)) _ping(l)]);
    final clock = Stopwatch()..start();
    final budget = plan._budget;

    // latency while the line is busy, on a connection that carries nothing else
    var busy = false, over = false;
    final side = _link();
    final watch = () async {
      try {
        await _ping(side);
        while (!over) {
          if (busy) {
            final ms = await _ping(side);
            pings.add(ms);
            if (pings.length > 20) pings.removeAt(0);
          }
          await Future.delayed(const Duration(milliseconds: 300));
        }
      } catch (_) {
        // the transfers will say what went wrong
      }
    }();

    var done = 0;
    try {
      sets:
      for (final (bytes, times) in sets) {
        // LibreSpeed can't send less than a megabyte
        if (!up && !plan.server.isCloudflare && bytes < 1000000) {
          done += times;
          continue;
        }
        final each = (bytes / lines.length).ceil();
        var quickest = double.infinity;
        for (var i = 0; i < times; i++) {
          final left = budget - clock.elapsed;
          if (left.isNegative) break sets;
          final sw = Stopwatch()..start();
          busy = true;
          final limit = left + const Duration(seconds: 4);
          final answers = await Future.wait([
            for (final l in lines)
              up
                  ? l.ask('POST', plan.server.up, send: each, limit: limit)
                  : l.ask('GET', plan.server.downFor(each), limit: limit),
          ]);
          busy = false;
          final bad = answers.where((a) => a.status != 200 && !a.cut).firstOrNull;
          if (bad != null) {
            // enough was measured already to be worth keeping
            if (list.length >= 5) break sets;
            throw _refused(bad.status);
          }
          final moved = answers.fold(0, (n, a) => n + (up ? a.sent : a.got));
          final ms = answers.length > 1
              ? sw.elapsedMicroseconds / 1000
              : up
              ? answers.first.ttfb
              : answers.first.wait + answers.first.load;
          r.used += moved;
          // what an unfinished upload sent may still sit in a buffer on this side
          final cut = answers.any((a) => a.cut);
          if (moved > 0 && ms > 0 && !(cut && up && list.isNotEmpty)) {
            list.add(Transfer(bytes, moved * 8000 / ms, ms, clock.elapsedMilliseconds / 1000));
          }
          done++;
          r.progress = from + share * min(1, max(done / steps, clock.elapsedMilliseconds / budget.inMilliseconds));
          tell(r);
          if (cut) break sets;
          quickest = min(quickest, ms);
        }
        if (quickest >= 1000) break;
      }
    } finally {
      over = true;
      busy = false;
    }
    await watch.timeout(const Duration(seconds: 2), onTimeout: () {});
    side.close();
    for (final l in lines.skip(1)) {
      l.close();
    }
    r.progress = from + share;
    tell(r);
  }

  /// Small UDP questions to Cloudflare's TURN service, the one its own test uses: each gets one answer.
  Future<void> _loss() async {
    r.stage = 'loss';
    tell(r);
    final count = plan.size == 'quick' ? 300 : 1000;
    const host = 'turn.cloudflare.com', port = 3478;
    RawDatagramSocket? s;
    Conn? proxy;
    try {
      final to = InternetAddress((await _addresses(host)).first);
      s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      var next = to, nextPort = port;
      var head = const <int>[];
      if (plan.socksPort != null) {
        proxy = await Conn.open('127.0.0.1', plan.socksPort!);
        proxy.write([5, 1, 0]);
        await proxy.read(2);
        proxy.write([5, 3, 0, 1, 0, 0, 0, 0, 0, 0]);
        final a = await proxy.read(10);
        if (a[1] != 0) return;
        next = InternetAddress.loopbackIPv4;
        nextPort = a[8] << 8 | a[9];
        head = [0, 0, 0, 1, ...to.rawAddress, port >> 8, port & 0xFF];
      }
      final sent = <int>{}, back = <int>{};
      s.listen((e) {
        if (e != RawSocketEvent.read) return;
        for (var d = s!.receive(); d != null; d = s.receive()) {
          final b = d.data;
          if (b.length < head.length + 20) continue;
          final v = ByteData.sublistView(b, head.length);
          if (v.getUint32(4) == 0x2112A442 && sent.contains(v.getUint32(8))) back.add(v.getUint32(8));
        }
      }, onError: (_) {});
      final random = Random();
      while (sent.length < count) {
        for (var i = 0; i < 10 && sent.length < count; i++) {
          final id = random.nextInt(1 << 32);
          if (!sent.add(id)) continue;
          final q = ByteData(20)
            ..setUint16(0, 1)
            ..setUint32(4, 0x2112A442)
            ..setUint32(8, id);
          s.send([...head, ...q.buffer.asUint8List()], next, nextPort);
        }
        await Future.delayed(const Duration(milliseconds: 10));
      }
      for (var i = 0; i < 30 && back.length < count; i++) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
      r
        ..lossSent = sent.length
        ..lossBack = back.length;
    } catch (_) {
      // shown as not measured
    } finally {
      s?.close();
      proxy?.close();
    }
  }
}

/// The addresses of [host], asked over HTTPS first: on a filtered network the plain answer can be false.
Future<List<String>> _addresses(String host) async {
  if (InternetAddress.tryParse(host) != null) return [host];
  final doh = Doh([...Doh.known['cloudflare']!, ...Doh.known['google']!]);
  try {
    final (raw, _) = await doh.resolve(buildQuery(host)).timeout(const Duration(seconds: 4));
    final ips = [
      for (final r in records(raw))
        if (r.type == 1 && r.length == 4) ipString(raw.sublist(r.offset, r.offset + 4)),
    ];
    if (ips.isNotEmpty) return ips;
  } catch (_) {
    // the system's own answer is better than none
  } finally {
    doh.close();
  }
  return [for (final a in await InternetAddress.lookup(host, type: InternetAddressType.IPv4)) a.address];
}

class _Answer {
  int status = 0, sent = 0, got = 0;

  /// To the first byte of the answer; [wait] leaves out the time the server says it spent.
  double ttfb = 0, wait = 0;

  /// From the first byte to the last.
  double load = 0;
  bool cut = false;
  String body = '';
  Map<String, String> headers = const {};
}

/// One kept-open HTTPS connection, timed closely.
class _Link {
  final Uri base;
  final int? socksPort;
  Conn? _conn;
  bool _closed = false;
  _Link(this.base, this.socksPort);

  Future<Conn> _open() async {
    if (_conn != null) return _conn!;
    Object? last;
    for (final ip in await _addresses(base.host)) {
      if (_closed) break;
      try {
        final c = await Conn.open(
          ip,
          base.port,
          socksPort: socksPort,
          tlsSni: base.scheme == 'https' ? base.host : null,
          verify: true,
        );
        if (_closed) c.close();
        return _conn = c;
      } catch (e) {
        last = e;
      }
    }
    throw last ?? StateError('Stopped');
  }

  /// Ask for [to], sending [send] bytes of nothing with it. What comes back is counted and thrown
  /// away, unless it is [text]. Past [limit] it hangs up and keeps what it has.
  Future<_Answer> ask(
    String method,
    Uri to, {
    int send = 0,
    bool text = false,
    Duration limit = const Duration(seconds: 15),
  }) async {
    final fresh = _conn == null;
    try {
      return await _ask(method, to, send, text, limit);
    } on SocketException {
      // a server may hang up between two requests
      if (fresh || _closed) rethrow;
      _drop();
      return _ask(method, to, send, text, limit);
    }
  }

  Future<_Answer> _ask(String method, Uri to, int send, bool text, Duration limit) async {
    final c = await _open();
    final a = _Answer();
    final until = DateTime.now().add(limit);
    final path = to.hasQuery && to.query.isNotEmpty ? '${to.path}?${to.query}' : to.path;
    final clock = Stopwatch()..start();
    double now() => clock.elapsedMicroseconds / 1000;
    c.write(
      utf8.encode(
        '$method $path HTTP/1.1\r\nHost: ${to.host}\r\nUser-Agent: OpenAir\r\nAccept: */*\r\n'
        '${method == 'POST' ? 'Content-Type: application/octet-stream\r\nContent-Length: $send\r\n' : ''}\r\n',
      ),
    );
    if (send > 0) {
      a.sent = send;
      if (!await c.pour(send, until)) return _cutShort(a);
    }

    var head = BytesBuilder(copy: false);
    Uint8List rest;
    Map<String, String> headers;
    while (true) {
      final got = await _next(c, until);
      if (got == null) return _cutShort(a);
      if (head.isEmpty) a.ttfb = now();
      head.add(got);
      final all = head.toBytes();
      final end = _headEnd(all);
      if (end < 0) {
        if (all.length > 65536) throw const SocketException('not HTTP');
        continue;
      }
      final lines = latin1.decode(Uint8List.sublistView(all, 0, end)).split('\r\n');
      a.status = int.tryParse(lines.first.split(' ').elementAtOrNull(1) ?? '') ?? 0;
      headers = {};
      for (final l in lines.skip(1)) {
        final i = l.indexOf(':');
        if (i < 0) continue;
        headers.putIfAbsent(l.substring(0, i).trim().toLowerCase(), () => l.substring(i + 1).trim());
      }
      rest = Uint8List.sublistView(all, end + 4);
      if (a.status >= 200) break;
      head = BytesBuilder(copy: false)..add(rest);
    }
    a.headers = headers;
    final server = RegExp(r'dur=([0-9.]+)').firstMatch(headers['server-timing'] ?? '')?[1];
    a.wait = max(0.1, a.ttfb - (double.tryParse(server ?? '') ?? 0));

    final body = text ? BytesBuilder() : null;
    final chunks = headers['transfer-encoding']?.toLowerCase() == 'chunked' ? _Chunks(body) : null;
    final length = int.tryParse(headers['content-length'] ?? '');
    final toEnd = chunks == null && length == null;
    while (true) {
      if (chunks != null) {
        chunks.add(rest);
        a.got = chunks.got;
        if (chunks.done) break;
      } else {
        a.got += rest.length;
        body?.add(rest);
        if (length != null && a.got >= length) break;
      }
      try {
        final got = await _next(c, until);
        if (got == null) {
          a.load = now() - a.ttfb;
          return _cutShort(a);
        }
        rest = got;
      } on SocketException {
        if (!toEnd) rethrow;
        break;
      }
    }
    a.load = now() - a.ttfb;
    if (body != null) a.body = utf8.decode(body.takeBytes(), allowMalformed: true);
    if (toEnd || headers['connection']?.toLowerCase() == 'close') _drop();
    return a;
  }

  _Answer _cutShort(_Answer a) {
    _drop();
    return a..cut = true;
  }

  static Future<Uint8List?> _next(Conn c, DateTime until) async {
    while (true) {
      final left = until.difference(DateTime.now());
      if (left.isNegative) return null;
      final got = await c.take(left);
      if (got != null) return got;
    }
  }

  static int _headEnd(Uint8List b) {
    for (var i = 0; i + 3 < b.length; i++) {
      if (b[i] == 13 && b[i + 1] == 10 && b[i + 2] == 13 && b[i + 3] == 10) return i;
    }
    return -1;
  }

  void _drop() {
    _conn?.close();
    _conn = null;
  }

  void close() {
    _closed = true;
    _drop();
  }
}

/// Counts what is inside a chunked body as it goes by.
class _Chunks {
  final BytesBuilder? keep;
  _Chunks(this.keep);

  int got = 0;
  bool done = false;
  int _left = 0; // of the current chunk, with its line end
  var _line = '';
  bool _last = false;

  void add(Uint8List b) {
    var i = 0;
    while (i < b.length && !done) {
      if (_left > 0) {
        final n = min(_left, b.length - i);
        final data = min(n, max(0, _left - 2));
        got += data;
        keep?.add(Uint8List.sublistView(b, i, i + data));
        _left -= n;
        i += n;
        continue;
      }
      final c = b[i++];
      if (c == 13) continue;
      if (c != 10) {
        _line += String.fromCharCode(c);
        continue;
      }
      if (_last) {
        // lines after the last chunk end with an empty one
        if (_line.isEmpty) done = true;
        _line = '';
        continue;
      }
      final size = int.parse(_line.split(';').first.trim(), radix: 16);
      _line = '';
      size == 0 ? _last = true : _left = size + 2;
    }
  }
}
