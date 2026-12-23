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

import 'dart:io';

import '../settings.dart';
import '../traffic.dart';
import '../warp/xray.dart' show privateRanges, vpnDnsOutbound, vpnDnsRule;
import 'rules.dart';

/// Android sends app traffic to a SOCKS port with site names, so the names never pass the DNS fix.
/// This Xray looks them up through it, then hands the addresses to the split proxy (or straight
/// out when the split proxy is off).
///
/// [tun] (Windows): also take every program's traffic, since games and launchers ignore the system
/// proxy. TCP goes to the split proxy; UDP, local networks, the split proxy's own connections and
/// [exclude]d apps go straight out on the real interface.
///
/// [udpPort] (Android): OpenAir's relay, which sends UDP out itself so it can disguise each new flow
/// the way a filter that drops games part way needs.
///
/// [rules]: the user's own. What they send to WARP goes to [warpPort]. [onlyPort] is an Unblock with no
/// WARP behind it. On Windows and Linux ([packets]) Unblock works on what leaves the computer, so
/// there everything simply goes out, and what must not be disguised carries a sign the packet helper
/// knows. [keepNames]: hand site names on as they came, for a proxy that remembers places by name.
///
/// Every TCP port goes through the split proxy. The filter reads more than the web ports (BGMI's
/// login on 17500 got its block page), and a port list meant chasing each app. Local and campus
/// addresses go straight out: they don't cross the filter, and a decoy could reach a server that
/// close.
Map<String, dynamic> frontConfig({
  required int port,
  required int? dnsPort,
  int? proxyPort,
  int? udpPort,
  bool tun = false,
  int mtu = 1500,
  List<String> exclude = const [],
  List<Rule> rules = const [],
  int? warpPort,
  int? onlyPort,
  bool packets = false,
  bool keepNames = false,
  bool? android,
}) {
  android ??= Platform.isAndroid;
  final inbounds = ['socks', if (tun) 'tun'];
  // where Unblock works on packets, only what follows the system proxy goes to [proxyPort], the WARP
  // backup: its own connections come back in through the tunnel and have to get out
  final through = !packets && keepNames && proxyPort != null ? 'split' : 'out';
  const ipv4 = {'domainStrategy': 'UseIPv4'};
  return {
    'log': {'loglevel': 'warning', 'access': 'none'},
    ...xrayStats(port + statsPortOffset),
    'dns': {
      'servers': [
        dnsPort == null ? 'localhost' : {'address': '127.0.0.1', 'port': dnsPort},
      ],
      'queryStrategy': 'UseIPv4',
    },
    'inbounds': [
      {
        'tag': 'socks',
        'listen': '127.0.0.1',
        'port': port,
        'protocol': 'socks',
        'settings': {'udp': true},
        if (rules.isNotEmpty) 'sniffing': sniffing,
      },
      if (tun)
        {
          'tag': 'tun',
          'protocol': 'tun',
          'settings': {
            'mtu': mtu,
            // IPv4 only: the split proxy leaves from the real adapter's IPv4 address, and an IPv6
            // route here would make programs try IPv6 addresses that then go nowhere
            'gateway': ['172.19.0.1/30'],
            'autoSystemRoutingTable': ['0.0.0.0/0'],
            'autoOutboundsInterface': 'auto',
          },
          if (rules.isNotEmpty) 'sniffing': sniffing,
        },
    ],
    'outbounds': [
      {
        'tag': 'out',
        'protocol': 'freedom',
        'streamSettings': {
          'sockopt': {...ipv4, if (proxyPort != null && !packets) 'dialerProxy': 'split'},
        },
      },
      {
        'tag': 'direct',
        'protocol': 'freedom',
        'streamSettings': {
          'sockopt': {...ipv4, if (packets) ...plainSign()},
        },
      },
      if (warpPort != null) _socks('warp', warpPort),
      if (onlyPort != null) _socks('only', onlyPort),
      if (proxyPort != null)
        _socks('split', proxyPort),
      if (udpPort != null) _socks('udp', udpPort),
      if (android) vpnDnsOutbound,
    ],
    'routing': {
      'rules': [
        if (android) vpnDnsRule,
        if (tun) ...[
          {
            'inboundTag': ['tun'],
            'ip': privateRanges,
            'outboundTag': 'direct',
          },
          // Xray can't tell which program a connection belongs to on macOS, and says so every time
          if (!Platform.isMacOS) ...[
            if (packets)
              {
                'inboundTag': ['tun'],
                'process': ['ciadpi', 'openair-engine', 'xray', 'usque'],
                'outboundTag': 'out',
              },
            if (!packets || exclude.isNotEmpty)
              {
                'inboundTag': ['tun'],
                'process': [if (!packets) ...['ciadpi', 'openair-engine'], ...exclude],
                'outboundTag': 'direct',
              },
          ],
        ],
        // a rule can't send the local network anywhere else
        if (rules.isNotEmpty) {'inboundTag': inbounds, 'ip': privateRanges, 'outboundTag': 'direct'},
        ...ruleRouting(
          rules,
          inbounds: inbounds,
          apps: !android,
          out: {'direct': 'direct', if (warpPort != null) 'warp': 'warp', 'unblock': onlyPort != null ? 'only' : through},
          udpOut: {
            'direct': 'direct',
            if (warpPort != null) 'warp': 'warp',
            'unblock': udpPort != null ? 'udp' : packets ? 'out' : 'direct',
          },
        ),
        {'network': 'tcp', 'ip': privateRanges, 'outboundTag': 'direct'},
        if (packets && proxyPort != null) {'inboundTag': ['socks'], 'network': 'tcp', 'outboundTag': 'split'},
        {'network': 'tcp', 'outboundTag': through},
        if (udpPort != null) {'network': 'udp', 'ip': privateRanges, 'outboundTag': 'direct'},
        {'type': 'field', 'network': 'udp', 'outboundTag': udpPort != null ? 'udp' : packets ? 'out' : 'direct'},
      ],
    },
  };
}

Map<String, dynamic> _socks(String tag, int port) => {
  'tag': tag,
  'protocol': 'socks',
  'settings': {
    'servers': [
      {'address': '127.0.0.1', 'port': port},
    ],
  },
};

/// Socket options that tell openair-divert to leave a connection as it is: its own mark on Linux, a
/// time to live nothing else uses on Windows (divert/windows.c).
Map<String, dynamic> plainSign() => {
  if (Platform.isLinux) 'mark': 0x20000000,
  if (Platform.isWindows)
    'customSockopt': [
      {'system': 'windows', 'type': 'int', 'level': '0', 'opt': '4', 'value': '125'},
    ],
};
