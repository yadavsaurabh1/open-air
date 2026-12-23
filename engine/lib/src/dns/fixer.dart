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
import 'dart:typed_data';

import '../log.dart';
import 'doh.dart';
import 'message.dart';
import 'probe.dart';

/// Rewrites DNS answers so they only hold addresses that get through, without making the
/// lookup wait on a search.
///
/// A filter can block a site two ways. By address: every connection to that address is reset,
/// whatever the name (Cloudflare 162.159.x on some networks). By name: the site is reset on
/// every address, and the split proxy gets past that, so the answer is left alone.
///
/// Cloudflare serves every site from every edge, so each Cloudflare range is checked once with an
/// allowed name, and addresses in a blocked range go to an edge that works. That holds for web
/// edges only, so [onCloudflare] leaves out the ranges that carry one service. Other addresses
/// are checked in the background; what that finds fixes the next lookup, never delays this one.
class Fixer {
  final Doh doh;
  bool cloudflareFallback;
  Fixer(this.doh, {this.cloudflareFallback = true});

  static const neutralSni = 'www.google.com'; // a real, allowed name: filters reset unknown ones
  static const altResolvers = [
    'https://1.1.1.1/dns-query',
    'https://1.0.0.1/dns-query',
    'https://8.8.8.8/dns-query',
    'https://8.8.4.4/dns-query',
  ];

  // addresses in common Cloudflare ranges, checked as soon as the DNS fix starts
  static const _cloudflareSamples = [
    '162.159.140.229',
    '162.159.135.232',
    '104.16.106.144',
    '104.18.32.1',
    '104.21.1.1',
    '104.26.1.1',
    '172.64.150.1',
    '172.66.0.227',
    '188.114.96.1',
  ];

  // Riot's download CDN answers with Cloudflare or CloudFront addresses by turns, and filters that
  // block the CloudFront route stall the Riot Client's updates. Any Cloudflare edge serves it.
  static const _cloudflareOnly = ['riotcdn.net'];

  final _ranges = <String, Future<bool>>{};
  Future<String?>? _edge;
  final _blocked = <String, List<String>>{}; // blocked by address -> other addresses of that site
  final _replaced = <String, bool>{}; // name -> its IPv4 addresses had to be replaced
  final _checked = <String, DateTime>{};
  final _pending = <String>{}; // names whose Cloudflare address is being tried
  DateTime _since = DateTime.now();

  /// Called when an address turns out to be blocked, so cached answers holding it go.
  void Function()? onChange;

  /// Still finding out whether [name]'s address works: keep its answer short-lived.
  bool unsure(String name) => _pending.contains(name);

  /// Drop every verdict and test again: they only hold for the route they were tested on, and
  /// WARP's tunnel coming or going, or another network, changes that.
  void forget() {
    _since = DateTime.now();
    _ranges.clear();
    _edge = null;
    _blocked.clear();
    _replaced.clear();
    _checked.clear();
    onChange?.call();
    warmUp();
  }

  void warmUp() {
    for (final ip in _cloudflareSamples) {
      _rangeBlocked(ip);
    }
    _cleanEdge();
  }

  static String _range(String ip) => ip.split('.').take(2).join('.');

  /// Is this Cloudflare /16 blocked by address? A reset with an allowed name says yes; an answer
  /// says no; anything else says nothing, so the next address in that range asks again.
  Future<bool> _rangeBlocked(String ip) {
    if (DateTime.now().difference(_since) > const Duration(minutes: 15)) forget();
    final key = _range(ip);
    const wait = Duration(milliseconds: 1500);
    return _ranges[key] ??= handshake(ip, neutralSni, plain: true, timeout: wait).then((r) {
      if (r == 'reset') Log.add('dns', 'this network blocks Cloudflare $key.x.x, using another edge for it');
      if (r != 'reset' && r != 'ok' && r != 'alert') _ranges.remove(key);
      return r == 'reset';
    });
  }

  Future<String?> _cleanEdge() => _edge ??= () async {
    for (final ip in cloudflareClean) {
      if (await _rangeBlocked(ip)) continue;
      final r = await handshake(ip, neutralSni, plain: true);
      if (r == 'ok' || r == 'alert') return ip;
    }
    _edge = null;
    return null;
  }();

  Future<Uint8List> fix(Uint8List answer, String name, int qtype) async {
    if (rcode(answer) != 0) return answer;
    if (qtype == 28) return await _ipv6Usable(name) ? answer : errorReply(answer, code: 0);
    if (qtype != 1 && qtype != 65) return answer;
    final pos = ipv4Positions(answer, qtype);
    final ips = {for (final p in pos) ipString(answer.sublist(p, p + 4))}.toList();
    if (ips.isEmpty) return answer;
    if (_replaced.length > 20000) _replaced.clear();
    if (qtype == 1) _replaced[name] = false;

    final verdicts = await Future.wait([
      for (final ip in ips)
        onCloudflare(ip) && !_blocked.containsKey(ip)
            ? _rangeBlocked(ip).timeout(const Duration(seconds: 2), onTimeout: () => false)
            : Future.value(_blocked.containsKey(ip)),
    ]);
    final pinned = _cloudflareOnly.any((s) => name == s || name.endsWith('.$s'));
    final bad = {
      for (var i = 0; i < ips.length; i++)
        if (verdicts[i] || (pinned && !onCloudflare(ips[i]))) ips[i],
    };
    for (final ip in ips) {
      if (bad.contains(ip) || ownService(ip)) continue;
      if (!onCloudflare(ip)) {
        _checkLater(ip, name);
      } else if (qtype == 1) {
        _tryCloudflare(ip, name);
      }
    }
    if (bad.isEmpty) return answer;

    var good = ips.where((ip) => !bad.contains(ip)).toList();
    if (good.isEmpty) good = {for (final ip in bad) ...?_blocked[ip]}.toList();
    if (good.isEmpty && cloudflareFallback && (pinned || bad.every(onCloudflare))) {
      final edge = await _cleanEdge();
      if (edge != null) good = [edge];
    }
    if (good.isEmpty) return answer;

    final out = Uint8List.fromList(answer);
    final replacement = ipBytes(good.first);
    for (final p in pos) {
      if (!good.contains(ipString(out.sublist(p, p + 4)))) out.setRange(p, p + 4, replacement);
    }
    if (qtype == 1) _replaced[name] = true;
    Log.add('dns', 'fixed $name -> ${good.join(', ')}');
    return out;
  }

  /// A site whose IPv4 addresses had to be replaced has its IPv6 ones in the same blocked network,
  /// and programs try IPv6 first. Answering "no IPv6" sends them to the IPv4 address that works.
  Future<bool> _ipv6Usable(String name) async {
    if (!_replaced.containsKey(name)) {
      try {
        final (a, _) = await doh.resolve(buildQuery(name));
        await fix(a, name, 1);
      } catch (_) {}
    }
    return !(_replaced[name] ?? false);
  }

  bool _due(String key) {
    final now = DateTime.now();
    final last = _checked[key];
    if (last != null && now.difference(last) < const Duration(minutes: 30)) return false;
    if (_checked.length > 20000) _checked.clear();
    _checked[key] = now;
    return true;
  }

  /// In the background: does [name] really work on its Cloudflare address [ip]? Some networks let
  /// the handshake through and cut the connection once data flows, for some sites on some ranges
  /// only, so the range test can't see it. If another edge serves the site, use that one instead.
  void _tryCloudflare(String ip, String name) {
    if (!_due('$ip $name')) return;
    _pending.add(name);
    () async {
      try {
        final r = await request(ip, name);
        if (r != 'reset' && r != 'stalled') return;
        final edge = await _cleanEdge();
        if (edge == null || edge == ip || await request(edge, name) != 'ok') return;
        _blocked[ip] = [edge];
        Log.add('dns', '$name gets cut off on $ip, using $edge for it');
        onChange?.call();
      } finally {
        _pending.remove(name);
      }
    }();
  }

  /// In the background: is [ip] blocked by address? If so, look for other addresses of [name].
  void _checkLater(String ip, String name) {
    if (!_due(ip)) return;
    () async {
      if (await handshake(ip, name) != 'reset') return;
      if (await handshake(ip, neutralSni, plain: true) != 'reset') return; // blocked by name: the proxy's job
      final others = <String>[];
      for (final other in await _otherAddresses(name, {ip})) {
        if (await handshake(other, name) != 'reset') others.add(other);
      }
      _blocked[ip] = others;
      Log.add('dns', 'blocked $ip for $name${others.isEmpty ? '' : ', next time ${others.join(', ')}'}');
    }();
  }

  Future<List<String>> _otherAddresses(String name, Set<String> seen) async {
    final answers = await Future.wait([
      for (final r in altResolvers)
        doh.resolve(buildQuery(name), using: [r]).then((a) => a.$1).catchError((_) => Uint8List(0)),
    ]);
    final found = <String>{};
    for (final a in answers) {
      if (a.length < 12) continue;
      for (final r in records(a)) {
        if (r.type == 1 && r.length == 4) found.add(ipString(a.sublist(r.offset, r.offset + 4)));
      }
    }
    return found.difference(seen).toList();
  }
}
