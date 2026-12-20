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

import 'dart:io';

import '../traffic.dart';
import '../warp/xray.dart' show privateRanges, vpnDnsOutbound, vpnDnsRule;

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
  bool? android,
}) {
  android ??= Platform.isAndroid;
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
        },
    ],
    'outbounds': [
      {
        'tag': 'out',
        'protocol': 'freedom',
        'streamSettings': {
          'sockopt': {...ipv4, if (proxyPort != null) 'dialerProxy': 'split'},
        },
      },
      {
        'tag': 'direct',
        'protocol': 'freedom',
        'streamSettings': {'sockopt': ipv4},
      },
      if (proxyPort != null)
        {
          'tag': 'split',
          'protocol': 'socks',
          'settings': {
            'servers': [
              {'address': '127.0.0.1', 'port': proxyPort},
            ],
          },
        },
      if (udpPort != null)
        {
          'tag': 'udp',
          'protocol': 'socks',
          'settings': {
            'servers': [
              {'address': '127.0.0.1', 'port': udpPort},
            ],
          },
        },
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
          if (!Platform.isMacOS)
            {
              'inboundTag': ['tun'],
              'process': ['ciadpi', 'openair-engine', ...exclude],
              'outboundTag': 'direct',
            },
        ],
        {'network': 'tcp', 'ip': privateRanges, 'outboundTag': 'direct'},
        {'network': 'tcp', 'outboundTag': 'out'},
        if (udpPort != null) {'network': 'udp', 'ip': privateRanges, 'outboundTag': 'direct'},
        {'type': 'field', 'network': 'udp', 'outboundTag': udpPort != null ? 'udp' : 'direct'},
      ],
    },
  };
}
