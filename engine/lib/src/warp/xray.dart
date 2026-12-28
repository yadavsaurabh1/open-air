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

import '../traffic.dart';

import 'dart:convert';
import 'dart:io';

import '../proxy/front.dart' show plainSign;
import '../proxy/rules.dart';
import '../settings.dart';
import 'account.dart';
import 'masque.dart';
import 'noise.dart';
import 'quic.dart';

// Anycast: where an address lands depends on the network's routing. On our test network the
// 8.x ones reached Mumbai/Delhi/Kolkata, 188.114.x Singapore or Marseille, 162.159.x was blocked.
const warpEndpoints = [
  '8.34.146.239:2408',
  '8.34.146.239:500',
  '8.34.146.100:2408',
  '8.34.70.1:2408',
  '8.39.125.1:2408',
  '8.39.204.1:2408',
  '8.47.69.1:2408',
  '8.35.211.1:2408',
  '188.114.96.1:2408',
  '188.114.97.1:2408',
  '188.114.98.1:2408',
  '188.114.99.1:2408',
  '162.159.192.1:2408',
  '162.159.193.1:2408',
  '162.159.195.1:2408',
];

const colos = {
  'BOM': 'Mumbai',
  'DEL': 'Delhi',
  'MAA': 'Chennai',
  'CCU': 'Kolkata',
  'BLR': 'Bengaluru',
  'HYD': 'Hyderabad',
  'AMD': 'Ahmedabad',
  'COK': 'Kochi',
  'NAG': 'Nagpur',
  'PAT': 'Patna',
  'IXC': 'Chandigarh',
  'BBI': 'Bhubaneswar',
  'KTM': 'Kathmandu',
  'CMB': 'Colombo',
  'DAC': 'Dhaka',
  'KHI': 'Karachi',
  'SIN': 'Singapore',
  'KUL': 'Kuala Lumpur',
  'BKK': 'Bangkok',
  'HKG': 'Hong Kong',
  'NRT': 'Tokyo',
  'DXB': 'Dubai',
  'FRA': 'Frankfurt',
  'AMS': 'Amsterdam',
  'LHR': 'London',
  'CDG': 'Paris',
  'MRS': 'Marseille',
  'SJC': 'San Jose',
  'LAX': 'Los Angeles',
  'IAD': 'Ashburn',
};

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

/// The disguise as Xray finalmask noise. Templates stay templates so Xray redraws the random
/// parts each time; QUIC Initials are built here because Xray has no tag for them.
Future<List<Map<String, String>>> xrayNoises(Noise n) async {
  final delay = n.delay.isZero ? null : '${n.delay}';
  Map<String, String> item(Map<String, String> m) => {...m, 'delay': ?delay};
  final out = <Map<String, String>>[
    for (final t in n.packets)
      t.contains('<qi')
          ? item({'type': 'hex', 'packet': _hex(await expandPacket(t))})
          : item({'type': 'exp', 'packet': t.replaceAll('0x', '')}),
  ];
  final count = n.count.pick();
  if (n.mode == 'quic') {
    for (final p in await quicInitials(n.sni, count)) {
      out.add(item({'type': 'hex', 'packet': _hex(p)}));
    }
  } else if (!n.size.isZero) {
    for (var i = 0; i < count; i++) {
      out.add(
        item(
          n.mode == 'knocker'
              ? {'type': 'exp', 'packet': '<b 0000000108><r 8><b 000044d0><r ${n.size.from}-${n.size.to}>'}
              : {'rand': '${n.size}'},
        ),
      );
    }
  }
  return out;
}

Map<String, dynamic> _wg(
  String tag,
  WarpAccount a,
  String endpoint,
  int mtu, {
  String? via,
  List<Map<String, String>> noise = const [],
}) => {
  'tag': tag,
  'protocol': 'wireguard',
  'settings': {
    'secretKey': a.privateKey,
    'address': ['${a.v4}/32', if (a.v6.isNotEmpty) '${a.v6}/128'],
    'mtu': mtu,
    'domainStrategy': 'ForceIPv4',
    'peers': [
      {'publicKey': a.peerPublicKey, 'endpoint': endpoint, 'keepAlive': 25},
    ],
  },
  'streamSettings': {
    if (via != null) 'sockopt': {'dialerProxy': via},
    if (noise.isNotEmpty)
      'finalmask': {
        'udp': [
          {
            'type': 'noise',
            'settings': {'reset': '90-110', 'noise': noise},
          },
        ],
      },
  },
};

const privateRanges = [
  '10.0.0.0/8',
  '172.16.0.0/12',
  '192.168.0.0/16',
  '169.254.0.0/16',
  '100.64.0.0/10',
  '224.0.0.0/4',
  'fc00::/7',
  'fe80::/10',
  'ff00::/8',
];

/// Android: the VPN's DNS server. hev-socks5-tunnel hands queries to it to the SOCKS port like any
/// other UDP, and Xray answers them itself with real IPv4 addresses (and nothing for other types).
/// Apps then talk to real addresses, which P2P apps need: they log in to a server by name and reach
/// the camera or peer from the same socket.
const vpnDns = '198.18.0.2';

const vpnDnsOutbound = {
  'tag': 'dns-out',
  'protocol': 'dns',
  'settings': {
    'rules': [
      {'action': 'return', 'qType': 28},
    ],
  },
};

const vpnDnsRule = {
  'inboundTag': ['socks'],
  'ip': ['$vpnDns/32'],
  'port': '53',
  'outboundTag': 'dns-out',
};

/// [exit]: a second account reached through the first tunnel (WARP in WARP).
/// [tun]: also take over the whole device. Xray binds its own sockets to the real interface, so
/// the tunnel's packets never loop back in. Local networks and [exclude]d apps go around WARP.
/// [masque]: the tunnel is usque's SOCKS port, not a WireGuard peer. usque is its own program, so
/// on a TUN its packets to Cloudflare are sent around the tunnel by address.
/// [rules]: the user's own, for what the whole device sends: the TUN, or on Android a port of its own
/// ([devicePort]), so the plain one stays all WARP. [unblockPort]: the split proxy, where there is one;
/// otherwise Unblock works on what leaves the computer.
Future<Map<String, dynamic>> xrayConfig(
  WarpAccount? a,
  WarpSettings w,
  String endpoint,
  int port,
  Noise noise, {
  WarpAccount? exit,
  bool tun = false,
  (MasqueAccount, int)? masque,
  List<Rule> rules = const [],
  int? devicePort,
  int? unblockPort,
  bool? android,
}) async {
  android ??= Platform.isAndroid;
  final device = [if (tun) 'tun', if (devicePort != null) 'device'];
  final sorts = rules.isNotEmpty && device.isNotEmpty;
  final noises = masque != null ? const <Map<String, String>>[] : await xrayNoises(noise);
  final out = exit != null ? 'exit' : 'warp';
  return {
    'log': {'loglevel': 'warning', 'access': 'none'},
    ...xrayStats(port + statsPortOffset),
    'inbounds': [
      {
        'tag': 'socks',
        'listen': '127.0.0.1',
        'port': port,
        'protocol': 'socks',
        'settings': {'udp': true},
      },
      if (devicePort != null)
        {
          'tag': 'device',
          'listen': '127.0.0.1',
          'port': devicePort,
          'protocol': 'socks',
          'settings': {'udp': true},
          'sniffing': sniffing,
        },
      if (tun)
        {
          'tag': 'tun',
          'protocol': 'tun',
          'settings': {
            // usque's own packets cross this too. Over HTTP/3 they are 1350 bytes and up and may not be
            // split, so a smaller limit loses every full one without an error.
            'mtu': masque != null ? 1500 : w.mtu,
            'gateway': ['172.19.0.1/30', 'fdfe:dcba:9876::1/126'],
            'autoSystemRoutingTable': ['0.0.0.0/0', '::/0'],
            'autoOutboundsInterface': 'auto',
          },
          if (sorts) 'sniffing': sniffing,
        },
    ],
    'outbounds': [
      if (exit != null) _wg('exit', exit, '162.159.192.1:2408', w.mtu - 80, via: 'warp'),
      if (masque != null)
        {
          'tag': 'warp',
          'protocol': 'socks',
          'settings': {
            'servers': [
              {'address': '127.0.0.1', 'port': masque.$2},
            ],
          },
        }
      else
        _wg('warp', a!, endpoint, w.mtu, noise: noises),
      {'tag': 'direct', 'protocol': 'freedom'},
      if (sorts) ...[
        {
          'tag': 'plain',
          'protocol': 'freedom',
          if (plainSign().isNotEmpty) 'streamSettings': {'sockopt': plainSign()},
        },
        if (unblockPort != null)
          {
            'tag': 'unblock',
            'protocol': 'socks',
            'settings': {
              'servers': [
                {'address': '127.0.0.1', 'port': unblockPort},
              ],
            },
          },
      ],
      if (android) vpnDnsOutbound,
    ],
    'routing': {
      'rules': [
        if (android) ...[
          vpnDnsRule,
          if (devicePort != null) {...vpnDnsRule, 'inboundTag': ['device']},
        ],
        if (tun && masque != null)
          {
            'inboundTag': ['tun'],
            'ip': masque.$1.endpoints,
            'outboundTag': 'direct',
          },
        if (tun)
          {
            'inboundTag': ['tun'],
            'ip': privateRanges,
            'outboundTag': 'direct',
          },
        if (tun && w.exclude.isNotEmpty)
          {
            'inboundTag': ['tun'],
            'process': w.exclude,
            'outboundTag': sorts ? 'plain' : 'direct',
          },
        if (sorts) ...[
          {'inboundTag': device, 'ip': privateRanges, 'outboundTag': 'direct'},
          ...ruleRouting(
            rules,
            inbounds: device,
            apps: !android,
            out: {'warp': out, 'direct': 'plain', 'unblock': unblockPort != null ? 'unblock' : 'direct'},
            udpOut: {'warp': out, 'direct': 'plain', 'unblock': 'direct'},
          ),
        ],
        {
          'inboundTag': ['socks', ...device],
          'outboundTag': out,
        },
      ],
    },
  };
}

/// Write an Xray config for this endpoint; readable only by us (it holds the WARP key).
String writeConfig(String dir, Map<String, dynamic> cfg, String tag) {
  final path = '$dir${Platform.pathSeparator}xray-$tag.json';
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(jsonEncode(cfg));
  if (!Platform.isWindows) Process.runSync('chmod', ['600', path]);
  return path;
}
