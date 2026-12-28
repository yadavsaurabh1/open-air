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

import '../socks.dart';

/// Above this share of lost packets downloads crawl and games stutter. A normal line loses almost none.
const _tooMuch = 0.03;

bool isLossy(double? loss) => loss != null && loss > _tooMuch;

/// The share of small UDP questions (DNS, to 1.1.1.1) that get no answer through the SOCKS port of a
/// tunnel: 0 is none, 1 means it carries no UDP at all. Null when it couldn't be measured.
Future<double?> udpLoss(int socksPort, {int count = 100}) async {
  RawDatagramSocket? s;
  Conn? proxy;
  try {
    proxy = await Conn.open('127.0.0.1', socksPort, timeout: const Duration(seconds: 3));
    proxy.write([5, 1, 0]);
    await proxy.read(2, const Duration(seconds: 3));
    proxy.write([5, 3, 0, 1, 0, 0, 0, 0, 0, 0]);
    final a = await proxy.read(10, const Duration(seconds: 3));
    if (a[1] != 0) return null;
    final port = a[8] << 8 | a[9];
    s = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    final base = Random().nextInt(65536 - count), back = <int>{};
    s.listen((e) {
      if (e != RawSocketEvent.read) return;
      for (var d = s!.receive(); d != null; d = s.receive()) {
        if (d.data.length < 22) continue;
        final n = (d.data[10] << 8 | d.data[11]) - base;
        if (n >= 0 && n < count) back.add(n);
      }
    }, onError: (_) {});
    for (var i = 0; i < count; i++) {
      final id = base + i;
      s.send([
        0, 0, 0, 1, 1, 1, 1, 1, 0, 53, // to 1.1.1.1:53
        id >> 8, id & 255, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0,
        3, 111, 110, 101, 3, 111, 110, 101, 3, 111, 110, 101, 3, 111, 110, 101, 0, 0, 1, 0, 1, // one.one.one.one A
      ], InternetAddress.loopbackIPv4, port);
      if (i.isOdd) await Future.delayed(const Duration(milliseconds: 10));
    }
    // a second of silence ends it; a tunnel that said nothing yet may only be slow to start
    var seen = back.length;
    for (var i = 0, quiet = 0; i < 50 && back.length < count && (quiet < 20 || back.isEmpty); i++) {
      await Future.delayed(const Duration(milliseconds: 50));
      quiet = back.length == seen ? quiet + 1 : 0;
      seen = back.length;
    }
    return 1 - back.length / count;
  } catch (_) {
    return null;
  } finally {
    s?.close();
    proxy?.close();
  }
}

/// The same for a server only reached over TCP, which hides loss by sending again: a connection that
/// takes a second to open lost its first packet. Null when most fail outright.
Future<double?> tcpLoss(String host, int port, {int count = 50}) async {
  var opened = 0, late = 0;
  Future<void> one(int i) async {
    await Future.delayed(Duration(milliseconds: i * 10));
    final took = Stopwatch()..start();
    try {
      final s = await RawSocket.connect(host, port, timeout: const Duration(milliseconds: 900));
      opened++;
      s.close();
    } catch (_) {
      if (took.elapsedMilliseconds > 800) late++; // not a refusal, which comes back at once
    }
  }

  await Future.wait([for (var i = 0; i < count; i++) one(i)]);
  return opened < count / 2 ? null : late / (opened + late);
}
