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

import '../settings.dart';

/// Reading the site name out of a connection's first message, so rules work on connections that
/// arrive by address. Routing only: where the connection goes to stays as the app asked.
const sniffing = {
  'enabled': true,
  'destOverride': ['http', 'tls', 'quic'],
  'routeOnly': true,
};

/// Xray's routing for the user's rules on what comes in by [inbounds]. [out] and [udpOut] name the
/// outbound for each way; a way without one is left to the rules after these. Sites come before
/// apps: a site is the more exact wish.
List<Map<String, dynamic>> ruleRouting(
  List<Rule> rules, {
  required List<String> inbounds,
  required Map<String, String> out,
  Map<String, String>? udpOut,
  bool apps = true,
}) {
  final result = <Map<String, dynamic>>[];
  void add(String key, List<String> values, String way) {
    if (values.isEmpty) return;
    final tcp = out[way], udp = (udpOut ?? out)[way];
    if (tcp == udp) {
      if (tcp != null) result.add({'inboundTag': inbounds, key: values, 'outboundTag': tcp});
      return;
    }
    if (tcp != null) result.add({'inboundTag': inbounds, 'network': 'tcp', key: values, 'outboundTag': tcp});
    if (udp != null) result.add({'inboundTag': inbounds, 'network': 'udp', key: values, 'outboundTag': udp});
  }

  bool ip(Rule r) => RegExp(r'^[0-9.]+$').hasMatch(r.value);
  for (final way in Rule.ways) {
    final sites = rules.where((r) => !r.app && r.way == way);
    add('domain', [for (final r in sites) if (!ip(r)) 'domain:${r.value}'], way);
    add('ip', [for (final r in sites) if (ip(r)) r.value], way);
  }
  if (apps) {
    for (final way in Rule.ways) {
      add('process', [for (final r in rules) if (r.app && r.way == way) r.value], way);
    }
  }
  return result;
}
