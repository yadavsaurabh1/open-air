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
import 'proxy/relay.dart';
import 'proxy/runner.dart';
import 'settings.dart';
import 'socks.dart';
import 'system/gaming.dart';
import 'system/system.dart';
import 'traffic.dart';
import 'update.dart';
import 'warp/account.dart';
import 'warp/handshake.dart';
import 'warp/masque.dart';
import 'warp/noise.dart';
import 'warp/scanner.dart';
import 'warp/trace.dart';
import 'warp/xray.dart';

const engineVersion = '0.5.10';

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
  MasqueAccount? masqueAccount;

  Runner? _proxy;
  List<String> _proxyArgs = const [];
  DnsServer? _dns;
  String _dnsKey = '';
  Runner? _front;
  String _frontKey = '';
  Runner? _xray;
  Runner? _usque;
  bool _masqueH2 = false;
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

  final traffic = Traffic();
  Timer? _trafficTimer;
  DateTime _stateAsked = DateTime(0);
  int _quietBeats = 0;
  bool _sampling = false;

  Future<void> _queue = Future.value();
  Timer? _monitor;
  bool _checking = false;

  // the network itself: no usable address means there is nothing to connect to
  bool online = true;
  final String _started = DateTime.now().toIso8601String();
  DateTime? offlineSince;
  Timer? _netWatch;
  String? _netKey, _netPending;
  bool _netBusy = false;
  DateTime? _lastTick;
  bool _woke = false;
  DateTime? _retryAt;
  int _retryStep = 0;

  final Updater updater;

  late final Gaming gaming = Gaming(dataDir);
  Timer? _gameWatch;

  /// Runs as the macOS or Linux service from its own root-owned folder, so it may replace its files.
  final bool selfUpdate;

  Engine({required this.dataDir, required this.binDir, required this.system, this.exeFor, this.selfUpdate = false, bool checkUpdates = true})
    : settings = Settings(),
      updater = Updater(dataDir, base: Platform.environment['OPENAIR_UPDATE_BASE']) {
    Log.saveTo(dataDir);
    try {
      for (final f in Directory(dataDir).listSync().whereType<File>()) {
        final name = f.uri.pathSegments.last;
        if (name.startsWith('backup-places') && f.path != _backupMemo) f.deleteSync();
      }
    } catch (_) {}
    final f = File(_settingsPath);
    if (f.existsSync()) {
      try {
        settings = Settings.fromJson(jsonDecode(f.readAsStringSync()));
      } catch (_) {}
    }
    account = WarpAccount.load(_accountPath);
    exitAccount = WarpAccount.load(_exitPath);
    masqueAccount = MasqueAccount.load(_masquePath);
    _trafficTimer = Timer.periodic(const Duration(seconds: 1), (_) => _sampleTraffic());
    _netWatch = Timer.periodic(const Duration(seconds: 3), (_) => _watchNetwork());
    if (checkUpdates) updater.start();
    if (Platform.isWindows) {
      unawaited(gaming.cleanUp());
      _gameWatch = Timer.periodic(const Duration(seconds: 5), (_) {
        _background(gaming.tick(settings.gaming).whenComplete(() => updater.paused = gaming.active));
      });
    }
  }

  /// Whatever carries the device's traffic keeps the count: WARP's Xray, the Xray in front of the
  /// split proxy, or (openair-divert and the split proxy alone keep none) the network adapters themselves.
  Future<void> _sampleTraffic() async {
    final u = settings.unblock, w = settings.warp;
    final (String? source, int port) = switch (null) {
      _ when warpState == 'on' && _warpSystemWide => ('warp', w.port),
      _ when _front != null && (Platform.isAndroid || unblockTun) => ('front', _frontPort),
      _ when _divert != null => ('device', 0),
      _ when proxyState == 'on' && _systemProxyPort == u.proxy.port => ('device', 0),
      _ when warpState == 'on' => ('warp', w.port),
      _ => (null, 0),
    };
    if (source == null) return traffic.stop();
    traffic.start();
    // with no app watching, a slow beat is enough to keep the totals right
    final watched = DateTime.now().difference(_stateAsked) < const Duration(seconds: 10);
    // and a game gets the computer to itself
    if (_sampling || ((!watched || gaming.active) && ++_quietBeats % 30 != 0)) return;
    _sampling = true;
    try {
      traffic.sample(source, source == 'device' ? await deviceCounters() : await xrayCounters(port + statsPortOffset));
    } finally {
      _sampling = false;
    }
  }

  String get _settingsPath => _p('settings.json');
  String get _accountPath => _p('warp-account.json');
  String get _exitPath => _p('warp-account-2.json');
  String get _lastPath => _p('warp-last.json');
  String get _masquePath => _p('warp-masque.json');
  String get _lastMasquePath => _p('warp-last-masque.json');
  String _p(String name) => '$dataDir${Platform.pathSeparator}$name';
  String _bin(String name) =>
      exeFor?.call(name) ?? '$binDir${Platform.pathSeparator}$name${Platform.isWindows ? '.exe' : ''}';

  void _save() => writeWhole(_settingsPath, const JsonEncoder.withIndent('  ').convert(settings.toJson()));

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

  // Jobs waiting in the queue that change what WARP should be doing. A connect attempt can take
  // minutes of scanning; it gives up as soon as one of these is waiting behind it.
  int _replacements = 0;
  bool get _replaced => _replacements > 0;

  Future<T> _replacing<T>(Future<T> Function() job) {
    _replacements++;
    return _serial(() {
      _replacements--;
      return job();
    });
  }

  void _giveWay() {
    if (_replaced) throw const _Replaced();
  }

  Future<void> update(Settings next) => _replacing(() async {
    if (next.warp.disguise == 'custom' && next.warp.protocol == 'awg') {
      try {
        noiseFor(next.warp);
      } on FormatException catch (e) {
        throw StateError('Custom disguise: ${e.message}');
      }
    }
    settings = next;
    _divertDeclined = false;
    _retryStep = 0;
    _retryAt = null;
    _save();
    await _apply();
  });

  Future<void> apply() => _serial(_apply);

  /// Android has no proxy setting to point apps at, so there everything goes through the VPN.
  bool _systemWide(String applyTo) => Platform.isAndroid || applyTo == 'system';

  /// While Unblock's proxy runs, WARP waits in the background as a local proxy and gets whatever
  /// Unblock can't open. WARP's switch stays as the user left it. On macOS openair-divert is the
  /// split proxy and decides; on Android it sits in front of ByeDPI and decides; on Windows and
  /// Linux, where Unblock works on packets, the engine's own proxy decides (proxy/relay.dart).
  bool get _warpStandby {
    final u = settings.unblock;
    if (settings.warp.enabled || !u.enabled || !u.proxy.enabled || !u.warpFallback) return false;
    if (!File(_bin('openair-divert')).existsSync()) return false;
    if (Platform.isAndroid) return true;
    if (Platform.isWindows || Platform.isLinux) return _canDivert && _systemWide(u.applyTo);
    return Platform.isMacOS && (u.proxy.method == 'auto' || u.proxy.method == 'fake');
  }

  bool get _warpSystemWide => !_warpStandby && _systemWide(_warpApplyTo);

  bool get _warpWanted => settings.warp.enabled || _warpStandby;

  // in the background WARP is only a local proxy, never the whole device
  String get _warpApplyTo => settings.warp.enabled ? settings.warp.applyTo : 'apps';

  String? _direct;

  static final _virtual = RegExp(
    r'^(lo|utun|tun|tap|wg|bridge|awdl|llw|anpi|vmenet|vboxnet|vmnet|docker|br-|virbr|veth|zt|tailscale|'
    r'vEthernet|VirtualBox|VMware|Loopback)',
    caseSensitive: false,
  );

  /// The real adapters' IPv4 addresses, or null when none of them has a usable address.
  /// Global IPv6 counts as being online, but only IPv4 marks a change of network: IPv6 privacy
  /// addresses rotate on their own.
  Future<String?> _networkKey() async {
    try {
      final v4 = <String>[];
      var v6 = false;
      for (final i in await NetworkInterface.list(includeLinkLocal: false)) {
        if (_virtual.hasMatch(i.name)) continue;
        for (final a in i.addresses) {
          final ip = a.address;
          if (a.isLoopback || a.isLinkLocal) continue;
          if (a.type == InternetAddressType.IPv4) {
            if (ip.startsWith('169.254.') || ip.startsWith('172.19.0.') || ip.startsWith('198.18.0.')) continue;
            v4.add(ip);
          } else if (!ip.startsWith('fc00::') && !ip.startsWith('fdfe:dcba:9876:')) {
            v6 = true;
          }
        }
      }
      if (v4.isEmpty && !v6) return null;
      return (v4..sort()).join(',');
    } catch (_) {
      return _netKey ?? '';
    }
  }

  /// Every few seconds: notice the network going away, coming back or changing, and retry a failed
  /// WARP with growing pauses. A change has to show twice in a row, so a flapping Wi-Fi settles first.
  Future<void> _watchNetwork() async {
    // timers don't fire while the computer sleeps, so a long gap means it just woke up
    final now = DateTime.now();
    final last = _lastTick;
    _lastTick = now;
    if (last != null && now.difference(last) > const Duration(seconds: 20)) {
      _woke = true;
      return;
    }
    if (_netBusy) return;
    _netBusy = true;
    try {
      final key = await _networkKey();
      final sample = key ?? '-';
      if (_netKey == null) {
        _netKey = sample;
        online = key != null;
        offlineSince = online ? null : DateTime.now();
        return;
      }
      if (sample != _netKey) {
        if (_netPending != sample) {
          _netPending = sample;
          return;
        }
        final was = _netKey!;
        _netKey = sample;
        _netPending = null;
        if (key == null) {
          online = false;
          offlineSince = DateTime.now();
          _monitor?.cancel();
          Log.add('system', 'no network connection');
          return;
        }
        online = true;
        offlineSince = null;
        Log.add('system', was == '-' ? 'the network is back' : 'the network changed');
        _networkBack();
        return;
      }
      _netPending = null;
      if (_woke && online) {
        Log.add('system', 'woke from sleep');
        if (Platform.isAndroid) {
          _woke = false;
          _background(_check());
        } else {
          _networkBack();
        }
        return;
      }
      if (online) _retryFailed();
    } finally {
      _netBusy = false;
    }
  }

  void _networkBack() {
    _woke = false;
    _retryStep = 0;
    _retryAt = null;
    _dns?.fixer?.forget();
    _dns?.clearCache();
    _dns?.doh.reset();
    _againSystem = true;
    if (_warpWanted && warpState != 'off' && warpState != 'needs-account' && !scanning) {
      _background(reconnect());
    } else {
      _background(apply());
    }
  }

  void _background(Future<void> job) => unawaited(job.catchError((Object e) => Log.add('engine', 'error: $e')));

  static const _retryPauses = [30, 60, 120, 300];

  void _retryFailed() {
    if (!_warpWanted || warpState != 'failed' || scanning) {
      _retryAt = null;
      return;
    }
    final now = DateTime.now();
    final at = _retryAt;
    if (at == null) {
      _retryAt = now.add(Duration(seconds: _retryPauses[_retryStep.clamp(0, _retryPauses.length - 1)]));
      return;
    }
    if (now.isBefore(at)) return;
    _retryAt = null;
    _retryStep++;
    Log.add('warp', 'trying again');
    _background(reconnect());
  }

  Future<void> _apply() async {
    final u = settings.unblock, w = settings.warp;
    final system = this.system;
    await gaming.sync(settings.gaming);

    // Windows and Linux, whole device: openair-divert disguises every program's connections in the
    // packet path (WinDivert on Windows, NFQUEUE on Linux). No tunnel, no split proxy and no system
    // proxy: it works on the real adapter's packets. The DNS fix answers IPv4 only, so the helper's
    // IPv4 path covers all of it.
    final divert = _canDivert && u.enabled && u.proxy.enabled && _systemWide(u.applyTo);
    _direct = null;
    directSource = null;

    // split proxy (skipped in divert mode: openair-divert does the splitting at the packet level)
    final wantProxy = u.enabled && u.proxy.enabled && !divert;
    // macOS: ByeDPI can't send decoys there, so the decoy methods run openair-divert's own proxy
    final decoyMethod = u.proxy.method == 'auto' || u.proxy.method == 'fake';
    final ownProxy = Platform.isMacOS && decoyMethod && File(_bin('openair-divert')).existsSync();
    // macOS, every program: a tunnel takes the whole device and hands it to the proxy, which must
    // then leave by the real interface
    if (ownProxy && wantProxy && u.everyProgram && _systemWide(u.applyTo) && system is MacNet) {
      _direct = await system.primaryInterface();
    }
    final exe = _bin(ownProxy ? 'openair-divert' : 'ciadpi');
    final args = ownProxy
        ? [
            '--listen', '127.0.0.1',
            '--listen-port', '${u.proxy.port}',
            '--ttl', '${u.proxy.fakeTtl}',
            '--fake', 'sni',
            '--split', u.proxy.method == 'fake' ? '0' : '1',
            '--all-ports',
            '--other-decoy',
            if (_direct != null) ...[
              '--out-if', _direct!,
              for (final r in warpRanges) ...['--udp-skip', r],
            ],
            if (u.warpFallback) ...['--fallback', '127.0.0.1:${settings.warp.port}', '--memo', _backupMemo, '--debug', '1'],
          ]
        : [
            '-i',
            '127.0.0.1',
            '-p',
            '${u.proxy.port}',
            ...(Platform.isMacOS && decoyMethod ? ['-r', '1'] : u.proxy.desyncArgs()),
          ];
    if (!wantProxy || [exe, ...args].join(' ') != _proxyArgs.join(' ')) {
      // the tunnel goes first: while it is up, a proxy that no longer leaves by the real interface
      // would send everything straight back into it
      if (unblockTun && !Platform.isAndroid) {
        await _front?.stop();
        _front = null;
        _frontKey = '';
        unblockTun = false;
      }
      await _proxy?.stop();
      _proxy = null;
      proxyState = 'off';
    }
    if (wantProxy && _proxy != null && proxyState == 'failed' && await waitForPort(u.proxy.port, within: Duration.zero)) {
      proxyState = 'on';
      proxyNote = 'Listening on 127.0.0.1:${u.proxy.port}';
    }
    if (wantProxy && _proxy == null) {
      proxyState = 'starting';
      _proxy = Runner('proxy', exe, args);
      _proxyArgs = [exe, ...args];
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
        if (!gaming.active) server.fixer?.warmUp();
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
    _dns?.ipv4Only = divert;
    final again = _againSystem && !Platform.isAndroid;
    _againSystem = false;
    await _setSystemDns(_dns != null && _systemWide(u.applyTo), again: again);
    if (again && _systemProxyPort != null) _systemProxyKey = '';

    final key = jsonEncode([
      w.protocol,
      w.masqueTransport,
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
      if (!Platform.isAndroid) [_warpApplyTo, w.exclude],
    ]);
    final changed = key != _warpKey;
    if (changed && _xray != null) await _stopWarp();
    _warpKey = key;
    if (!_warpWanted) {
      await _stopWarp();
      warpState = 'off';
      warpNote = '';
    } else if (account == null && w.protocol != 'masque') {
      await _stopWarp();
      warpState = 'needs-account';
      warpNote = 'Register or import a WARP account first';
    } else if (_xray == null && (warpState != 'failed' || changed)) {
      await _startWarpSafely();
    }

    final tunnelled = warpState == 'on' && warpTun;
    if (tunnelled != _fixerTunnelled) {
      _fixerTunnelled = tunnelled;
      _dns?.fixer?.forget();
    }

    await _applyFront(wantProxy);
    // WARP on the whole device already tunnels everything, so the packet helper would be redundant
    await _applyDivert(divert && !(warpState == 'on' && warpTun), u);
    await _applyBackupProxy(_divert != null && _warpStandby);

    // what the whole device goes through; WARP's TUN needs no proxy setting
    int? port;
    var exclude = const <String>[];
    if (warpState == 'on' && _warpSystemWide) {
      if (!warpTun) (port, exclude) = (w.port, w.exclude);
    } else if (_front != null && Platform.isAndroid) {
      (port, exclude) = (_frontPort, u.exclude);
    } else if (!divert && proxyState == 'on' && _systemWide(u.applyTo)) {
      (port, exclude) = (u.proxy.port, u.exclude);
    } else if (_backupProxy != null) {
      (port, exclude) = (u.proxy.port, u.exclude);
    }
    await _setSystemProxy(port, u.bypass, Platform.isAndroid ? exclude : const []);
  }

  int get _frontPort => settings.unblock.proxy.port + 1;

  // Windows and Linux: the proxy the system points at while the WARP backup is on. The packet
  // helper still disguises every program; programs that follow the system proxy also get WARP for
  // what Unblock can't open.
  Relay? _backupProxy;
  String _backupProxyKey = '';

  Future<void> _applyBackupProxy(bool want) async {
    final key = want ? '${settings.unblock.proxy.port} ${settings.warp.port}' : '';
    if (key != _backupProxyKey) {
      await _backupProxy?.stop();
      _backupProxy = null;
      _backupProxyKey = '';
    }
    if (!want || _backupProxy != null) return;
    final relay = Relay(
      port: settings.unblock.proxy.port,
      warp: ('127.0.0.1', settings.warp.port),
      memoFile: _backupMemo,
    );
    try {
      await relay.start();
      _backupProxy = relay;
      _backupProxyKey = key;
      Log.add('proxy', "backup proxy on 127.0.0.1:${settings.unblock.proxy.port} (WARP for what Unblock can't open)");
    } catch (e) {
      Log.add('proxy', 'the backup proxy did not start: $e');
    }
  }

  // Android: the proxy between the front and ByeDPI. It disguises new UDP flows, and with the WARP
  // backup on it sends what Unblock can't open to WARP.
  Runner? _relay;
  int get _relayPort => settings.unblock.proxy.port + 2;

  // places that needed WARP after the app had already seen Unblock fail there
  // The list starts again with each engine version: a newer Unblock may open what an older one couldn't.
  String get _backupMemo => '$dataDir${Platform.pathSeparator}backup-places-$engineVersion';

  // what the DNS fixer's verdicts were tested through
  bool _fixerTunnelled = false;

  bool unblockTun = false;
  String unblockTunNote = '';

  Runner? _divert;
  String _divertKey = '';

  /// Linux: once the helper fails, Unblock goes back to the split proxy until the settings change.
  bool _divertDeclined = false;

  // on Linux it needs root, which the engine has when it runs as the background service
  bool get _canDivert =>
      system is WindowsNet ||
      (system is LinuxNet && !_divertDeclined && runningAsRoot() && File(_bin('openair-divert')).existsSync());

  /// Windows and Linux, whole device: run openair-divert so every program's blocked connections get
  /// past the filter at the packet level. It needs no port and no proxy setting; it prints
  /// "openair-divert running" once it catches packets.
  Future<void> _applyDivert(bool want, UnblockSettings u) async {
    final steer = Platform.isWindows && settings.gaming.enabled && settings.gaming.fastRoute;
    final key = want ? '${u.proxy.fakeTtl} $steer' : '';
    if (!want || key != _divertKey || !(_divert?.running ?? true)) {
      await _divert?.stop();
      _divert = null;
    }
    if (!want) return;
    if (_divert != null) {
      proxyState = 'on';
      proxyNote = 'Disguising every program on this PC';
      unblockTun = true;
      return;
    }
    final args = [
      '--ttl', '${u.proxy.fakeTtl}',
      '--fake', 'sni',
      '--split', '3',
      '--all-ports',
      '--other-decoy',
      for (final r in divertUdpPorts) ...['--udp-port', r],
      for (final r in warpRanges) ...['--udp-skip', r],
      // the probes die one hop past the decoys, where the paths have already parted
      if (steer) ...['--udp-steer', '${u.proxy.fakeTtl + 1}'],
      if (Platform.isLinux) '--watch-stdin',
    ];
    final r = Runner('proxy', _bin('openair-divert'), args);
    proxyState = 'starting';
    proxyNote = 'Starting';
    final ok = await _divertUp(r, const Duration(seconds: 5));
    if (ok) {
      _divert = r;
      _divertKey = key;
      proxyState = 'on';
      proxyNote = 'Disguising every program on this PC';
      unblockTun = true;
      Log.add('proxy', 'every program on this PC now goes through Unblock');
      return;
    }
    await r.stop();
    if (Platform.isLinux) {
      _divertDeclined = true;
      Log.add('proxy', 'openair-divert did not start, so Unblock uses the system proxy instead');
      _background(apply());
      return;
    }
    proxyState = 'failed';
    proxyNote = r.lastError ?? 'openair-divert did not start (needs administrator)';
  }

  // openair-divert opens no port: wait for the line it prints once it catches packets.
  Future<bool> _divertUp(Runner r, Duration within) async {
    final ready = Completer<bool>();
    final sub = r.lines.listen((l) {
      if (l.startsWith('openair-divert running') && !ready.isCompleted) ready.complete(true);
    });
    await r.start();
    final watch = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (!r.running && !ready.isCompleted) ready.complete(false);
    });
    final ok = await ready.future.timeout(within, onTimeout: () => false);
    watch.cancel();
    await sub.cancel();
    return ok;
  }

  /// Android: put Xray in front of the split proxy so app traffic gets the DNS fix too. It also
  /// answers the VPN's DNS, so it runs whenever the VPN carries Unblock, DNS fix or not.
  /// Windows, whole device: the same Xray also takes every program's traffic through a TUN, because
  /// games and launchers ignore the system proxy. Not while WARP's own TUN has the device.
  Future<void> _applyFront(bool wantProxy) async {
    final u = settings.unblock;
    final warpHasDevice = warpState == 'on' && warpTun;
    var tun = _direct != null && proxyState == 'on' && !warpHasDevice;
    if (tun) {
      final blocked = await system.tunBlocker(_bin('xray'));
      unblockTunNote = blocked == null
          ? ''
          : '$blocked. Until then only apps that follow the system proxy use Unblock.';
      tun = blocked == null;
    } else {
      unblockTunNote = '';
    }
    final want = (Platform.isAndroid && (_dns != null || wantProxy) && (!wantProxy || proxyState == 'on')) || tun;
    final relayed = Platform.isAndroid && wantProxy && File(_bin('openair-divert')).existsSync();
    final backup = relayed && _warpStandby;
    final key = jsonEncode([wantProxy, u.proxy.port, _dns != null, system.dnsPort, tun, u.exclude, relayed, backup, settings.warp.port, u.proxy.fakeTtl]);
    if (!want || key != _frontKey) {
      await _front?.stop();
      await _relay?.stop();
      _front = null;
      _relay = null;
      unblockTun = false;
    }
    if (!want || _front != null) return;
    if (relayed) {
      final relay = Runner('proxy', _bin('openair-divert'), [
        '--listen', '127.0.0.1',
        '--listen-port', '$_relayPort',
        '--all-ports',
        '--ttl', '${u.proxy.fakeTtl}',
        '--upstream', '127.0.0.1:${u.proxy.port}',
        if (backup) ...['--fallback', '127.0.0.1:${settings.warp.port}', '--memo', _backupMemo],
        '--debug', '1',
      ]);
      await relay.start();
      if (await waitForPort(_relayPort)) {
        _relay = relay;
      } else {
        await relay.stop();
        Log.add('proxy', 'the relay did not start, so games over UDP get no disguise${backup ? ' and Unblock runs without the WARP backup' : ''}');
      }
    }
    final cfg = frontConfig(
      port: _frontPort,
      dnsPort: _dns != null ? system.dnsPort : null,
      proxyPort: !wantProxy ? null : (_relay != null ? _relayPort : u.proxy.port),
      udpPort: _relay != null
          ? _relayPort
          : tun && Platform.isMacOS
          ? u.proxy.port
          : null,
      tun: tun,
      exclude: u.exclude,
    );
    final front = Runner('unblock', _bin('xray'), ['run', '-c', writeConfig(dataDir, cfg, 'unblock')]);
    await front.start();
    if (await waitForPort(_frontPort)) {
      _front = front;
      _frontKey = key;
      unblockTun = tun;
      if (tun) Log.add('unblock', 'every program on this ${Platform.isMacOS ? 'Mac' : 'PC'} now goes through Unblock');
    } else {
      await front.stop();
      Log.add('unblock', 'Xray did not start, so the DNS fix only covers what asks it directly');
    }
  }

  // set the system DNS and proxy again on the next apply: the network under them changed
  bool _againSystem = false;

  Future<void> _setSystemDns(bool on, {bool again = false}) async {
    if (on == _systemDns && !(on && again)) return;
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

  Noise _noiseNamed(String name) => name == 'custom' || settings.warp.protocol == 'wireguard'
      ? noiseFor(settings.warp)
      : noisePresets[name] ?? noiseFor(settings.warp);

  bool get _masque => settings.warp.protocol == 'masque';
  late final bool _masqueAvailable = File(_bin('usque')).existsSync();
  int get _usquePort => settings.warp.port + 60;

  Future<void> _startWarpSafely() async {
    try {
      await _startWarp();
    } on _Replaced {
      await _stopWarp();
      warpState = 'connecting';
      warpNote = '';
    } catch (e) {
      await _stopWarp();
      warpState = 'failed';
      warpNote = e is StateError ? e.message : '$e';
      Log.add('warp', 'could not start: $warpNote');
    }
  }

  Future<void> _stopWarp() async {
    _monitor?.cancel();
    await _xray?.stop();
    _xray = null;
    await _usque?.stop();
    _usque = null;
    _xrayEndpoint = null;
    warpTrace = null;
    warpDouble = false;
    warpTun = false;
  }

  Map<String, dynamic>? _lastGood() {
    try {
      return jsonDecode(File(_masque ? _lastMasquePath : _lastPath).readAsStringSync());
    } catch (_) {
      return null;
    }
  }

  Future<void> _startWarp() async {
    _giveWay();
    if (_masque) return _startMasque();
    final w = settings.warp;
    warpState = 'connecting';
    final probe = WgProbe(account!);
    await probe.init();
    final tried = <String>{};
    (Hit, TraceResult)? fallback;

    Future<bool> tryHits(List<Hit> hits) async {
      for (final h in hits.take(6)) {
        _giveWay();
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
    final sameSetup = last?['disguise'] == w.disguise && (last?['protocol'] ?? 'awg') == w.protocol;
    var noise = last?['noise'] is String && w.endpoint == 'auto' && sameSetup
        ? _noiseNamed(last!['noise'])
        : noiseFor(w);
    bool stop() => _replaced;
    var hits = await probeMany(probe, seeds, noise, stop: stop);
    if (hits.isEmpty && noise.name != noiseFor(w).name) {
      noise = noiseFor(w);
      hits = await probeMany(probe, seeds, noise, stop: stop);
    }
    _giveWay();
    if (hits.isEmpty && w.searchDisguise) {
      final found = await searchNoise(
        probe,
        seeds,
        noiseOrder(w).skip(1).toList(),
        status: (s) => warpNote = s,
        stop: stop,
      );
      if (found != null) (noise, hits) = found;
    }
    if (hits.isEmpty && w.endpoint != 'auto') hits = [Hit(w.endpoint, noise.name, 0)];
    if (await tryHits(hits)) return;

    if (w.endpoint == 'auto' && w.deepScan) {
      warpNote = 'Scanning Cloudflare\'s WARP ranges';
      Log.add('warp', 'scanning ${w.scanBudget} addresses with ${noise.name}');
      final sample = sampleEndpoints(w.scanBudget, ports: w.ports);
      hits = await probeMany(probe, sample, noise, stop: stop);
      _giveWay();
      if (hits.isEmpty && w.searchDisguise) {
        final found = await searchNoise(
          probe,
          sample.take(48).toList(),
          noiseOrder(w).where((n) => n.name != noise.name).toList(),
          status: (s) => warpNote = s,
          stop: stop,
        );
        if (found != null) hits = await probeMany(probe, sample, found.$1, stop: stop);
      }
      Log.add('warp', '${hits.length} addresses answered');
      if (await tryHits(hits)) return;
    }

    _giveWay();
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

  /// MASQUE has one address per transport and no disguise: register once, start usque, put Xray
  /// in front of it like in front of WireGuard, and check that pages load.
  Future<void> _startMasque() async {
    final w = settings.warp;
    if (!_masqueAvailable) {
      warpState = 'failed';
      warpNote = 'MASQUE is not available on this device';
      return;
    }
    warpState = 'connecting';
    if (masqueAccount == null) {
      warpNote = 'Registering a MASQUE device';
      try {
        masqueAccount = await _reachApi(
          (socks) => MasqueAccount.register(_bin('usque'), _masquePath, viaSocks: socks),
          [],
        );
        Log.add('warp', 'registered a MASQUE device');
      } catch (e) {
        await _stopWarp();
        warpState = 'failed';
        warpNote = e is StateError ? e.message : '$e';
        return;
      }
    }
    final last = _lastGood();
    final order = switch (w.masqueTransport) {
      'h3' => [false],
      'h2' => [true],
      _ => last?['h2'] == true ? [true, false] : [false, true],
    };
    for (final h2 in order) {
      _giveWay();
      final m = masqueAccount!;
      final ep = '${h2 ? m.endpointH2V4 : m.endpointV4}:443';
      warpNote = 'Trying MASQUE over ${h2 ? 'HTTP/2' : 'HTTP/3'}';
      if (!await _startUsque(h2)) continue;
      final r = await _tryEndpoint(ep, w.port);
      if (r != null) {
        _masqueH2 = h2;
        await _connected(ep, r);
        return;
      }
    }
    await _stopWarp();
    warpState = 'failed';
    warpNote = 'MASQUE did not connect. This network may block it; AmneziaWG may get through.';
  }

  Future<bool> _startUsque(bool h2) async {
    await _usque?.stop();
    _usque = null;
    final u = Runner('masque', _bin('usque'), masqueAccount!.socksArgs(_usquePort, h2: h2));
    // usque 5 connects only once traffic arrives ("Tunnel idle"), so listening is enough here:
    // the trace that follows sends that traffic and is the real test
    final up = u.lines
        .any((l) => l.contains('Connected to MASQUE server') || l.contains('SOCKS proxy listening'))
        .timeout(const Duration(seconds: 12), onTimeout: () => false);
    await u.start();
    if (await waitForPort(_usquePort) && await up) {
      _usque = u;
      return true;
    }
    Log.add('warp', 'MASQUE over ${h2 ? 'HTTP/2' : 'HTTP/3'} did not connect');
    await u.stop();
    return false;
  }

  Future<void> _stopXrayOnly() async {
    await _xray?.stop();
    _xray = null;
  }

  Future<TraceResult?> _tryEndpoint(String ep, int port, {WarpAccount? exit, bool tun = false}) async {
    await _stopXrayOnly();
    final cfg = writeConfig(
      dataDir,
      await xrayConfig(
        account,
        settings.warp,
        ep,
        port,
        _noise ?? noiseFor(settings.warp),
        exit: exit,
        tun: tun,
        masque: _masque && _usque != null ? (masqueAccount!, _usquePort) : null,
      ),
      'warp',
    );
    final x = Runner('warp', _bin('xray'), ['run', '-c', cfg]);
    // Xray ties its WireGuard socket to the real interface only once the TUN is up; dial earlier
    // and the handshake loops back into the TUN for good
    final ready = tun
        ? x.lines
            .any((l) => l.contains('core: Xray') && l.contains(' started'))
            .timeout(const Duration(seconds: 15), onTimeout: () => false)
        : Future.value(true);
    await x.start();
    _xray = x;
    if (!await waitForPort(port) || !await ready) return null;
    try {
      // MASQUE sets up its tunnel on this first request, so it gets longer
      return await trace(port, timeout: Duration(seconds: _masque ? 12 : 6));
    } catch (e) {
      Log.add('warp', '$ep: no connection ($e)');
      return null;
    }
  }

  Future<void> _connected(String ep, TraceResult r, {String? note}) async {
    _xrayEndpoint = ep;
    warpTrace = r;
    warpState = 'on';
    warpNote = note ?? '';
    _retryStep = 0;
    _retryAt = null;
    final n = _masque ? 'MASQUE ${_masqueH2 ? 'HTTP/2' : 'HTTP/3'}' : (_noise ?? noiseFor(settings.warp)).name;
    Log.add('warp', 'connected via $ep ($n): ${r.colo} ${r.ms} ms');
    if (_masque) {
      File(_lastMasquePath).writeAsStringSync(jsonEncode({'h2': _masqueH2}));
    } else {
      File(_lastPath).writeAsStringSync(
        jsonEncode({'endpoint': ep, 'noise': n, 'disguise': settings.warp.disguise, 'protocol': settings.warp.protocol}),
      );
    }
    if (settings.warp.double) await _goDouble(ep, r);
    if (!Platform.isAndroid && _warpApplyTo == 'system') await _goSystemWide(ep);
    _monitor?.cancel();
    _monitor = Timer.periodic(const Duration(seconds: 30), (_) => _check());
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
    // browsers on the system proxy would dial WARP before the TUN is ready
    await _setSystemProxy(null, settings.unblock.bypass);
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
    if (_checking) return;
    _checking = true;
    try {
      for (var i = 0; i < 3; i++) {
        if (i > 0) await Future.delayed(const Duration(seconds: 4));
        if (warpState != 'on' || !online || _woke) return;
        try {
          warpTrace = await trace(settings.warp.port);
          return;
        } catch (_) {}
      }
      Log.add('warp', 'lost the connection; reconnecting');
      _background(reconnect());
    } finally {
      _checking = false;
    }
  }

  Future<void>? _reconnect;

  /// One waiting reconnect is enough, however many things ask for it.
  Future<void> reconnect() => _reconnect ??= _replacing(() async {
    _reconnect = null;
    await _stopWarp();
    if (_warpWanted && (account != null || _masque)) await _startWarpSafely();
    await _apply();
  });

  void stopScan() => _scanStop = true;

  /// quick: the known addresses. deep: a random sample of Cloudflare's WARP ranges and ports.
  Future<List<Map<String, dynamic>>> scan({bool deep = false}) => _serial(() async {
    if (account == null) throw StateError('No WARP account');
    if (_masque) throw StateError('MASQUE has one fixed address, so there is nothing to scan');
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
      if (wasOn && _warpWanted) {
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
    final a = await _reachApi(
      (socks) => WarpAccount.register(viaSocks: socks),
      errors,
      hint: ' Or import a WireGuard profile from another WARP app.',
    );
    await setAccount(a, exit: exit);
  }

  Future<T> _reachApi<T>(Future<T> Function(int? socks) attempt, List<String> errors, {String hint = ''}) async {
    try {
      return await attempt(null);
    } catch (e) {
      errors.add('direct: $e');
      Log.add('warp', 'direct registration failed: $e');
    }
    Runner? temp;
    var port = settings.unblock.proxy.port;
    if (_proxy == null) {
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
          return await attempt(port);
        } catch (e) {
          if (i == 2) errors.add('through the split proxy: $e');
          Log.add('warp', 'registration through the split proxy failed: $e');
        }
      }
    } finally {
      await temp?.stop();
    }
    throw StateError(
      // the details of each try are in the log
      'Cloudflare registration is blocked on this network. Connect once through another network '
      '(a phone hotspot works) to register, then switch back.$hint',
    );
  }

  /// Forget the MASQUE device; the next connection registers a new one.
  Future<void> removeMasque() => _serial(() async {
    await _stopWarp();
    final f = File(_masquePath);
    if (f.existsSync()) f.deleteSync();
    masqueAccount = null;
    await _apply();
  });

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

  /// [watching]: someone is looking at the numbers, so traffic is counted every second.
  Map<String, dynamic> state({bool watching = true}) {
    if (watching) _stateAsked = DateTime.now();
    return _state();
  }

  bool get _waiting => !online && _warpWanted && warpState != 'off' && warpState != 'needs-account';

  Map<String, dynamic> _state() => {
    'version': engineVersion,
    'started': _started,
    'logFile': Log.file,
    'network': {'online': online, 'since': offlineSince?.toIso8601String()},
    'platform': Platform.operatingSystem,
    'update': updater.toJson(),
    'selfUpdate': selfUpdate,
    'settings': settings.toJson(),
    'proxy': {'state': proxyState, 'note': proxyNote, 'everyProgram': unblockTun, 'everyProgramNote': unblockTunNote},
    'dns': {'state': dnsState, 'note': dnsNote, 'answered': _dns?.answered ?? 0},
    'warp': {
      'state': _waiting ? 'waiting' : warpState,
      'note': _waiting ? 'Waiting for the network to come back' : warpNote,
      'endpoint': _xrayEndpoint,
      'disguise': _xray == null || _masque ? null : (_noise ?? noiseFor(settings.warp)).name,
      'transport': _xray != null && _masque ? (_masqueH2 ? 'h2' : 'h3') : null,
      'masqueAvailable': _masqueAvailable,
      'retryAt': warpState == 'failed' && online ? _retryAt?.toIso8601String() : null,
      'masqueAccount': masqueAccount?.publicJson(),
      'double': warpDouble,
      'systemWide': warpState == 'on' && _warpSystemWide && (Platform.isAndroid || warpTun),
      'systemNote': _warpSystemWide ? warpTunNote : '',
      'standby': _warpStandby,
      'exitAccount': exitAccount?.publicJson(),
      'trace': warpTrace?.toJson(),
      'city': warpTrace == null ? null : colos[warpTrace!.colo],
      'account': account?.publicJson(),
      'scanning': scanning,
      'scan': lastScan,
    },
    'system': {'proxyPort': _systemProxyPort, 'dns': _systemDns, 'note': systemNote},
    'traffic': traffic.toJson(),
    'gaming': gaming.toJson(),
  };

  void clearDnsCache() => _dns?.clearCache();

  /// Stop everything and put the system back.
  Future<void> shutdown() {
    _scanStop = true;
    return _replacing(_shutdown);
  }

  Future<void> _shutdown() async {
    _monitor?.cancel();
    _netWatch?.cancel();
    _gameWatch?.cancel();
    if (gaming.active) await gaming.tick(GamingSettings());
    _trafficTimer?.cancel();
    updater.stop();
    await _setSystemProxy(null, settings.unblock.bypass);
    await _setSystemDns(false);
    await _front?.stop();
    await _relay?.stop();
    await _backupProxy?.stop();
    await _proxy?.stop();
    await _divert?.stop();
    await _dns?.stop();
    await _xray?.stop();
    await _usque?.stop();
    try {
      await system.restore();
    } catch (_) {}
  }

  /// Android ended the VPN itself: switch off what needed it, so the app and tiles say so.
  Future<void> vpnRevoked() => _serial(() async {
    _systemProxyPort = null;
    _systemProxyKey = 'null ';
    settings.unblock.enabled = false;
    settings.warp.enabled = false;
    _save();
    Log.add('system', 'Android ended the VPN (another VPN app, or it was disconnected in Settings); turned everything off');
    await _apply();
  });

  /// Put back whatever an earlier run changed (after a crash or power loss).
  Future<void> restoreSystem() => _serial(() async {
    await system.restore();
    _systemProxyPort = null;
    _systemProxyKey = '';
    _systemDns = false;
    await _apply();
  });
}

class _Replaced implements Exception {
  const _Replaced();
}
