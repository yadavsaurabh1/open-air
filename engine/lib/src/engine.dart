import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'dns/doh.dart';
import 'dns/fixer.dart';
import 'dns/message.dart';
import 'dns/probe.dart';
import 'dns/server.dart';
import 'log.dart';
import 'proxy/front.dart';
import 'proxy/runner.dart';
import 'settings.dart';
import 'socks.dart';
import 'system/system.dart';
import 'warp/account.dart';
import 'warp/handshake.dart';
import 'warp/noise.dart';
import 'warp/scanner.dart';
import 'warp/trace.dart';
import 'warp/xray.dart';

const engineVersion = '0.2.1';

/// Owns everything that runs: the split proxy, the DNS fix, WARP, and the system settings that
/// point the device at them. [apply] makes reality match [settings].
class Engine {
  final String dataDir; // settings, WARP account, backups
  final String binDir; // ciadpi, xray
  final SystemNet system;

  /// Where a helper program lives; Android keeps them as `lib<name>.so` in the native library folder.
  final String Function(String name)? exeFor;
  Settings settings;
  WarpAccount? account;
  WarpAccount? exitAccount;

  Runner? _proxy;
  List<String> _proxyArgs = const [];
  DnsServer? _dns;
  String _dnsKey = '';
  Runner? _front;
  String _frontKey = '';
  Runner? _xray;
  String? _xrayEndpoint;
  Noise? _noise;
  String _warpKey = '';
  bool _scanStop = false;
  int? _systemProxyPort;
  String _systemProxyKey = '';
  bool _systemDns = false;

  // what the app shows
  String proxyState = 'off', proxyNote = '';
  String dnsState = 'off', dnsNote = '';
  String warpState = 'off', warpNote = '';
  TraceResult? warpTrace;
  bool warpDouble = false;
  bool warpTun = false;
  String warpTunNote = '';
  String systemNote = '';
  List<Map<String, dynamic>> lastScan = [];
  bool scanning = false;

  Future<void> _queue = Future.value();
  Timer? _monitor;
  int _warpFailures = 0;

  Engine({required this.dataDir, required this.binDir, required this.system, this.exeFor}) : settings = Settings() {
    final f = File(_settingsPath);
    if (f.existsSync()) {
      try {
        settings = Settings.fromJson(jsonDecode(f.readAsStringSync()));
      } catch (_) {}
    }
    account = WarpAccount.load(_accountPath);
    exitAccount = WarpAccount.load(_exitPath);
  }

  String get _settingsPath => _p('settings.json');
  String get _accountPath => _p('warp-account.json');
  String get _exitPath => _p('warp-account-2.json');
  String get _lastPath => _p('warp-last.json');
  String _p(String name) => '$dataDir${Platform.pathSeparator}$name';
  String _bin(String name) =>
      exeFor?.call(name) ?? '$binDir${Platform.pathSeparator}$name${Platform.isWindows ? '.exe' : ''}';

  void _save() {
    Directory(dataDir).createSync(recursive: true);
    File(_settingsPath).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(settings.toJson()));
  }

  /// Run [job] after anything already queued, one at a time.
  Future<T> _serial<T>(Future<T> Function() job) {
    final c = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        c.complete(await job());
      } catch (e, st) {
        c.completeError(e, st);
      }
    });
    return c.future;
  }

  Future<void> update(Settings next) => _serial(() async {
    settings = next;
    _save();
    await _apply();
  });

  Future<void> apply() => _serial(_apply);

  /// Android has no proxy setting to point apps at, so there everything goes through the VPN.
  bool _systemWide(String applyTo) => Platform.isAndroid || applyTo == 'system';

  Future<void> _apply() async {
    final u = settings.unblock, w = settings.warp;

    // split proxy
    final wantProxy = u.enabled && u.proxy.enabled;
    final args = ['-i', '127.0.0.1', '-p', '${u.proxy.port}', ...u.proxy.desyncArgs()];
    if (!wantProxy || args.join(' ') != _proxyArgs.join(' ')) {
      await _proxy?.stop();
      _proxy = null;
      proxyState = 'off';
    }
    if (wantProxy && _proxy == null) {
      proxyState = 'starting';
      _proxy = Runner('proxy', _bin('ciadpi'), args);
      _proxyArgs = args;
      await _proxy!.start();
      final up = await waitForPort(u.proxy.port);
      proxyState = up ? 'on' : 'failed';
      proxyNote = up ? 'Listening on 127.0.0.1:${u.proxy.port}' : (_proxy!.lastError ?? 'Did not start');
    }

    // DNS fix
    final wantDns = u.enabled && u.dns.enabled;
    final dnsKey = jsonEncode([
      u.dns.resolvers,
      u.dns.customUrl,
      u.dns.fixAddresses,
      u.dns.cloudflareFallback,
      system.dnsPort,
    ]);
    if (!wantDns || dnsKey != _dnsKey) {
      await _setSystemDns(false);
      await _dns?.stop();
      _dns = null;
      dnsState = 'off';
    }
    if (wantDns && _dns == null) {
      final doh = Doh(Doh.urlsFor(u.dns.resolvers, u.dns.customUrl));
      final server = DnsServer(
        port: system.dnsPort,
        doh: doh,
        fixer: u.dns.fixAddresses ? Fixer(doh, cloudflareFallback: u.dns.cloudflareFallback) : null,
      );
      try {
        await server.start();
        server.fixer?.warmUp();
        _dns = server;
        _dnsKey = dnsKey;
        dnsState = 'on';
        dnsNote = 'Answering on 127.0.0.1:${system.dnsPort}';
      } catch (e) {
        dnsState = 'failed';
        dnsNote = 'Could not listen on port ${system.dnsPort}: $e';
        Log.add('dns', dnsNote);
      }
    }
    await _setSystemDns(_dns != null && _systemWide(u.applyTo));
    await _applyFront(wantProxy);

    final key = jsonEncode([
      w.endpoint,
      w.disguise,
      w.customPackets,
      w.customMode,
      w.customCount,
      w.customSize,
      w.customDelay,
      w.customSni,
      w.double,
      w.port,
      w.mtu,
      w.locations,
      w.strictLocation,
      if (!Platform.isAndroid) [w.applyTo, w.exclude],
    ]);
    final changed = key != _warpKey;
    if (changed && _xray != null) await _stopWarp();
    _warpKey = key;
    if (!w.enabled) {
      await _stopWarp();
      warpState = 'off';
      warpNote = '';
    } else if (account == null) {
      await _stopWarp();
      warpState = 'needs-account';
      warpNote = 'Register or import a WARP account first';
    } else if (_xray == null && (warpState != 'failed' || changed)) {
      await _startWarp();
    }

    // what the whole device goes through; WARP's TUN needs no proxy setting
    int? port;
    var exclude = const <String>[];
    if (warpState == 'on' && _systemWide(w.applyTo)) {
      if (!warpTun) (port, exclude) = (w.port, w.exclude);
    } else if (_front != null) {
      (port, exclude) = (_frontPort, u.exclude);
    } else if (proxyState == 'on' && _systemWide(u.applyTo)) {
      (port, exclude) = (u.proxy.port, u.exclude);
    }
    await _setSystemProxy(port, u.bypass, Platform.isAndroid ? exclude : const []);
  }

  int get _frontPort => settings.unblock.proxy.port + 1;

  /// Android only: put Xray in front of the split proxy so app traffic gets the DNS fix too.
  Future<void> _applyFront(bool wantProxy) async {
    final want = Platform.isAndroid && _dns != null && (!wantProxy || proxyState == 'on');
    final key = jsonEncode([wantProxy, settings.unblock.proxy.port, system.dnsPort]);
    if (!want || key != _frontKey) {
      await _front?.stop();
      _front = null;
    }
    if (!want || _front != null) return;
    final cfg = frontConfig(
      port: _frontPort,
      dnsPort: system.dnsPort,
      proxyPort: wantProxy ? settings.unblock.proxy.port : null,
    );
    final front = Runner('unblock', _bin('xray'), ['run', '-c', writeConfig(dataDir, cfg, 'unblock')]);
    await front.start();
    if (await waitForPort(_frontPort)) {
      _front = front;
      _frontKey = key;
    } else {
      await front.stop();
      Log.add('unblock', 'Xray did not start, so the DNS fix only covers what asks it directly');
    }
  }

  Future<void> _setSystemDns(bool on) async {
    if (on == _systemDns) return;
    try {
      await system.setDns(on);
      _systemDns = on;
      systemNote = '';
    } catch (e) {
      systemNote = 'Could not change system DNS: $e';
    }
  }

  Future<void> _setSystemProxy(int? port, List<String> bypass, [List<String> exclude = const []]) async {
    final key = '$port ${exclude.join(',')}';
    if (key == _systemProxyKey) return;
    try {
      await system.setProxy(port, bypass, exclude: exclude);
      _systemProxyPort = port;
      _systemProxyKey = key;
      systemNote = '';
    } catch (e) {
      systemNote = 'Could not change the system proxy: $e';
    }
  }

  // ---------------------------------------------------------------- WARP

  Noise _noiseNamed(String name) =>
      name == 'custom' ? noiseFor(settings.warp) : noisePresets[name] ?? noiseFor(settings.warp);

  Future<void> _stopWarp() async {
    _monitor?.cancel();
    await _xray?.stop();
    _xray = null;
    _xrayEndpoint = null;
    warpTrace = null;
    warpDouble = false;
    warpTun = false;
  }

  Map<String, dynamic>? _lastGood() {
    try {
      return jsonDecode(File(_lastPath).readAsStringSync());
    } catch (_) {
      return null;
    }
  }

  Future<void> _startWarp() async {
    final w = settings.warp;
    warpState = 'connecting';
    final probe = WgProbe(account!);
    await probe.init();
    final tried = <String>{};
    (Hit, TraceResult)? fallback;

    Future<bool> tryHits(List<Hit> hits) async {
      for (final h in hits.take(6)) {
        if (!tried.add(h.endpoint)) continue;
        _noise = _noiseNamed(h.noise);
        warpNote = 'Trying ${h.endpoint}';
        final r = await _tryEndpoint(h.endpoint, w.port);
        if (r == null) continue;
        if (w.locations.isEmpty || w.locations.contains(r.colo)) {
          await _connected(h.endpoint, r);
          return true;
        }
        await _stopXrayOnly();
        if (fallback == null || r.ms < fallback!.$2.ms) fallback = (h, r);
        Log.add('warp', '${h.endpoint} lands in ${r.colo}, not in ${w.locations.join('/')}');
      }
      return false;
    }

    final last = _lastGood();
    final seeds = w.endpoint != 'auto'
        ? [w.endpoint]
        : {if (last?['endpoint'] != null) last!['endpoint'] as String, ...warpEndpoints}.toList();
    warpNote = 'Checking known WARP addresses';
    var noise = last?['noise'] is String && w.endpoint == 'auto' && last!['disguise'] == w.disguise
        ? _noiseNamed(last['noise'])
        : noiseFor(w);
    var hits = await probeMany(probe, seeds, noise);
    if (hits.isEmpty && noise.name != noiseFor(w).name) {
      noise = noiseFor(w);
      hits = await probeMany(probe, seeds, noise);
    }
    if (hits.isEmpty && w.searchDisguise) {
      final found = await searchNoise(probe, seeds, noiseOrder(w).skip(1).toList(), status: (s) => warpNote = s);
      if (found != null) (noise, hits) = found;
    }
    if (hits.isEmpty && w.endpoint != 'auto') hits = [Hit(w.endpoint, noise.name, 0)];
    if (await tryHits(hits)) return;

    if (w.endpoint == 'auto' && w.deepScan) {
      warpNote = 'Scanning Cloudflare\'s WARP ranges';
      Log.add('warp', 'scanning ${w.scanBudget} addresses with ${noise.name}');
      final sample = sampleEndpoints(w.scanBudget, ports: w.ports);
      hits = await probeMany(probe, sample, noise);
      if (hits.isEmpty && w.searchDisguise) {
        final found = await searchNoise(
          probe,
          sample.take(48).toList(),
          noiseOrder(w).where((n) => n.name != noise.name).toList(),
          status: (s) => warpNote = s,
        );
        if (found != null) hits = await probeMany(probe, sample, found.$1);
      }
      Log.add('warp', '${hits.length} addresses answered');
      if (await tryHits(hits)) return;
    }

    final fb = fallback;
    if (fb != null && !w.strictLocation) {
      _noise = _noiseNamed(fb.$1.noise);
      final r = await _tryEndpoint(fb.$1.endpoint, w.port);
      if (r != null) {
        await _connected(fb.$1.endpoint, r, note: 'None of your locations right now; using ${colos[r.colo] ?? r.colo}');
        return;
      }
    }
    await _stopWarp();
    warpState = 'failed';
    warpNote = fb != null
        ? 'WARP works here, but not in ${w.locations.join('/')} right now'
        : 'No WARP address answered. The network may block WARP completely.';
  }

  Future<void> _stopXrayOnly() async {
    await _xray?.stop();
    _xray = null;
  }

  Future<TraceResult?> _tryEndpoint(String ep, int port, {WarpAccount? exit, bool tun = false}) async {
    await _stopXrayOnly();
    final cfg = writeConfig(
      dataDir,
      await xrayConfig(account!, settings.warp, ep, port, _noise ?? noiseFor(settings.warp), exit: exit, tun: tun),
      'warp',
    );
    final x = Runner('warp', _bin('xray'), ['run', '-c', cfg]);
    await x.start();
    _xray = x;
    if (!await waitForPort(port)) return null;
    try {
      return await trace(port, timeout: const Duration(seconds: 6));
    } catch (e) {
      Log.add('warp', '$ep: no connection');
      return null;
    }
  }

  Future<void> _connected(String ep, TraceResult r, {String? note}) async {
    _xrayEndpoint = ep;
    warpTrace = r;
    warpState = 'on';
    warpNote = note ?? '';
    _warpFailures = 0;
    final n = _noise ?? noiseFor(settings.warp);
    Log.add('warp', 'connected via $ep (${n.name}): ${r.colo} ${r.ms} ms');
    File(_lastPath)
        .writeAsStringSync(jsonEncode({'endpoint': ep, 'noise': n.name, 'disguise': settings.warp.disguise}));
    if (settings.warp.double) await _goDouble(ep, r);
    if (!Platform.isAndroid && settings.warp.applyTo == 'system') await _goSystemWide(ep);
    _monitor?.cancel();
    _monitor = Timer.periodic(const Duration(seconds: 45), (_) => _check());
  }

  Future<void> _goDouble(String ep, TraceResult single) async {
    final port = settings.warp.port;
    if (exitAccount == null) {
      try {
        Log.add('warp', 'registering a second account for WARP in WARP');
        final a = await WarpAccount.register(viaSocks: port);
        a.save(_exitPath);
        exitAccount = a;
      } catch (e) {
        warpNote = 'WARP in WARP needs a second account and registering it failed: $e';
        return;
      }
    }
    final r = await _tryEndpoint(ep, port, exit: exitAccount);
    if (r != null) {
      warpTrace = r;
      warpDouble = true;
      Log.add('warp', 'WARP in WARP: ${r.colo} ${r.ms} ms');
      return;
    }
    Log.add('warp', 'WARP in WARP did not connect; staying on one tunnel');
    warpNote = 'WARP in WARP did not connect, so this is a single tunnel';
    final back = await _tryEndpoint(ep, port);
    warpTrace = back ?? single;
  }

  /// Restart the connected tunnel with a TUN so every app on the device goes through WARP.
  Future<void> _goSystemWide(String ep) async {
    warpTun = false;
    final blocked = await system.tunBlocker(_bin('xray'));
    if (blocked != null) {
      warpTunNote = '$blocked. Until then only apps that follow the system proxy use WARP.';
      return;
    }
    final exit = warpDouble ? exitAccount : null;
    final r = await _tryEndpoint(ep, settings.warp.port, exit: exit, tun: true);
    if (r != null) {
      warpTun = true;
      warpTunNote = '';
      warpTrace = r;
      Log.add('warp', 'whole device now goes through WARP');
      return;
    }
    Log.add('warp', 'the system-wide tunnel did not come up; falling back to the system proxy');
    warpTunNote = 'Could not take over the whole device, so only apps that follow the system proxy use WARP';
    warpTrace = await _tryEndpoint(ep, settings.warp.port, exit: exit) ?? warpTrace;
  }

  Future<void> _check() async {
    if (warpState != 'on') return;
    try {
      warpTrace = await trace(settings.warp.port);
      _warpFailures = 0;
    } catch (_) {
      if (++_warpFailures >= 3) {
        Log.add('warp', 'lost the connection; reconnecting');
        unawaited(reconnect());
      }
    }
  }

  Future<void> reconnect() => _serial(() async {
    await _stopWarp();
    if (settings.warp.enabled && account != null) await _startWarp();
    await _apply();
  });

  void stopScan() => _scanStop = true;

  /// quick: the known addresses. deep: a random sample of Cloudflare's WARP ranges and ports.
  Future<List<Map<String, dynamic>>> scan({bool deep = false}) => _serial(() async {
    if (account == null) throw StateError('No WARP account');
    final w = settings.warp;
    scanning = true;
    _scanStop = false;
    lastScan = [];
    final wasOn = warpState == 'on';
    await _stopWarp();
    try {
      final probe = WgProbe(account!);
      await probe.init();
      final eps = deep ? sampleEndpoints(w.scanBudget, ports: w.ports) : warpEndpoints;
      void add(Hit h) => lastScan.add({...h.toJson(), 'ok': true});
      var hits = await probeMany(probe, eps, noiseFor(w), onHit: add, stop: () => _scanStop);
      if (hits.isEmpty && w.searchDisguise && !_scanStop) {
        final found = await searchNoise(probe, deep ? eps.take(48).toList() : eps, noiseOrder(w).skip(1).toList());
        if (found != null) {
          hits = deep ? await probeMany(probe, eps, found.$1, onHit: add, stop: () => _scanStop) : found.$2;
          if (!deep) hits.forEach(add);
        }
      }
      final out = <Map<String, dynamic>>[];
      for (final h in hits.take(deep ? 12 : 20)) {
        if (_scanStop) break;
        _noise = _noiseNamed(h.noise);
        final r = await _tryEndpoint(h.endpoint, w.port + 50);
        out.add({...h.toJson(), if (r != null) ...r.toJson(), 'ok': r != null});
        lastScan = [
          ...out,
          for (final x in hits.skip(out.length)) {...x.toJson(), 'ok': true},
        ];
      }
      lastScan = [
        ...out,
        for (final x in hits.skip(out.length)) {...x.toJson(), 'ok': true},
      ];
      return lastScan;
    } finally {
      await _stopXrayOnly();
      _noise = null;
      scanning = false;
      if (wasOn && settings.warp.enabled) {
        await _startWarp();
        await _apply();
      }
    }
  });

  Future<void> setAccount(WarpAccount a, {bool exit = false}) => _serial(() async {
    a.save(exit ? _exitPath : _accountPath);
    if (exit) {
      exitAccount = a;
    } else {
      account = a;
    }
    await _stopWarp();
    await _apply();
  });

  /// Through WARP if it is up, then directly, then through the split proxy (the API is blocked
  /// by name on some networks). If all fail, the user has to register once on another network.
  Future<void> register({bool exit = false}) async {
    final errors = <String>[];
    if (warpState == 'on') {
      try {
        return await setAccount(await WarpAccount.register(viaSocks: settings.warp.port), exit: exit);
      } catch (e) {
        errors.add('through WARP: $e');
      }
    }
    try {
      return await setAccount(await WarpAccount.register(), exit: exit);
    } catch (e) {
      errors.add('direct: $e');
      Log.add('warp', 'direct registration failed: $e');
    }
    Runner? temp;
    var port = settings.unblock.proxy.port;
    if (proxyState != 'on') {
      port = settings.unblock.proxy.port + 7;
      temp = Runner('proxy', _bin('ciadpi'), [
        '-i',
        '127.0.0.1',
        '-p',
        '$port',
        ...settings.unblock.proxy.desyncArgs(),
      ]);
      await temp.start();
      await waitForPort(port);
    }
    try {
      for (var i = 0; i < 3; i++) {
        try {
          return await setAccount(await WarpAccount.register(viaSocks: port), exit: exit);
        } catch (e) {
          if (i == 2) errors.add('through the split proxy: $e');
          Log.add('warp', 'registration through the split proxy failed: $e');
        }
      }
    } finally {
      await temp?.stop();
    }
    throw StateError(
      'Registration is blocked on this network (${errors.join('; ')}). '
      'Connect to another network once (a phone hotspot works), register, then switch back. '
      'Or import a WireGuard profile from another WARP app.',
    );
  }

  Future<void> removeAccount({bool exit = false}) => _serial(() async {
    await _stopWarp();
    final f = File(exit ? _exitPath : _accountPath);
    if (f.existsSync()) f.deleteSync();
    if (exit) {
      exitAccount = null;
    } else {
      account = null;
      final l = File(_lastPath);
      if (l.existsSync()) l.deleteSync();
    }
    await _apply();
  });

  // ---------------------------------------------------------------- site check

  /// How a site does directly, through the split proxy, and through WARP.
  Future<Map<String, dynamic>> check(String input) async {
    final host = input.trim().replaceFirst(RegExp(r'^https?://'), '').split('/').first.toLowerCase();
    final u = settings.unblock;
    final doh = Doh(Doh.urlsFor(u.dns.resolvers, u.dns.customUrl));
    try {
      final (raw, _) = await doh.resolve(buildQuery(host));
      final ips = [
        for (final r in records(raw))
          if (r.type == 1 && r.length == 4) ipString(raw.sublist(r.offset, r.offset + 4)),
      ];
      if (ips.isEmpty) return {'host': host, 'error': 'No address for $host'};
      final ip = ips.first;
      final direct = await handshake(ip, host, timeout: const Duration(seconds: 5));
      String? fixedIp = ip;
      if (_dns?.fixer != null) {
        final fixed = await _dns!.fixer!.fix(raw, host, 1);
        fixedIp = [
          for (final r in records(fixed))
            if (r.type == 1 && r.length == 4) ipString(fixed.sublist(r.offset, r.offset + 4)),
        ].firstOrNull;
      }
      Future<String> via(int port) async {
        try {
          final c = await Conn.open(
            fixedIp ?? ip,
            443,
            socksPort: port,
            tlsSni: host,
            timeout: const Duration(seconds: 8),
          );
          c.close();
          return 'ok';
        } catch (e) {
          return classify(e);
        }
      }

      return {
        'host': host,
        'ip': ip,
        'fixedIp': fixedIp,
        'direct': direct,
        'proxy': proxyState == 'on' ? await via(u.proxy.port) : 'off',
        'warp': warpState == 'on' ? await via(settings.warp.port) : 'off',
      };
    } catch (e) {
      return {'host': host, 'error': '$e'};
    } finally {
      doh.close();
    }
  }

  // ---------------------------------------------------------------- lifecycle

  Map<String, dynamic> state() => {
    'version': engineVersion,
    'platform': Platform.operatingSystem,
    'settings': settings.toJson(),
    'proxy': {'state': proxyState, 'note': proxyNote},
    'dns': {'state': dnsState, 'note': dnsNote, 'answered': _dns?.answered ?? 0},
    'warp': {
      'state': warpState,
      'note': warpNote,
      'endpoint': _xrayEndpoint,
      'disguise': _xray == null ? null : (_noise ?? noiseFor(settings.warp)).name,
      'double': warpDouble,
      'systemWide': warpState == 'on' && _systemWide(settings.warp.applyTo) && (Platform.isAndroid || warpTun),
      'systemNote': _systemWide(settings.warp.applyTo) ? warpTunNote : '',
      'exitAccount': exitAccount?.publicJson(),
      'trace': warpTrace?.toJson(),
      'city': warpTrace == null ? null : colos[warpTrace!.colo],
      'account': account?.publicJson(),
      'scanning': scanning,
      'scan': lastScan,
    },
    'system': {'proxyPort': _systemProxyPort, 'dns': _systemDns, 'note': systemNote},
  };

  void clearDnsCache() => _dns?.clearCache();

  /// Stop everything and put the system back.
  Future<void> shutdown() => _serial(() async {
    _monitor?.cancel();
    await _setSystemProxy(null, settings.unblock.bypass);
    await _setSystemDns(false);
    await _front?.stop();
    await _proxy?.stop();
    await _dns?.stop();
    await _xray?.stop();
    try {
      await system.restore();
    } catch (_) {}
  });

  /// Put back whatever an earlier run changed (after a crash or power loss).
  Future<void> restoreSystem() => _serial(() async {
    await system.restore();
    _systemProxyPort = null;
    _systemDns = false;
  });
}
