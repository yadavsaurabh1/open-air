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

import 'dart:convert';
import 'dart:io';

import '../dns/probe.dart';
import '../settings.dart';
import '../system/system.dart';

/// A system that can say which network this is itself (Android).
abstract class NetworkTeller {
  Future<Map?> network();
}

/// The network this device is on, or null when it can't be told. A Wi-Fi's name needs the location
/// permission on most systems, so it is only a bonus: the router and the network's own domain are
/// enough to know a place again.
Future<KnownNetwork?> identify(SystemNet system) async {
  try {
    if (system is NetworkTeller) {
      final m = await (system as NetworkTeller).network();
      return m == null ? null : KnownNetwork.fromJson(m);
    }
    if (Platform.isMacOS) return await _mac();
    if (Platform.isLinux) return await _linux();
    if (Platform.isWindows) return await _windows();
  } catch (_) {}
  return null;
}

Future<String> _out(String exe, List<String> args) async {
  try {
    final r = await Process.run(exe, args).timeout(const Duration(seconds: 8));
    return r.exitCode == 0 ? '${r.stdout}'.trim() : '';
  } catch (_) {
    return '';
  }
}

String _mac12(String text) {
  final m = RegExp(r'\b([0-9a-fA-F]{1,2}([:-][0-9a-fA-F]{1,2}){5})\b').firstMatch(text)?.group(1);
  if (m == null) return '';
  return m.split(RegExp('[:-]')).map((p) => p.padLeft(2, '0').toLowerCase()).join(':');
}

Future<KnownNetwork?> _mac() async {
  final nwi = await _out('scutil', ['--nwi']);
  final link = RegExp(r'^\s+(\w+) : flags', multiLine: true)
      .allMatches(nwi)
      .map((m) => m.group(1)!)
      .where((n) => !n.startsWith('utun'))
      .firstOrNull;
  if (link == null) return null;
  final router = await _out('ipconfig', ['getoption', link, 'router']);
  final got = await Future.wait([
    _out('arp', ['-n', router]),
    _out('ipconfig', ['getoption', link, 'domain_name']),
    _out('networksetup', ['-listallhardwareports']),
    _out('ipconfig', ['getsummary', link]),
  ]);
  final wifi = RegExp('Hardware Port: Wi-Fi\\nDevice: $link\\b').hasMatch(got[2]);
  final ssid = RegExp(r'^\s*SSID : (.+)$', multiLine: true).firstMatch(got[3])?.group(1)?.trim() ?? '';
  return KnownNetwork(
    kind: wifi ? 'wifi' : 'cable',
    gateway: router,
    mac: _mac12(got[0]),
    domain: got[1],
    ssid: ssid.startsWith('<') ? '' : ssid,
  );
}

Future<KnownNetwork?> _linux() async {
  final routes = await _out('ip', ['-4', 'route', 'show', 'default']);
  final m = RegExp(r'^default via (\S+) dev (\S+)', multiLine: true)
      .allMatches(routes)
      .where((m) => !RegExp(r'^(tun|xray|wg|tailscale)').hasMatch(m.group(2)!))
      .firstOrNull;
  if (m == null) return null;
  final gateway = m.group(1)!, link = m.group(2)!;
  final wifi = Directory('/sys/class/net/$link/wireless').existsSync();
  final got = await Future.wait([
    _out('ip', ['neigh', 'show', gateway, 'dev', link]),
    wifi ? _out('iw', ['dev', link, 'link']) : Future.value(''),
    wifi ? _out('iwgetid', ['-r', link]) : Future.value(''),
    _out('nmcli', ['-g', 'IP4.DOMAIN', 'device', 'show', link]),
  ]);
  return KnownNetwork(
    kind: wifi ? 'wifi' : 'cable',
    gateway: gateway,
    mac: _mac12(got[0]),
    ssid: RegExp(r'^\s*SSID: (.+)$', multiLine: true).firstMatch(got[1])?.group(1)?.trim() ?? got[2],
    domain: got[3].split(RegExp(r'[\s|]+')).first,
  );
}

Future<KnownNetwork?> _windows() async {
  final text = await _out('powershell', [
    '-NoProfile',
    '-NonInteractive',
    '-Command',
    r"$r = Get-NetRoute -DestinationPrefix 0.0.0.0/0 -ErrorAction SilentlyContinue | ? { $_.NextHop -ne '0.0.0.0' } | "
        r'Sort-Object { $_.RouteMetric + $_.InterfaceMetric } | Select-Object -First 1; if ($r) { $i = $r.ifIndex; '
        r'@{ gateway = $r.NextHop; '
        r'mac = [string](Get-NetNeighbor -InterfaceIndex $i -IPAddress $r.NextHop -ErrorAction SilentlyContinue).LinkLayerAddress; '
        r'name = [string](Get-NetConnectionProfile -InterfaceIndex $i -ErrorAction SilentlyContinue).Name; '
        r'domain = [string](Get-DnsClient -InterfaceIndex $i -ErrorAction SilentlyContinue).ConnectionSpecificSuffix; '
        r'wifi = [string](Get-NetAdapter -InterfaceIndex $i -ErrorAction SilentlyContinue).PhysicalMediaType } | ConvertTo-Json -Compress }',
  ]);
  if (text.isEmpty) return null;
  final j = jsonDecode(text) as Map;
  final wifi = '${j['wifi']}'.contains('802.11');
  return KnownNetwork(
    kind: wifi ? 'wifi' : 'cable',
    gateway: '${j['gateway'] ?? ''}',
    mac: _mac12('${j['mac'] ?? ''}'),
    domain: '${j['domain'] ?? ''}',
    // Windows names a network after its Wi-Fi; "Network 2" and the like say nothing
    ssid: wifi && !RegExp(r'^(Network|Unidentified)').hasMatch('${j['name']}') ? '${j['name'] ?? ''}' : '',
  );
}

// Sites filters like to block and internet providers don't, and two nobody blocks.
const _oftenBlocked = [
  'www.reddit.com',
  'store.steampowered.com',
  'www.twitch.tv',
  'www.epicgames.com',
  'www.roblox.com',
  'discord.com',
];
const _neverBlocked = ['www.google.com', 'www.microsoft.com'];

/// Whether this network keeps sites from opening. Null when it can't be told, because nothing opens at
/// all. Unblock and WARP have to be off, or the answer would be about them.
Future<bool?> blocksSites() async {
  Future<String> one(String host) async {
    try {
      final ips = await InternetAddress.lookup(host, type: InternetAddressType.IPv4).timeout(const Duration(seconds: 5));
      final a = ips.first.rawAddress;
      // a filter's DNS answers with nothing, or with an address of its own
      if (a[0] == 0 || a[0] == 127 || a[0] == 10 || (a[0] == 192 && a[1] == 168)) return 'reset';
      return await handshake(ips.first.address, host, verify: true, plain: true, timeout: const Duration(seconds: 5));
    } catch (e) {
      return classify(e);
    }
  }

  for (var i = 0; i < 2; i++) {
    final sure = await Future.wait(_neverBlocked.map(one));
    if (sure.contains('ok')) {
      final got = await Future.wait(_oftenBlocked.map(one));
      // one can be down, or cut by chance
      return got.where((r) => r != 'ok').length >= 2;
    }
    await Future.delayed(const Duration(seconds: 3));
  }
  return null;
}
