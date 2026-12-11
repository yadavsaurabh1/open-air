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
/// allowed name, and addresses in a blocked range go to an edge that works. Other addresses are
/// checked in the background; what that finds fixes the next lookup, never delays this one.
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

  final _ranges = <String, Future<bool>>{};
  Future<String?>? _edge;
  final _blocked = <String, List<String>>{}; // blocked by address -> other addresses of that site
  final _checked = <String, DateTime>{};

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
    final key = _range(ip);
    return _ranges[key] ??= handshake(ip, neutralSni, timeout: const Duration(milliseconds: 1500)).then((r) {
      if (r == 'reset') Log.add('dns', 'this network blocks Cloudflare $key.x.x, using another edge for it');
      if (r != 'reset' && r != 'ok' && r != 'alert') _ranges.remove(key);
      return r == 'reset';
    });
  }

  Future<String?> _cleanEdge() => _edge ??= () async {
    for (final ip in cloudflareClean) {
      if (await _rangeBlocked(ip)) continue;
      final r = await handshake(ip, neutralSni);
      if (r == 'ok' || r == 'alert') return ip;
    }
    _edge = null;
    return null;
  }();

  Future<Uint8List> fix(Uint8List answer, String name, int qtype) async {
    if ((qtype != 1 && qtype != 65) || rcode(answer) != 0) return answer;
    final pos = ipv4Positions(answer, qtype);
    final ips = {for (final p in pos) ipString(answer.sublist(p, p + 4))}.toList();
    if (ips.isEmpty) return answer;

    final verdicts = await Future.wait([
      for (final ip in ips)
        onCloudflare(ip)
            ? _rangeBlocked(ip).timeout(const Duration(seconds: 2), onTimeout: () => false)
            : Future.value(_blocked.containsKey(ip)),
    ]);
    final bad = {
      for (var i = 0; i < ips.length; i++)
        if (verdicts[i]) ips[i],
    };
    for (final ip in ips) {
      if (!onCloudflare(ip) && !bad.contains(ip)) _checkLater(ip, name);
    }
    if (bad.isEmpty) return answer;

    var good = ips.where((ip) => !bad.contains(ip)).toList();
    if (good.isEmpty) good = {for (final ip in bad) ...?_blocked[ip]}.toList();
    if (good.isEmpty && cloudflareFallback && bad.every(onCloudflare)) {
      final edge = await _cleanEdge();
      if (edge != null) good = [edge];
    }
    if (good.isEmpty) return answer;

    final out = Uint8List.fromList(answer);
    final replacement = ipBytes(good.first);
    for (final p in pos) {
      if (!good.contains(ipString(out.sublist(p, p + 4)))) out.setRange(p, p + 4, replacement);
    }
    Log.add('dns', 'fixed $name -> ${good.join(', ')}');
    return out;
  }

  /// In the background: is [ip] blocked by address? If so, look for other addresses of [name].
  void _checkLater(String ip, String name) {
    final now = DateTime.now();
    final last = _checked[ip];
    if (last != null && now.difference(last) < const Duration(minutes: 30)) return;
    if (_checked.length > 20000) _checked.clear();
    _checked[ip] = now;
    () async {
      if (await handshake(ip, name) != 'reset') return;
      if (await handshake(ip, neutralSni) != 'reset') return; // blocked by name: the proxy's job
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
