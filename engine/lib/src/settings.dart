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

// What the user chose. The engine turns this into running processes and system settings.

import 'dart:io';

/// Write [text] to a file beside [path] and move it into place, so a power cut can't leave half a file.
void writeWhole(String path, String text) {
  final f = File(path);
  f.parent.createSync(recursive: true);
  final temp = File('$path.tmp')..writeAsStringSync(text, flush: true);
  temp.renameSync(path);
}

/// UDP ports whose new flows get a disguise up front on Windows and Linux: all of them but DNS, time
/// and QUIC, the same as the relay on Android. The campus filter lets a game's flow run a few packets
/// and then drops it.
const divertUdpPorts = ['1-52', '54-122', '124-442', '444-852', '854-65535'];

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

  // What goes ahead of a connection that is neither TLS nor HTTP, such as a game's own protocol.
  // A TLS decoy there got BGMI's ports reset about one time in three, and with no decoy its main
  // connection was starved after the first answer. The filter leaves a connection that opens like
  // SSH alone. ByeDPI sends only as many decoy bytes as the real message has, so it has to be short.
  static const otherDecoy = r':SSH-2.0-OpenSSH_9.6\r\n';

  List<String> desyncArgs() {
    final p = '$position';
    const again = ['-A', 'torst,ssl_err'];
    // The decoy is a copy of the real hello with the name swapped for an allowed one. ByeDPI's
    // built-in one (a www.wikipedia.org hello) has its own session id, and the campus filter now
    // cuts some of those connections right after the handshake.
    final decoy = ['-f', '-1', '-t', '$fakeTtl', '-Q', 'orig', '-n', 'www.google.com'];
    final tls = ['-K', 't', ...decoy];
    final group = switch (method) {
      // Decoy only, retried. Auto used to add a 1-byte TLS record split (-r 1), but the campus
      // filter now lets such a connection finish its handshake and then drops it, so most sites
      // hung, even ones that aren't blocked.
      'auto' || 'fake' when canFake => [
        ...tls, ...again, ...tls, ...again, ...tls,
        '-A', 'n', '-K', 'h', '-f', '-1', '-t', '$fakeTtl',
        '-A', 'n', '-f', '-1', '-t', '$fakeTtl', '-l', otherDecoy,
      ],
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
  // macOS for now: what Unblock can't open goes through WARP, which waits in the background
  bool warpFallback;
  // macOS: a tunnel in front of the proxy, so programs that ignore the system proxy (games, mostly)
  // go through Unblock too, UDP included
  bool everyProgram;
  ProxySettings proxy;
  DnsSettings dns;

  UnblockSettings({
    this.enabled = false,
    this.applyTo = 'system',
    this.warpFallback = true,
    this.everyProgram = false,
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
    'warpFallback': warpFallback,
    'everyProgram': everyProgram,
    'proxy': proxy.toJson(),
    'dns': dns.toJson(),
  };

  factory UnblockSettings.fromJson(Map<String, dynamic> j) => UnblockSettings(
    enabled: j['enabled'] ?? false,
    applyTo: j['applyTo'] ?? 'system',
    bypass: (j['bypass'] as List?)?.cast<String>(),
    exclude: (j['exclude'] as List?)?.cast<String>(),
    warpFallback: j['warpFallback'] ?? true,
    everyProgram: j['everyProgram'] ?? false,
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

/// What happens while a game runs. Each system does the parts it can (GamingHelp).
class GamingSettings {
  bool enabled;
  List<String> games; // program file names added by the user, on top of the known ones
  bool capUpload;
  int capMbps;
  bool priority;
  bool mark;
  bool power; // full-performance power plan while a game runs, on battery too
  // a new UDP connection tries a few ports and keeps the one on the shortest path; Unblock's
  // packet helper does it, for as long as gaming mode is on
  bool fastRoute;
  bool wifi; // stop the Wi-Fi from saving power or leaving the channel while a game runs
  int forceUntil; // on without a game until then, in milliseconds since 1970; 0 for never

  GamingSettings({
    this.enabled = false,
    List<String>? games,
    this.capUpload = false,
    this.capMbps = 2,
    this.priority = false,
    this.mark = false,
    this.power = false,
    this.fastRoute = false,
    this.wifi = false,
    this.forceUntil = 0,
  }) : games = games ?? [];

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'games': games,
    'capUpload': capUpload,
    'capMbps': capMbps,
    'priority': priority,
    'mark': mark,
    'power': power,
    'fastRoute': fastRoute,
    'wifi': wifi,
    'forceUntil': forceUntil,
  };

  factory GamingSettings.fromJson(Map<String, dynamic> j) => GamingSettings(
    enabled: j['enabled'] ?? false,
    games: (j['games'] as List?)?.cast<String>(),
    capUpload: j['capUpload'] ?? false,
    capMbps: j['capMbps'] ?? 2,
    priority: j['priority'] ?? false,
    mark: j['mark'] ?? false,
    power: j['power'] ?? false,
    fastRoute: j['fastRoute'] ?? false,
    wifi: j['wifi'] ?? false,
    forceUntil: (j['forceUntil'] as num?)?.toInt() ?? 0,
  );
}

/// "Always send this through ...". A site covers its subdomains. An app is a program's file name, a
/// folder ending in a slash (which takes in the helper programs beside it), or an Android package.
class Rule {
  final bool app;
  final String value;
  final String name; // what to call an app
  final String way; // warp | unblock | direct
  const Rule({required this.app, required this.value, this.name = '', required this.way});

  static const ways = ['warp', 'unblock', 'direct'];

  String get label => name.isEmpty ? value : name;

  Rule via(String way) => Rule(app: app, value: value, name: name, way: way);

  /// What the user typed or pasted as a site or an IPv4 address, or null when it is neither.
  static String? site(String text, {bool www = false}) {
    var t = text.trim().toLowerCase().replaceFirst(RegExp(r'^[a-z][a-z0-9+.-]*://'), '');
    t = t.split(RegExp(r'[/?#]')).first.split('@').last.replaceFirst(RegExp(r':\d+$'), '');
    t = t.replaceFirst(RegExp(r'^(\*?\.)+'), '').replaceFirst(RegExp(r'\.$'), '');
    if (!www && t.startsWith('www.') && t.split('.').length > 2) t = t.substring(4);
    if (RegExp(r'^[0-9.]+$').hasMatch(t)) return InternetAddress.tryParse(t)?.address;
    return RegExp(r'^([a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?\.)+[a-z0-9-]{2,63}$').hasMatch(t) && t.length < 254 ? t : null;
  }

  bool matches(String host) => !app && (host == value || host.endsWith('.$value'));

  Map<String, dynamic> toJson() => {'app': app, 'value': value, if (name.isNotEmpty) 'name': name, 'way': way};

  static Rule? fromJson(Object? j) {
    if (j is! Map || j['value'] is! String || !ways.contains(j['way'])) return null;
    return Rule(app: j['app'] == true, value: j['value'], name: '${j['name'] ?? ''}', way: j['way']);
  }
}

/// A network OpenAir has been on, by what can be told about it without asking for the location.
class KnownNetwork {
  String name; // the user's own name for it
  String kind; // wifi | cable | mobile
  String ssid, gateway, mac, domain;
  String action; // default | on | off | check

  KnownNetwork({
    this.name = '',
    this.kind = 'wifi',
    this.ssid = '',
    this.gateway = '',
    this.mac = '',
    this.domain = '',
    this.action = 'default',
  });

  String get label => name.isNotEmpty
      ? name
      : ssid.isNotEmpty
      ? ssid
      : kind == 'mobile'
      ? 'Mobile data'
      : '${kind == 'cable' ? 'Cable' : 'Wi-Fi'}${domain.isNotEmpty ? ' ($domain)' : gateway.isNotEmpty ? ' ($gateway)' : ''}';

  /// A big network has many routers, so its own domain and the same address block count as well.
  bool same(KnownNetwork o) {
    if (kind == 'mobile' || o.kind == 'mobile') return kind == o.kind;
    if (ssid.isNotEmpty && o.ssid.isNotEmpty) return ssid == o.ssid;
    if (mac.isNotEmpty && mac == o.mac) return true;
    String block(String ip) => ip.split('.').take(2).join('.');
    if (domain.isNotEmpty && domain == o.domain) return block(gateway) == block(o.gateway);
    return (mac.isEmpty || o.mac.isEmpty) && domain == o.domain && gateway == o.gateway && gateway.isNotEmpty;
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'kind': kind,
    'ssid': ssid,
    'gateway': gateway,
    'mac': mac,
    'domain': domain,
    'action': action,
  };

  factory KnownNetwork.fromJson(Map j) => KnownNetwork(
    name: '${j['name'] ?? ''}',
    kind: '${j['kind'] ?? 'wifi'}',
    ssid: '${j['ssid'] ?? ''}',
    gateway: '${j['gateway'] ?? ''}',
    mac: '${j['mac'] ?? ''}',
    domain: '${j['domain'] ?? ''}',
    action: const ['on', 'off', 'check'].contains(j['action']) ? j['action'] : 'default',
  );
}

/// Connect and disconnect by themselves when the network changes.
class AutoSettings {
  bool enabled;
  String unknown; // what to do on a network with no choice of its own: check | on | off
  List<KnownNetwork> networks; // most recent first

  AutoSettings({this.enabled = false, this.unknown = 'check', List<KnownNetwork>? networks}) : networks = networks ?? [];

  static const actions = {'check': 'Connect if it blocks sites', 'on': 'Connect', 'off': 'Stay off'};

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'unknown': unknown,
    'networks': [for (final n in networks) n.toJson()],
  };

  factory AutoSettings.fromJson(Map j) => AutoSettings(
    enabled: j['enabled'] ?? false,
    unknown: actions.containsKey(j['unknown']) ? j['unknown'] : 'check',
    networks: [for (final n in j['networks'] as List? ?? const []) if (n is Map) KnownNetwork.fromJson(n)],
  );
}

/// A proxy on the local network, so a console or a TV can use this device's connection.
class ShareSettings {
  bool enabled;
  int port;
  List<String> allowed; // addresses of the devices that may use it

  ShareSettings({this.enabled = false, this.port = 8118, List<String>? allowed}) : allowed = allowed ?? [];

  Map<String, dynamic> toJson() => {'enabled': enabled, 'port': port, 'allowed': allowed};

  factory ShareSettings.fromJson(Map j) => ShareSettings(
    enabled: j['enabled'] ?? false,
    port: ((j['port'] as num?)?.toInt() ?? 8118).clamp(1024, 65000),
    allowed: (j['allowed'] as List?)?.whereType<String>().toList(),
  );
}

class Settings {
  // how Connect gets past the filter: unblock | backup (Unblock, and WARP for what it can't open) | warp
  String mode;
  UnblockSettings unblock;
  WarpSettings warp;
  GamingSettings gaming;
  List<Rule> rules;
  AutoSettings auto;
  ShareSettings share;
  int pausedUntil; // off for now, and on again then, in milliseconds since 1970; 0 when not paused

  Settings({
    String? mode,
    UnblockSettings? unblock,
    WarpSettings? warp,
    GamingSettings? gaming,
    List<Rule>? rules,
    AutoSettings? auto,
    ShareSettings? share,
    this.pausedUntil = 0,
  }) : unblock = unblock ?? UnblockSettings(),
      warp = warp ?? WarpSettings(),
      gaming = gaming ?? GamingSettings(),
      rules = rules ?? [],
      auto = auto ?? AutoSettings(),
      share = share ?? ShareSettings(),
      mode = mode ?? (backupDefault ? 'backup' : 'unblock');

  /// Where Unblock can hand what it can't open to WARP.
  static bool get backupAvailable => true;

  /// Where that is what a new install starts with. On Windows and Linux the backup only reaches
  /// programs that follow the system proxy, so there it is the user's choice.
  static bool get backupDefault => Platform.isMacOS || Platform.isAndroid;

  bool get connected => unblock.enabled || warp.enabled;

  /// Turns the chosen mode on, or everything off. A mode is just a set of the switches underneath.
  void connect(bool on) {
    pausedUntil = 0;
    unblock.enabled = on && mode != 'warp';
    warp.enabled = on && mode == 'warp';
    if (mode != 'warp') unblock.warpFallback = mode == 'backup';
  }

  void pause(Duration d) {
    connect(false);
    pausedUntil = DateTime.now().add(d).millisecondsSinceEpoch;
  }

  void setMode(String m) {
    mode = m == 'backup' && !backupAvailable ? 'unblock' : m;
    final until = pausedUntil;
    connect(connected);
    pausedUntil = until;
  }

  /// A switch for just Unblock or just WARP, as the tray and the quick tiles have: on picks a mode that uses it.
  void turn({required bool warp, required bool on}) {
    if (on) mode = warp ? 'warp' : (unblock.warpFallback && backupAvailable ? 'backup' : 'unblock');
    connect(on);
  }

  Map<String, dynamic> toJson() => {
    'mode': mode,
    'unblock': unblock.toJson(),
    'warp': warp.toJson(),
    'gaming': gaming.toJson(),
    'rules': [for (final r in rules) r.toJson()],
    'auto': auto.toJson(),
    'share': share.toJson(),
    'pausedUntil': pausedUntil,
  };

  factory Settings.fromJson(Map<String, dynamic> j) {
    final u = Map<String, dynamic>.from(j['unblock'] ?? {}), w = Map<String, dynamic>.from(j['warp'] ?? {});
    // settings from before modes: the switches say which one it was
    var mode = j['mode'] as String? ??
        (w['enabled'] == true && u['enabled'] != true
            ? 'warp'
            : (u['warpFallback'] ?? true) && backupDefault
            ? 'backup'
            : 'unblock');
    final unblock = UnblockSettings.fromJson(u);
    // the switch underneath follows the mode, whatever an older version saved
    if (mode != 'warp') unblock.warpFallback = mode == 'backup';
    return Settings(
      mode: mode,
      unblock: unblock,
      warp: WarpSettings.fromJson(w),
      gaming: GamingSettings.fromJson(Map<String, dynamic>.from(j['gaming'] ?? {})),
      rules: [for (final r in j['rules'] as List? ?? const []) ?Rule.fromJson(r)],
      auto: AutoSettings.fromJson(j['auto'] as Map? ?? const {}),
      share: ShareSettings.fromJson(j['share'] as Map? ?? const {}),
      pausedUntil: (j['pausedUntil'] as num?)?.toInt() ?? 0,
    );
  }

  Settings copy() => Settings.fromJson(toJson());

  /// Become [o].
  void take(Settings o) {
    mode = o.mode;
    unblock = o.unblock;
    warp = o.warp;
    gaming = o.gaming;
    rules = o.rules;
    auto = o.auto;
    share = o.share;
    pausedUntil = o.pausedUntil;
  }
}
