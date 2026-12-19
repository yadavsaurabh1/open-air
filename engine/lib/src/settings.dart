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

// What the user chose. The engine turns this into running processes and system settings.

import 'dart:io';

/// Ports the campus filter inspects by server name, not only 443. Games talk to their servers on
/// these too: Riot chat and match 2099/5222/5223/8393-8400, HoYoverse 8088, Nightreign 10901,
/// Steam 27015-27040. Taken from NetUnblock's port list.
/// Write [text] to a file beside [path] and move it into place, so a power cut can't leave half a file.
void writeWhole(String path, String text) {
  final f = File(path);
  f.parent.createSync(recursive: true);
  final temp = File('$path.tmp')..writeAsStringSync(text, flush: true);
  temp.renameSync(path);
}

const divertPorts = <int>[
  443,
  2099,
  5222,
  5223,
  8088,
  10901,
  8393, 8394, 8395, 8396, 8397, 8398, 8399, 8400,
  27015, 27016, 27017, 27018, 27019, 27020, 27021, 27022, 27023, 27024, 27025,
  27026, 27027, 27028, 27029, 27030, 27031, 27032, 27033, 27034, 27035, 27036,
  27037, 27038, 27039, 27040,
];

/// UDP game servers whose flows get junk up front (Windows only for now): Riot's match servers,
/// which the campus filter let run a few packets and then dropped.
const divertUdpPorts = ['7000-8000'];

bool _olderDefault(Map<String, dynamic> j) {
  final v = j['v'] ?? 1, m = j['method'];
  if (v < 2 && (m == 'tlsrec' || m == 'fake')) return true;
  return v < 3 && Platform.isMacOS && m == 'tlsrec'; // macOS had no decoy before version 3
}

class ProxySettings {
  /// Every platform can send decoys: ByeDPI on Windows, Linux and Android, openair-divert's proxy
  /// on macOS (ByeDPI can't there).
  static bool get canFake => true;

  bool enabled;
  String method; // auto | fake | tlsrec | tlsrec_split | tlsrec_disorder | split | disorder | custom
  int position; // byte where the split happens
  int fakeTtl; // how many hops a decoy travels: past the filter, short of the site
  bool autoRetry; // ByeDPI -A torst: on a reset, reconnect with the same trick
  String customArgs; // used when method == custom
  int port;

  ProxySettings({
    this.enabled = true,
    String? method,
    this.position = 1,
    this.fakeTtl = 4,
    this.autoRetry = false,
    this.customArgs = '',
    this.port = 1080,
  }) : method = method ?? (canFake ? 'auto' : 'tlsrec');

  List<String> desyncArgs() {
    final p = '$position';
    const again = ['-A', 'torst,ssl_err'];
    // The decoy is a copy of the real hello with the name swapped for an allowed one. ByeDPI's
    // built-in one (a www.wikipedia.org hello) has its own session id, and the campus filter now
    // cuts some of those connections right after the handshake.
    final decoy = ['-f', '-1', '-t', '$fakeTtl', '-Q', 'orig', '-n', 'www.google.com'];
    final group = switch (method) {
      // Decoy only, retried. Auto used to add a 1-byte TLS record split (-r 1), but the campus
      // filter now lets such a connection finish its handshake and then drops it, so most sites
      // hung, even ones that aren't blocked.
      'auto' || 'fake' when canFake => [...decoy, ...again, ...decoy, ...again, ...decoy],
      'tlsrec_split' => ['-r', p, '-s', p],
      'tlsrec_disorder' => ['-r', p, '-d', p],
      'split' => ['-s', p],
      'disorder' => ['-d', p],
      'custom' => customArgs.trim().split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList(),
      _ => ['-r', p],
    };
    final ownRetries = canFake && (method == 'auto' || method == 'fake');
    return autoRetry && !ownRetries ? [...group, '-A', 'torst', ...group] : group;
  }

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'method': method,
    'position': position,
    'fakeTtl': fakeTtl,
    'autoRetry': autoRetry,
    'customArgs': customArgs,
    'port': port,
    'v': 3,
  };

  factory ProxySettings.fromJson(Map<String, dynamic> j) => ProxySettings(
    enabled: j['enabled'] ?? true,
    // the default has changed since these were saved: an older default follows it
    method: _olderDefault(j) ? null : j['method'],
    position: j['position'] ?? 1,
    fakeTtl: j['fakeTtl'] ?? 4,
    autoRetry: j['autoRetry'] ?? false,
    customArgs: j['customArgs'] ?? '',
    port: j['port'] ?? 1080,
  );
}

class DnsSettings {
  bool enabled;
  List<String> resolvers; // cloudflare | google | quad9 | custom
  String customUrl; // a DoH URL, used when resolvers contains "custom"
  bool fixAddresses; // swap addresses the network blocks for ones that work
  bool cloudflareFallback; // for Cloudflare sites with every address blocked
  int port; // where the local DNS server listens (53 on macOS and Windows)

  DnsSettings({
    this.enabled = true,
    List<String>? resolvers,
    this.customUrl = '',
    this.fixAddresses = true,
    this.cloudflareFallback = true,
    this.port = 53,
  }) : resolvers = resolvers ?? ['cloudflare', 'google'];

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'resolvers': resolvers,
    'customUrl': customUrl,
    'fixAddresses': fixAddresses,
    'cloudflareFallback': cloudflareFallback,
    'port': port,
  };

  factory DnsSettings.fromJson(Map<String, dynamic> j) => DnsSettings(
    enabled: j['enabled'] ?? true,
    resolvers: (j['resolvers'] as List?)?.cast<String>(),
    customUrl: j['customUrl'] ?? '',
    fixAddresses: j['fixAddresses'] ?? true,
    cloudflareFallback: j['cloudflareFallback'] ?? true,
    port: j['port'] ?? 53,
  );
}

class UnblockSettings {
  bool enabled;
  String applyTo; // system | apps (desktop only)
  List<String> bypass; // never through the proxy
  List<String> exclude; // Android: apps that skip the VPN while Unblock carries it
  ProxySettings proxy;
  DnsSettings dns;

  UnblockSettings({
    this.enabled = false,
    this.applyTo = 'system',
    List<String>? bypass,
    List<String>? exclude,
    ProxySettings? proxy,
    DnsSettings? dns,
  }) : exclude = exclude ?? [],
       bypass =
           bypass ??
           ['localhost', '127.0.0.1', '*.local', '10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16', '169.254.0.0/16'],
       proxy = proxy ?? ProxySettings(),
       dns = dns ?? DnsSettings();

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'applyTo': applyTo,
    'bypass': bypass,
    'exclude': exclude,
    'proxy': proxy.toJson(),
    'dns': dns.toJson(),
  };

  factory UnblockSettings.fromJson(Map<String, dynamic> j) => UnblockSettings(
    enabled: j['enabled'] ?? false,
    applyTo: j['applyTo'] ?? 'system',
    bypass: (j['bypass'] as List?)?.cast<String>(),
    exclude: (j['exclude'] as List?)?.cast<String>(),
    proxy: ProxySettings.fromJson(Map<String, dynamic>.from(j['proxy'] ?? {})),
    dns: DnsSettings.fromJson(Map<String, dynamic>.from(j['dns'] ?? {})),
  );
}

class WarpSettings {
  bool enabled;
  String applyTo; // system (a VPN for the whole device) | apps (a SOCKS proxy; desktop only)
  // Apps that skip WARP's system-wide tunnel: Android package names, or process names on desktop.
  List<String> exclude;
  List<String> locations; // colo codes; empty = anywhere
  bool strictLocation;
  String endpoint; // auto | ip:port
  String protocol; // awg | wireguard | masque
  String masqueTransport; // auto | h3 | h2
  String disguise; // a noise preset name, or custom
  List<String> customPackets;
  String customMode; // raw | knocker | quic
  String customCount, customSize, customDelay;
  String customSni;
  bool searchDisguise;
  bool deepScan;
  int scanBudget;
  List<int> ports; // empty = all known WARP ports
  bool double;
  int port;
  int mtu;

  WarpSettings({
    this.enabled = false,
    this.applyTo = 'system',
    List<String>? exclude,
    List<String>? locations,
    this.strictLocation = false,
    this.endpoint = 'auto',
    this.protocol = 'awg',
    this.masqueTransport = 'auto',
    this.disguise = 'awg',
    List<String>? customPackets,
    this.customMode = 'raw',
    this.customCount = '4',
    this.customSize = '40-70',
    this.customDelay = '5-15',
    this.customSni = 'www.google.com',
    this.searchDisguise = true,
    this.deepScan = true,
    this.scanBudget = 200,
    List<int>? ports,
    this.double = false,
    this.port = 1090,
    this.mtu = 1280,
  }) : exclude = exclude ?? [],
       locations = locations ?? ['BOM', 'DEL', 'CCU', 'MAA', 'BLR', 'HYD'],
       customPackets = customPackets ?? [],
       ports = ports ?? [];

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'applyTo': applyTo,
    'exclude': exclude,
    'locations': locations,
    'strictLocation': strictLocation,
    'endpoint': endpoint,
    'protocol': protocol,
    'masqueTransport': masqueTransport,
    'disguise': disguise,
    'customPackets': customPackets,
    'customMode': customMode,
    'customCount': customCount,
    'customSize': customSize,
    'customDelay': customDelay,
    'customSni': customSni,
    'searchDisguise': searchDisguise,
    'deepScan': deepScan,
    'scanBudget': scanBudget,
    'ports': ports,
    'double': double,
    'port': port,
    'mtu': mtu,
  };

  factory WarpSettings.fromJson(Map<String, dynamic> j) {
    final d = WarpSettings();
    var disguise = j['disguise'] ?? d.disguise;
    // Before protocols existed, plain WireGuard was the 'none' disguise.
    final protocol = j['protocol'] ?? (disguise == 'none' ? 'wireguard' : d.protocol);
    if (disguise == 'none') disguise = d.disguise;
    return WarpSettings(
      enabled: j['enabled'] ?? d.enabled,
      applyTo: j['applyTo'] ?? d.applyTo,
      exclude: (j['exclude'] as List?)?.cast<String>(),
      locations: (j['locations'] as List?)?.cast<String>(),
      strictLocation: j['strictLocation'] ?? d.strictLocation,
      endpoint: j['endpoint'] ?? d.endpoint,
      protocol: protocol,
      masqueTransport: j['masqueTransport'] ?? d.masqueTransport,
      disguise: disguise,
      customPackets: (j['customPackets'] as List?)?.cast<String>(),
      customMode: j['customMode'] ?? d.customMode,
      customCount: j['customCount'] ?? d.customCount,
      customSize: j['customSize'] ?? d.customSize,
      customDelay: j['customDelay'] ?? d.customDelay,
      customSni: j['customSni'] ?? d.customSni,
      searchDisguise: j['searchDisguise'] ?? d.searchDisguise,
      deepScan: j['deepScan'] ?? d.deepScan,
      scanBudget: j['scanBudget'] ?? d.scanBudget,
      ports: (j['ports'] as List?)?.cast<int>(),
      double: j['double'] ?? d.double,
      port: j['port'] ?? d.port,
      mtu: j['mtu'] ?? d.mtu,
    );
  }
}

/// Windows: what happens while a game runs.
class GamingSettings {
  bool enabled;
  List<String> games; // program file names added by the user, on top of the known ones
  bool capUpload;
  int capMbps;
  bool priority;
  bool mark;
  bool power; // full-performance power plan while a game runs, on battery too

  GamingSettings({
    this.enabled = false,
    List<String>? games,
    this.capUpload = false,
    this.capMbps = 2,
    this.priority = false,
    this.mark = false,
    this.power = false,
  }) : games = games ?? [];

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'games': games,
    'capUpload': capUpload,
    'capMbps': capMbps,
    'priority': priority,
    'mark': mark,
    'power': power,
  };

  factory GamingSettings.fromJson(Map<String, dynamic> j) => GamingSettings(
    enabled: j['enabled'] ?? false,
    games: (j['games'] as List?)?.cast<String>(),
    capUpload: j['capUpload'] ?? false,
    capMbps: j['capMbps'] ?? 2,
    priority: j['priority'] ?? false,
    mark: j['mark'] ?? false,
    power: j['power'] ?? false,
  );
}

class Settings {
  UnblockSettings unblock;
  WarpSettings warp;
  GamingSettings gaming;

  Settings({UnblockSettings? unblock, WarpSettings? warp, GamingSettings? gaming})
    : unblock = unblock ?? UnblockSettings(),
      warp = warp ?? WarpSettings(),
      gaming = gaming ?? GamingSettings();

  Map<String, dynamic> toJson() => {'unblock': unblock.toJson(), 'warp': warp.toJson(), 'gaming': gaming.toJson()};

  factory Settings.fromJson(Map<String, dynamic> j) => Settings(
    unblock: UnblockSettings.fromJson(Map<String, dynamic>.from(j['unblock'] ?? {})),
    warp: WarpSettings.fromJson(Map<String, dynamic>.from(j['warp'] ?? {})),
    gaming: GamingSettings.fromJson(Map<String, dynamic>.from(j['gaming'] ?? {})),
  );

  Settings copy() => Settings.fromJson(toJson());
}
