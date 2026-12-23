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

import '../dns/probe.dart';

/// Where games keep their servers. The beacons are Amazon's, for exactly this: they echo a UDP packet.
class GameRegion {
  final String id, name;
  const GameRegion(this.id, this.name);
  String get host => 'gamelift-ping.$id.api.aws';
}

const gameRegions = [
  GameRegion('ap-south-1', 'Mumbai'),
  GameRegion('ap-south-2', 'Hyderabad'),
  GameRegion('ap-southeast-1', 'Singapore'),
  GameRegion('ap-east-1', 'Hong Kong'),
  GameRegion('ap-northeast-1', 'Tokyo'),
  GameRegion('eu-central-1', 'Frankfurt'),
  GameRegion('eu-west-2', 'London'),
  GameRegion('us-east-1', 'Virginia'),
];

/// One region being measured. Each measurement opens a socket of its own, as a match does: some
/// networks send some connections the long way round, and only new ones show that.
class RegionPing {
  final GameRegion region;
  final times = <int?>[]; // the last ones, oldest first; null for no answer
  String? problem;
  InternetAddress? _ip;
  RegionPing(this.region);

  static const _keep = 40;

  List<int> get answered => times.whereType<int>().toList();
  int? get last => times.lastOrNull;
  int get lost => times.length - answered.length;

  /// The middle one: a single slow answer says little.
  int? get typical {
    final t = answered..sort();
    return t.isEmpty ? null : t[t.length ~/ 2];
  }

  int? get least => answered.isEmpty ? null : answered.reduce(min);
  int? get most => answered.isEmpty ? null : answered.reduce(max);

  /// How much it jumps from one to the next.
  int? get jitter {
    final t = answered;
    if (t.length < 2) return null;
    var sum = 0;
    for (var i = 1; i < t.length; i++) {
      sum += (t[i] - t[i - 1]).abs();
    }
    return (sum / (t.length - 1)).round();
  }

  Future<void> once() async {
    try {
      _ip ??= (await InternetAddress.lookup(region.host, type: InternetAddressType.IPv4)).first;
      problem = null;
    } catch (_) {
      problem = 'No address';
      return;
    }
    final ms = await udpEcho(_ip!, 7770);
    times.add(ms);
    if (times.length > _keep) times.removeAt(0);
  }
}

/// The time a UDP packet takes there and back, or null.
Future<int?> udpEcho(InternetAddress to, int port, {Duration timeout = const Duration(milliseconds: 1500)}) async {
  RawDatagramSocket? s;
  try {
    s = await RawDatagramSocket.bind(directSource ?? InternetAddress.anyIPv4, 0);
    final done = Completer<int?>();
    final body = List.generate(16, (_) => Random().nextInt(256));
    final t = Stopwatch()..start();
    s.listen((e) {
      if (e == RawSocketEvent.read && s!.receive() != null && !done.isCompleted) done.complete(t.elapsedMilliseconds);
    }, onError: (Object _) {});
    s.send(body, to, port);
    return await done.future.timeout(timeout, onTimeout: () => null);
  } catch (_) {
    return null;
  } finally {
    s?.close();
  }
}
