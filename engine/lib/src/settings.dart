// What the user chose. The engine turns this into running processes and system settings.

class ProxySettings {
  bool enabled;
  String method; // tlsrec | tlsrec_split | tlsrec_disorder | split | disorder | custom
  int position; // byte where the split happens
  bool autoRetry; // ByeDPI -A torst: on a reset, reconnect with the same trick
  String customArgs; // used when method == custom
  int port;

  ProxySettings({
    this.enabled = true,
    this.method = 'tlsrec',
    this.position = 1,
    this.autoRetry = false,
    this.customArgs = '',
    this.port = 1080,
  });

  List<String> desyncArgs() {
    final p = '$position';
    final group = switch (method) {
      'tlsrec_split' => ['-r', p, '-s', p],
      'tlsrec_disorder' => ['-r', p, '-d', p],
      'split' => ['-s', p],
      'disorder' => ['-d', p],
      'custom' => customArgs.trim().split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList(),
      _ => ['-r', p],
    };
    return autoRetry ? [...group, '-A', 'torst', ...group] : group;
  }

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'method': method,
    'position': position,
    'autoRetry': autoRetry,
    'customArgs': customArgs,
    'port': port,
  };

  factory ProxySettings.fromJson(Map<String, dynamic> j) => ProxySettings(
    enabled: j['enabled'] ?? true,
    method: j['method'] ?? 'tlsrec',
    position: j['position'] ?? 1,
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
    return WarpSettings(
      enabled: j['enabled'] ?? d.enabled,
      applyTo: j['applyTo'] ?? d.applyTo,
      exclude: (j['exclude'] as List?)?.cast<String>(),
      locations: (j['locations'] as List?)?.cast<String>(),
      strictLocation: j['strictLocation'] ?? d.strictLocation,
      endpoint: j['endpoint'] ?? d.endpoint,
      disguise: j['disguise'] ?? d.disguise,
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

class Settings {
  UnblockSettings unblock;
  WarpSettings warp;

  Settings({UnblockSettings? unblock, WarpSettings? warp})
    : unblock = unblock ?? UnblockSettings(),
      warp = warp ?? WarpSettings();

  Map<String, dynamic> toJson() => {'unblock': unblock.toJson(), 'warp': warp.toJson()};

  factory Settings.fromJson(Map<String, dynamic> j) => Settings(
    unblock: UnblockSettings.fromJson(Map<String, dynamic>.from(j['unblock'] ?? {})),
    warp: WarpSettings.fromJson(Map<String, dynamic>.from(j['warp'] ?? {})),
  );

  Settings copy() => Settings.fromJson(toJson());
}
