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

import '../dns/probe.dart';
import '../settings.dart';
import '../socks.dart';

/// One way of getting past the filter, and how it did.
class Attempt {
  final String method;
  final int ttl;
  final String label;
  String state = 'waiting'; // waiting | testing | done | failed
  int opened = 0, tried = 0, ms = 0;
  final failed = <String>{}; // sites that never opened
  Attempt(this.method, this.ttl, this.label);

  double get share => tried == 0 ? 0 : opened / tried;

  Map<String, dynamic> toJson() => {
    'method': method,
    'ttl': ttl,
    'label': label,
    'state': state,
    'opened': opened,
    'tried': tried,
    'ms': ms,
    'failed': failed.toList(),
  };
}

/// What to try, the present choice first. Where Unblock works on packets, only how far the decoy
/// travels can differ.
List<Attempt> attempts(ProxySettings now, {required bool packets, required bool fakes}) {
  final ttls = {now.fakeTtl, 4, 3, 5, 6, 8};
  final list = [
    if (fakes) for (final t in ttls) Attempt('auto', t, 'Decoy, $t hops'),
    if (!packets) ...[
      Attempt('tlsrec', now.fakeTtl, 'Split the TLS record'),
      Attempt('tlsrec_split', now.fakeTtl, 'Split the record and the packet'),
      Attempt('tlsrec_disorder', now.fakeTtl, 'Split the record, out of order'),
      Attempt('split', now.fakeTtl, 'Split the packet'),
      Attempt('disorder', now.fakeTtl, 'Out of order'),
    ],
  ];
  final present = list.indexWhere((a) => a.method == now.method && (a.method != 'auto' || a.ttl == now.fakeTtl));
  if (present < 0) list.insert(0, Attempt(now.method, now.fakeTtl, 'What you have now'));
  if (present > 0) list.insert(0, list.removeAt(present));
  return list;
}

/// Opens every site twice and waits for a real answer: some filters let the handshake through and cut
/// the connection after it. [port]: a SOCKS port to go through, or null to go straight out.
Future<void> tryOut(Attempt a, List<String> sites, {int? port, required bool Function() stop}) async {
  a.state = 'testing';
  final times = <int>[];
  final opened = <String>{};
  for (var round = 0; round < 2 && !stop(); round++) {
    await Future.wait(
      sites.map((host) async {
        final took = await _open(host, port);
        a.tried++;
        if (took == null) return;
        a.opened++;
        opened.add(host);
        times.add(took);
      }),
    );
  }
  a.failed.addAll(sites.where((s) => !opened.contains(s)));
  times.sort();
  a.ms = times.isEmpty ? 0 : times[times.length ~/ 2];
  a.state = 'done';
}

Future<int?> _open(String host, int? port) async {
  final t = Stopwatch()..start();
  Conn? c;
  try {
    c = await Conn.open(host, 443, socksPort: port, tlsSni: host, verify: true, timeout: const Duration(seconds: 6));
    c.write(utf8.encode('HEAD / HTTP/1.1\r\nHost: $host\r\nUser-Agent: Mozilla/5.0\r\nConnection: close\r\n\r\n'));
    await c.read(5, const Duration(seconds: 6));
    return t.elapsedMilliseconds;
  } catch (e) {
    // a server that refuses in its own words was reached all the same
    return classify(e) == 'alert' && '$e'.toLowerCase().contains('alert') ? t.elapsedMilliseconds : null;
  } finally {
    c?.close();
  }
}

/// The one to keep: most sites opened, then the present choice, then the quickest.
Attempt? best(List<Attempt> all) {
  final done = all.where((a) => a.state == 'done' && a.opened > 0).toList();
  if (done.isEmpty) return null;
  final top = done.map((a) => a.share).reduce((x, y) => x > y ? x : y);
  final tied = done.where((a) => a.share == top).toList();
  if (tied.contains(all.first)) return all.first;
  tied.sort((x, y) => x.ms.compareTo(y.ms));
  return tied.first;
}
