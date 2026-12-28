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
import 'dart:math';

import 'handshake.dart';
import 'noise.dart';

/// Where Cloudflare's WARP WireGuard servers listen (the ranges and ports Hiddify scans).
const warpRanges = [
  '8.6.112.0/24',
  '8.34.70.0/24',
  '8.34.146.0/24',
  '8.35.211.0/24',
  '8.39.125.0/24',
  '8.39.204.0/24',
  '8.39.214.0/24',
  '8.47.69.0/24',
  '188.114.96.0/24',
  '188.114.97.0/24',
  '188.114.98.0/24',
  '188.114.99.0/24',
  '162.159.192.0/24',
  '162.159.193.0/24',
  '162.159.195.0/24',
  '162.159.192.0/21',
  '188.114.96.0/20',
];

// dart format off
const warpPorts = [
  500, 854, 859, 864, 878, 880, 890, 891, 894, 903, 908, 928, 934, 939, 942, 943, 945, 946,
  955, 968, 987, 988, 1002, 1010, 1014, 1018, 1070, 1074, 1180, 1387, 1701, 1843, 2371,
  2408, 2506, 3138, 3476, 3581, 3854, 4177, 4198, 4233, 4500, 5279, 5956, 7103, 7152,
  7156, 7281, 7559, 8319, 8742, 8854, 8886,
];
// dart format on

class Hit {
  final String endpoint;
  final String noise;
  final int ms;
  const Hit(this.endpoint, this.noise, this.ms);
  Map<String, dynamic> toJson() => {'endpoint': endpoint, 'noise': noise, 'handshakeMs': ms};
}

final _rnd = Random();

String _randomIn(String cidr) {
  final [base, bits] = cidr.split('/');
  final b = base.split('.').map(int.parse).toList();
  final start = b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3];
  final size = 1 << (32 - int.parse(bits));
  int ip;
  do {
    ip = start + _rnd.nextInt(size);
  } while (ip & 255 == 0 || ip & 255 == 255);
  return '${ip >> 24 & 255}.${ip >> 16 & 255}.${ip >> 8 & 255}.${ip & 255}';
}

/// [count] random address:port pairs, taking the ranges in turn so the small ones get a fair share.
List<String> sampleEndpoints(int count, {List<int> ports = const []}) {
  final p = ports.isEmpty ? warpPorts : ports;
  final seen = <String>{};
  for (var i = 0; seen.length < count && i < count * 4; i++) {
    seen.add('${_randomIn(warpRanges[i % warpRanges.length])}:${p[_rnd.nextInt(p.length)]}');
  }
  return seen.toList();
}

/// Handshake with every endpoint, [parallel] at a time. Answers sorted fastest first.
Future<List<Hit>> probeMany(
  WgProbe probe,
  Iterable<String> endpoints,
  Noise noise, {
  int parallel = 24,
  void Function(Hit)? onHit,
  bool Function()? stop,
}) async {
  final queue = endpoints.toList();
  final hits = <Hit>[];
  Future<void> worker() async {
    while (queue.isNotEmpty && !(stop?.call() ?? false)) {
      final ep = queue.removeLast();
      final i = ep.lastIndexOf(':');
      final ms = await probe.probe(ep.substring(0, i), int.parse(ep.substring(i + 1)), noise);
      if (ms != null) {
        final h = Hit(ep, noise.name, ms);
        hits.add(h);
        onHit?.call(h);
      }
    }
  }

  await Future.wait(List.generate(min(parallel, queue.length), (_) => worker()));
  hits.sort((a, b) => a.ms.compareTo(b.ms));
  return hits;
}

String _net(Hit h) => h.endpoint.substring(0, h.endpoint.lastIndexOf('.'));

/// The fastest of [hits] still worth trying. Addresses in one /24, and usually ones that answer in the
/// same time, share a route, so after one in [bad] lost packets or came out in the wrong place, the
/// ones like it wait or are passed over.
Hit? nextServer(List<Hit> hits, Set<String> tried, List<Hit> bad) {
  final left = [
    for (final h in hits)
      if (!tried.contains(h.endpoint) && !bad.any((b) => _net(b) == _net(h))) h,
  ];
  return left.where((h) => !bad.any((b) => (b.ms - h.ms).abs() <= 4)).firstOrNull ?? left.firstOrNull;
}

/// The first disguise in [order] that gets any handshake answer from [sample].
Future<(Noise, List<Hit>)?> searchNoise(
  WgProbe probe,
  List<String> sample,
  List<Noise> order, {
  void Function(String)? status,
  bool Function()? stop,
}) async {
  for (final n in order) {
    if (stop?.call() ?? false) break;
    status?.call('Trying disguise: ${noiseLabels[n.name] ?? n.name}');
    final hits = await probeMany(probe, sample, n, stop: stop);
    if (hits.isNotEmpty) return (n, hits);
  }
  return null;
}
