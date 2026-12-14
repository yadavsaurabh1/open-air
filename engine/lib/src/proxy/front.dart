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

import '../settings.dart';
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
/// Only the ports the filter reads go through the split proxy, as openair-divert does on Windows:
/// ByeDPI's tricks are made for web and game servers and can upset other protocols.
Map<String, dynamic> frontConfig({
  required int port,
  required int? dnsPort,
  int? proxyPort,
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
          {
            'inboundTag': ['tun'],
            'process': ['ciadpi', 'openair-engine', ...exclude],
            'outboundTag': 'direct',
          },
        ],
        {
          'network': 'tcp',
          'port': [80, ...divertPorts].join(','),
          'outboundTag': 'out',
        },
        {'network': 'tcp', 'outboundTag': 'direct'},
        {'type': 'field', 'network': 'udp', 'outboundTag': 'direct'},
      ],
    },
  };
}
