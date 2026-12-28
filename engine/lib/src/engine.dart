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

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'dns/doh.dart';
import 'dns/fixer.dart';
import 'dns/message.dart';
import 'dns/probe.dart';
import 'dns/server.dart';
import 'log.dart';
import 'network/finder.dart';
import 'network/health.dart';
import 'network/identity.dart';
import 'network/share.dart';
import 'proxy/front.dart';
import 'proxy/relay.dart';
import 'proxy/runner.dart';
import 'report.dart';
import 'settings.dart';
import 'socks.dart';
import 'system/gaming.dart';
import 'system/system.dart';
import 'traffic.dart';
import 'update.dart';
import 'warp/account.dart';
import 'warp/handshake.dart';
import 'warp/loss.dart';
import 'warp/masque.dart';
import 'warp/noise.dart';
import 'warp/scanner.dart';
import 'warp/trace.dart';
import 'warp/xray.dart';

const engineVersion = '0.5.15';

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
  DateTime? _h3Blocked;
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

  /// The share of packets lost on the way to WARP's server, from 0 to 1; null before it's measured.
  double? warpLoss;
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
  int _lossTicks = 0;
  bool _lossDoubt = false;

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

  late final Gaming gaming = Gaming(dataDir, wifiKeeper: system is WifiKeeper ? system as WifiKeeper : null);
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
    _autoSaw = _savedNetwork();
    _trafficTimer = Timer.periodic(const Duration(seconds: 1), (_) => _sampleTraffic());
    _netWatch = Timer.periodic(const Duration(seconds: 3), (_) => _watchNetwork());
    if (checkUpdates) updater.start();
    _background(gaming.cleanUp());
    _gameWatch = Timer.periodic(const Duration(seconds: 5), (_) {
      _background(gaming.tick(settings.gaming).whenComplete(() => updater.paused = gaming.active));
    });
  }

  /// Whatever carries the device's traffic keeps the count: WARP's Xray, the Xray in front of the
  /// split proxy, or (openair-divert and the split proxy alone keep none) the network adapters themselves.
  Future<void> _sampleTraffic() async {
    final u = settings.unblock, w = settings.warp;
    final (String? source, int port) = switch (null) {
      _ when warpState == 'on' && _warpSystemWide => ('warp', w.port),
      _ when _divert != null => ('device', 0),
      _ when _front != null && (Platform.isAndroid || unblockTun) => ('front', _frontPort),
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
    if (jsonEncode(next.rules) != jsonEncode(settings.rules)) _forgetNames = true;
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
  bool get _backup => settings.unblock.warpFallback && _canStandBy;

  /// A rule can want WARP too, with or without the backup.
  bool get _warpStandby => _canStandBy && (settings.unblock.warpFallback || _ruled('warp'));

  /// What the rules say, for the ones this system can carry out. On Android the VPN sorts apps, and
  /// it can only leave one out ([_leftOut]).
  List<Rule> get _rules => [
    for (final r in settings.rules)
      if (!r.app || !Platform.isAndroid) r,
  ];
  bool _ruled(String way) => _rules.any((r) => r.way == way);
  List<String> _leftOut(List<String> exclude) => {
    ...exclude,
    for (final r in settings.rules)
      if (r.app && r.way == 'direct') r.value,
  }.toList();

  bool get _canStandBy {
    final u = settings.unblock;
    if (settings.warp.enabled || !u.enabled || !u.proxy.enabled) return false;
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
        if (online) _background(_autoConnect());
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
          health.left();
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
      if (online) {
        _retryFailed();
        // a phone checks only while OpenAir is in use, to leave its battery alone
        if (!Platform.isAndroid || settings.connected) _background(health.tick(calm: gaming.active || Platform.isAndroid));
      }
      final until = settings.pausedUntil;
      if (until > 0 && DateTime.now().millisecondsSinceEpoch >= until) {
        Log.add('engine', 'the pause is over');
        _background(update(settings.copy()..connect(true)));
      }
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
    health.soon();
    _background(_autoConnect());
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
    // With WARP carrying everything, a rule can still send some of it through Unblock.
    final aside = w.enabled && !u.enabled && _systemWide(w.applyTo) && _ruled('unblock');
    final divert = _canDivert && (aside || (u.enabled && u.proxy.enabled && _systemWide(u.applyTo)));
    final appRules = _rules.any((r) => r.app);
    _direct = null;
    directSource = null;
    if (system is WindowsNet && divert && !w.enabled && appRules) {
      final ip = await system.physicalAddress();
      directSource = ip == null ? null : InternetAddress(ip);
    }

    // split proxy (skipped in divert mode: openair-divert does the splitting at the packet level)
    final wantProxy = (aside || (u.enabled && u.proxy.enabled)) && !divert;
    // macOS: ByeDPI can't send decoys there, so the decoy methods run openair-divert's own proxy
    final decoyMethod = u.proxy.method == 'auto' || u.proxy.method == 'fake';
    final ownProxy = Platform.isMacOS && decoyMethod && File(_bin('openair-divert')).existsSync();
    // macOS, every program: a tunnel takes the whole device and hands it to the proxy, which must
    // then leave by the real interface
    if (ownProxy && wantProxy && (aside || (u.everyProgram && _systemWide(u.applyTo))) && system is MacNet) {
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
              ..._steerArgs(u),
            ],
            if (u.enabled && u.warpFallback) ...['--fallback', '127.0.0.1:${settings.warp.port}', '--memo', _backupMemo, '--debug', '1'],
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
    final sites = [for (final r in _rules) if (!r.app) r];
    _dns?.ruled = sites.isEmpty ? null : (name) => sites.any((r) => r.matches(name));
    if (_forgetNames) {
      _forgetNames = false;
      _dns?.clearCache();
      _againSystem = _systemDns || _againSystem;
    }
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
      if (w.enabled) _rules,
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

    // WARP on the whole device already tunnels everything, so the packet helper would be redundant
    await _applyDivert(divert && (aside || !(warpState == 'on' && warpTun)), u);
    await _applyBackupProxy(_divert != null && _backup);
    await _applyOnly(ownProxy && wantProxy && !aside && _backup && _ruled('unblock'), args);
    await _applyFront(wantProxy && !aside);

    // what the whole device goes through; WARP's TUN needs no proxy setting
    int? port;
    var exclude = const <String>[];
    if (warpState == 'on' && _warpSystemWide) {
      if (!warpTun) (port, exclude) = (Platform.isAndroid && _rules.isNotEmpty ? _devicePort : w.port, _leftOut(w.exclude));
    } else if (_front != null && (Platform.isAndroid || (_rules.isNotEmpty && _systemWide(u.applyTo)))) {
      (port, exclude) = (_frontPort, _leftOut(u.exclude));
    } else if (u.enabled && !divert && proxyState == 'on' && _systemWide(u.applyTo)) {
      (port, exclude) = (u.proxy.port, u.exclude);
    } else if (_backupProxy != null) {
      (port, exclude) = (u.proxy.port, u.exclude);
    }
    await _setSystemProxy(port, u.bypass, Platform.isAndroid ? exclude : const []);
    await _applyShare(port);
  }

  // rules changed: programs should look the names up again
  bool _forgetNames = false;

  int get _devicePort => settings.warp.port + 2;

  // macOS with the backup on: a second Unblock without WARP behind it, for "always through Unblock"
  Runner? _only;
  String _onlyKey = '';
  int get _onlyPort => settings.unblock.proxy.port + 5;

  Future<void> _applyOnly(bool want, List<String> args) async {
    final own = <String>[];
    for (var i = 0; want && i < args.length; i++) {
      if (args[i] == '--fallback' || args[i] == '--memo') {
        i++;
      } else {
        own.add(i > 0 && args[i - 1] == '--listen-port' ? '$_onlyPort' : args[i]);
      }
    }
    final key = own.join(' ');
    if (key != _onlyKey) {
      await _only?.stop();
      _only = null;
      _onlyKey = '';
    }
    if (!want || _only != null) return;
    final r = Runner('proxy', _bin('openair-divert'), own);
    await r.start();
    if (await waitForPort(_onlyPort)) {
      _only = r;
      _onlyKey = key;
    } else {
      await r.stop();
      Log.add('proxy', 'the proxy for "always through Unblock" did not start');
    }
  }

  // ---------------------------------------------------------------- other devices

  Share? _share;
  String _shareKey = '';
  String shareNote = '';

  Future<void> _applyShare(int? systemPort) async {
    final s = settings.share;
    // OpenAir's own sockets: on Android they go around the VPN, elsewhere what covers every program
    // covers them too
    final through = systemPort ?? (warpState == 'on' && warpTun ? settings.warp.port : null);
    final key = s.enabled ? '${s.port} ${_netKey ?? ''}' : '';
    if (key != _shareKey) {
      final had = _share != null;
      await _share?.stop();
      _share = null;
      _shareKey = '';
      shareNote = '';
      if (had && !s.enabled) await _shareFirewall(null);
    }
    if (!s.enabled) return;
    if (_share == null) {
      final share = Share(port: s.port, allowed: s.allowed.toSet(), through: through);
      try {
        await share.start();
        _share = share;
        _shareKey = key;
        await _shareFirewall(s.port);
      } catch (e) {
        shareNote = e is StateError ? e.message : '$e';
        Log.add('share', shareNote);
      }
    }
    _share?.through = through;
    _share?.allowed
      ?..clear()
      ..addAll(s.allowed);
  }

  // Windows turns away what comes from other devices unless a rule lets it in: the local network only
  Future<void> _shareFirewall(int? port) async {
    if (!Platform.isWindows) return;
    const name = 'name=OpenAir sharing';
    await Process.run('netsh', ['advfirewall', 'firewall', 'delete', 'rule', name]);
    if (port == null) return;
    await Process.run('netsh', [
      'advfirewall', 'firewall', 'add', 'rule', name, 'dir=in', 'action=allow', 'protocol=TCP', //
      'localport=$port', 'remoteip=localsubnet', 'program=${Platform.resolvedExecutable}',
    ]);
  }

  // ---------------------------------------------------------------- by network

  late final Health health = Health(dataDir, ownDns: () => _systemDns && _dns != null);
  KnownNetwork? network;
  KnownNetwork? _autoSaw;
  String autoNote = '';
  bool _autoBusy = false;

  String get _networkPath => _p('network.json');

  KnownNetwork? _savedNetwork() {
    try {
      return KnownNetwork.fromJson(jsonDecode(File(_networkPath).readAsStringSync()));
    } catch (_) {
      return null;
    }
  }

  /// On a network it wasn't on before, connect or disconnect as the user chose for it. What the user
  /// does by hand afterwards stands until the network changes again. [now]: the choice itself was changed.
  Future<void> _autoConnect({bool now = false}) async {
    if (_autoBusy) return;
    _autoBusy = true;
    try {
      // the address can come before the router answers
      var here = await identify(system);
      if (here == null || (here.kind != 'mobile' && here.gateway.isEmpty)) {
        await Future.delayed(const Duration(seconds: 3));
        here = await identify(system);
      }
      network = here;
      health.gateway = here?.gateway ?? '';
      final auto = settings.auto;
      if (here == null || !auto.enabled) return;
      final known = auto.networks.where((n) => n.same(here!)).firstOrNull;
      health.network = known?.label ?? here.label;
      final entry = known ?? here;
      if (known == null || (known.ssid.isEmpty && here.ssid.isNotEmpty)) {
        await update(settings.copy()..auto.networks = _seen(entry, here));
      }
      if (!now && (_autoSaw?.same(here) ?? false)) return;
      _autoSaw = here;
      writeWhole(_networkPath, jsonEncode(here.toJson()));
      final action = entry.action == 'default' ? auto.unknown : entry.action;
      bool? on = action == 'on' ? true : action == 'off' ? false : null;
      if (on == null) {
        autoNote = 'Checking whether ${entry.label} blocks sites';
        if (settings.connected) await update(settings.copy()..connect(false));
        on = await blocksSites();
        if (on == null) {
          autoNote = 'Could not check ${entry.label}: nothing opens on it right now';
          _autoSaw = null;
          return;
        }
      }
      autoNote = '${entry.label}: ${action != 'check'
          ? on ? 'connected, as you chose' : 'off, as you chose'
          : on ? 'connected, since it blocks sites' : 'off, since nothing is blocked'}';
      Log.add('system', autoNote);
      if (settings.connected != on) await update(settings.copy()..connect(on));
    } finally {
      _autoBusy = false;
    }
  }

  List<KnownNetwork> _seen(KnownNetwork entry, KnownNetwork here) {
    final e = KnownNetwork.fromJson(here.toJson())
      ..name = entry.name
      ..action = entry.action;
    return [e, for (final n in settings.auto.networks) if (!n.same(here)) n].take(30).toList();
  }

  Future<void> autoNow() => _autoConnect(now: true);

  // ---------------------------------------------------------------- find what works

  List<Attempt> finding = [];
  bool findBusy = false, _findStop = false;
  String findNote = '';

  void stopFinding() => _findStop = true;

  static const findSites = [
    'www.reddit.com', 'store.steampowered.com', 'www.twitch.tv', 'www.epicgames.com', 'www.roblox.com', //
    'discord.com', 'auth.riotgames.com', 'protonvpn.com',
  ];

  /// Try every way past the filter on [sites] and keep the one that opens most of them.
  Future<void> find(List<String> sites) async {
    if (findBusy) return;
    if (warpState == 'on' && warpTun) throw StateError('WARP carries this whole computer. Switch to Unblock first.');
    if (!online) throw StateError('There is no network');
    final hosts = {for (final s in sites) ?Rule.site(s, www: true)}.take(12).toList();
    if (hosts.isEmpty) throw StateError('Add at least one site to test with');
    findBusy = true;
    _findStop = false;
    findNote = '';
    bool stop() => _findStop || _replaced;
    final packets = _canDivert && File(_bin('openair-divert')).existsSync();
    finding = attempts(settings.unblock.proxy, packets: packets || _direct != null, fakes: true);
    try {
      final won = await _serial(() async {
        for (final a in finding) {
          if (stop()) break;
          await (packets ? _tryPackets(a, hosts, stop) : _tryProxy(a, hosts, stop));
        }
        // the helper was swapped for the test: bring the usual one back
        if (packets) await _apply();
        return stop() ? null : best(finding);
      });
      if (stop()) {
        findNote = 'Stopped';
      } else if (won == null) {
        findNote = 'None of them opened a single site. The network may be down, or it blocks these another way: try WARP.';
      } else {
        final x = settings.unblock.proxy;
        final same = won.method == x.method && (won.method != 'auto' || won.ttl == x.fakeTtl);
        findNote = same ? 'What you have now works best here.' : 'Now using "${won.label}", which works best here.';
        if (!same) {
          await update(settings.copy()
            ..unblock.proxy.method = won.method
            ..unblock.proxy.fakeTtl = won.ttl);
        }
        Log.add('proxy', 'find what works: ${finding.map((a) => '${a.label} ${a.opened}/${a.tried}').join(', ')}');
      }
    } finally {
      findBusy = false;
    }
  }

  Future<void> _tryProxy(Attempt a, List<String> sites, bool Function() stop) async {
    final port = settings.unblock.proxy.port + 7;
    final p = ProxySettings.fromJson(settings.unblock.proxy.toJson())
      ..method = a.method
      ..fakeTtl = a.ttl;
    final own = Platform.isMacOS && (a.method == 'auto' || a.method == 'fake');
    final r = own
        ? Runner('proxy', _bin('openair-divert'), [
            '--listen', '127.0.0.1', '--listen-port', '$port', '--ttl', '${a.ttl}', '--fake', 'sni', //
            '--split', a.method == 'fake' ? '0' : '1', '--all-ports', '--other-decoy', if (_direct != null) ...['--out-if', _direct!],
          ])
        : Runner('proxy', _bin('ciadpi'), ['-i', '127.0.0.1', '-p', '$port', ...p.desyncArgs()]);
    await r.start();
    try {
      if (!await waitForPort(port)) {
        a.state = 'failed';
        return;
      }
      await tryOut(a, sites, port: port, stop: stop);
    } finally {
      await r.stop();
    }
  }

  // Windows and Linux: the packet helper itself, with the other distance. Connections that start
  // meanwhile get it too.
  Future<void> _tryPackets(Attempt a, List<String> sites, bool Function() stop) async {
    await _divert?.stop();
    _divert = null;
    _divertKey = '';
    final r = Runner('proxy', _bin('openair-divert'), [
      '--ttl', '${a.ttl}', '--fake', 'sni', '--split', '3', '--all-ports', '--other-decoy', //
      if (Platform.isLinux) '--watch-stdin',
    ]);
    try {
      if (!await _divertUp(r, const Duration(seconds: 5))) {
        a.state = 'failed';
        return;
      }
      await tryOut(a, sites, stop: stop);
    } finally {
      await r.stop();
    }
  }

  // ---------------------------------------------------------------- problem report

  /// Settings, state and the log with what is private taken out. [more]: what else to take out, such as
  /// the account's name, which the app knows and a service doesn't.
  String report({bool sites = false, List<String> more = const []}) {
    final accounts = <String>[];
    void strings(Object? j) {
      if (j is Map) j.values.forEach(strings);
      if (j is List) j.forEach(strings);
      if (j is String && j.length >= 8 && !j.startsWith('http')) accounts.add(j);
    }

    for (final path in [_accountPath, _exitPath, _masquePath]) {
      try {
        strings(jsonDecode(File(path).readAsStringSync()));
      } catch (_) {}
    }
    final nets = [for (final n in [...settings.auto.networks, ?network, ?_autoSaw]) ...[n.name, n.ssid, n.domain]];
    final r = Redactor(sites: sites, secrets: [...accounts, ...nets, ...more]);
    final state = _state()
      ..remove('settings')
      ..remove('update');
    (state['warp'] as Map)
      ..remove('account')
      ..remove('exitAccount')
      ..remove('masqueAccount')
      ..remove('scan');
    final set = settings.toJson()..remove('auto');
    const pretty = JsonEncoder.withIndent('  ');
    return r.clean(
      '== Settings\n${pretty.convert(set)}\n\n== State\n${pretty.convert(state)}\n\n== Log\n${logTail(Log.file)}',
    );
  }

  int get _frontPort => settings.unblock.proxy.port + 1;
  int get _reroutePort => settings.unblock.proxy.port + 3;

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

  /// Each new UDP flow looks for the shortest path first (divert/steer.h, divert/race.h).
  bool get _fastRoute => settings.gaming.enabled && settings.gaming.fastRoute;

  // the probes die one hop past the decoys, where the paths have already parted
  List<String> _steerArgs(UnblockSettings u) => _fastRoute ? ['--udp-steer', '${u.proxy.fakeTtl + 1}'] : const [];

  /// Windows and Linux, whole device: run openair-divert so every program's blocked connections get
  /// past the filter at the packet level. It needs no port and no proxy setting; it prints
  /// "openair-divert running" once it catches packets.
  Future<void> _applyDivert(bool want, UnblockSettings u) async {
    final steer = _fastRoute;
    // the WARP backup for programs that skip the system proxy, games among them
    final reroute = (Platform.isWindows || Platform.isLinux) && _backup;
    final key = want ? '${u.proxy.fakeTtl} $steer ${reroute ? '$_reroutePort ${settings.warp.port}' : ''}' : '';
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
      ..._steerArgs(u),
      if (reroute) ...['--reroute', '$_reroutePort', '--warp', '127.0.0.1:${settings.warp.port}'],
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
    final sorted = _rules, packets = _divert != null;
    final own = packets || (Platform.isMacOS && wantProxy && proxyState == 'on' && _systemWide(u.applyTo));
    // Windows and Linux: programs can only be told apart in a tunnel that carries them all
    var tun = !warpHasDevice && (packets ? sorted.any((r) => r.app) : _direct != null && wantProxy && proxyState == 'on');
    final byRules = sorted.isNotEmpty && own && !settings.warp.enabled;
    if (tun) {
      final blocked = await system.tunBlocker(_bin('xray'));
      unblockTunNote = blocked == null
          ? ''
          : packets
          ? '$blocked. Until then rules only cover apps that follow the system proxy.'
          : '$blocked. Until then only apps that follow the system proxy use Unblock.';
      tun = blocked == null;
    } else {
      unblockTunNote = '';
    }
    final want =
        (Platform.isAndroid && u.enabled && (_dns != null || wantProxy) && (!wantProxy || proxyState == 'on')) || tun || byRules;
    final relayed = Platform.isAndroid && wantProxy && File(_bin('openair-divert')).existsSync();
    final backup = relayed && _backup;
    final key = jsonEncode([wantProxy, u.proxy.port, _dns != null, system.dnsPort, tun, u.exclude, relayed, backup, settings.warp.port, u.proxy.fakeTtl, _fastRoute, sorted, packets, _backupProxy != null, _only != null]);
    if (!want || key != _frontKey) {
      await _front?.stop();
      await _relay?.stop();
      _front = null;
      _relay = null;
      if (!packets) unblockTun = false;
    }
    if (!want || _front != null) return;
    if (relayed) {
      final relay = Runner('proxy', _bin('openair-divert'), [
        '--listen', '127.0.0.1',
        '--listen-port', '$_relayPort',
        '--all-ports',
        '--ttl', '${u.proxy.fakeTtl}',
        '--upstream', '127.0.0.1:${u.proxy.port}',
        ..._steerArgs(u),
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
      proxyPort: packets
          ? (_backupProxy != null ? u.proxy.port : null)
          : !wantProxy
          ? null
          : (_relay != null ? _relayPort : u.proxy.port),
      udpPort: _relay != null
          ? _relayPort
          : tun && Platform.isMacOS
          ? u.proxy.port
          : null,
      tun: tun,
      exclude: u.exclude,
      rules: sorted,
      warpPort: _ruled('warp') ? settings.warp.port : null,
      onlyPort: _only != null
          ? _onlyPort
          : _relay != null
          ? u.proxy.port
          : null,
      packets: packets,
      keepNames: !Platform.isAndroid,
    );
    final front = Runner('unblock', _bin('xray'), ['run', '-c', writeConfig(dataDir, cfg, 'unblock')]);
    await front.start();
    if (await waitForPort(_frontPort)) {
      _front = front;
      _frontKey = key;
      if (!packets) unblockTun = tun;
      if (sorted.isNotEmpty) Log.add('unblock', 'sorting traffic by ${sorted.length} rule${sorted.length == 1 ? '' : 's'}');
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
    warpLoss = null;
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
    final bad = <Hit>[], elsewhere = <Hit>[];
    (Hit, TraceResult, double)? leastLoss;
    final since = Stopwatch()..start();

    /// Takes the server just tried unless it loses packets and there may be a better one.
    Future<bool> keep(Hit h, TraceResult r, {String? note}) async {
      warpNote = 'Checking ${h.endpoint} for lost packets';
      final loss = await udpLoss(w.port);
      _giveWay();
      if (isLossy(loss) && w.endpoint == 'auto') {
        Log.add('warp', '${h.endpoint} loses ${(loss! * 100).round()}% of packets');
        if (leastLoss == null || loss < leastLoss!.$3) leastLoss = (h, r, loss);
        bad.add(h);
        return false;
      }
      await _connected(h.endpoint, r, note: note, loss: loss);
      return true;
    }

    Future<bool> tryHits(List<Hit> hits) async {
      for (var i = 0; i < 10; i++) {
        final h = nextServer(hits, tried, bad);
        // on bad Wi-Fi every route loses packets, and there is nothing to find
        if (h == null || (leastLoss != null && since.elapsed.inSeconds >= 8)) break;
        _giveWay();
        tried.add(h.endpoint);
        _noise = _noiseNamed(h.noise);
        warpNote = 'Trying ${h.endpoint}';
        final r = await _tryEndpoint(h.endpoint, w.port);
        if (r == null) continue;
        if (w.locations.isEmpty || w.locations.contains(r.colo)) {
          if (await keep(h, r)) return true;
          continue;
        }
        elsewhere.add(h);
        bad.add(h);
        Log.add('warp', '${h.endpoint} lands in ${r.colo}, not in ${w.locations.join('/')}');
      }
      return false;
    }

    /// Every server lost packets: the one that lost fewest is still better than nothing.
    Future<bool> settle({String? note}) async {
      final l = leastLoss;
      if (l == null) return false;
      _noise = _noiseNamed(l.$1.noise);
      final r = await _tryEndpoint(l.$1.endpoint, w.port);
      if (r == null) return false;
      await _connected(l.$1.endpoint, r, note: note, loss: l.$3);
      return true;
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
    if (await tryHits(hits) || await settle()) return;

    if (w.endpoint == 'auto' && w.deepScan) {
      await _stopXrayOnly();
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
      if (await tryHits(hits) || await settle()) return;
    }

    _giveWay();
    if (!w.strictLocation) {
      String note(TraceResult r) => 'None of your locations right now; using ${colos[r.colo] ?? r.colo}';
      bad.clear();
      tried.clear();
      for (var i = 0; i < 4; i++) {
        final h = nextServer(elsewhere, tried, bad);
        if (h == null) break;
        tried.add(h.endpoint);
        _noise = _noiseNamed(h.noise);
        final r = await _tryEndpoint(h.endpoint, w.port);
        if (r != null && await keep(h, r, note: note(r))) return;
      }
      if (leastLoss != null && await settle(note: note(leastLoss!.$2))) return;
    }
    await _stopWarp();
    warpState = 'failed';
    warpNote = elsewhere.isNotEmpty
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
    String at(bool h2) => '${h2 ? masqueAccount!.endpointH2V4 : masqueAccount!.endpointV4}:443';
    Future<TraceResult?> open(bool h2) async {
      _giveWay();
      warpNote = 'Trying MASQUE over ${h2 ? 'HTTP/2' : 'HTTP/3'}';
      return await _startUsque(h2) ? await _tryEndpoint(at(h2), w.port) : null;
    }

    Future<void> use(bool h2, TraceResult r, double? loss) {
      _masqueH2 = h2;
      return _connected(at(h2), r, loss: loss);
    }

    // HTTP/2 only goes first where HTTP/3 was blocked in the last day
    final last = _lastGood();
    _h3Blocked = last?['network'] == _netKey ? DateTime.tryParse('${last?['blocked']}') : null;
    if (_h3Blocked != null && DateTime.now().difference(_h3Blocked!).inHours >= 24) _h3Blocked = null;
    final order = switch (w.masqueTransport) {
      'h3' => [false],
      'h2' => [true],
      _ => _h3Blocked != null ? [true, false] : [false, true],
    };
    double? h3Loss;
    for (final h2 in order) {
      final r = await open(h2);
      if (r == null) {
        if (!h2) _h3Blocked = DateTime.now();
        continue;
      }
      warpNote = 'Checking for lost packets';
      var loss = await udpLoss(w.port);
      // over TCP one lost packet holds up all the answers behind it, so counting those says little
      // about the route: ask that itself, or keep what HTTP/3 found
      if (h2 && loss != 1) loss = h3Loss != null && h3Loss != 1 ? h3Loss : await tcpLoss(masqueAccount!.endpointH2V4, 443);
      _giveWay();
      if (!h2 && order.last && isLossy(loss)) {
        // downloads hold up better over HTTP/2 there, because TCP sends lost packets again
        Log.add('warp', 'MASQUE over HTTP/3 loses ${(loss! * 100).round()}% of packets; trying HTTP/2');
        h3Loss = loss;
        continue;
      }
      if (!h2) _h3Blocked = null;
      return use(h2, r, loss);
    }
    if (h3Loss != null) {
      final r = await open(false);
      if (r != null) return use(false, r, h3Loss);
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
        rules: settings.warp.enabled ? _rules : const [],
        devicePort: Platform.isAndroid && settings.warp.enabled && _rules.isNotEmpty && port == settings.warp.port ? _devicePort : null,
        unblockPort: _proxy != null && !settings.unblock.enabled ? settings.unblock.proxy.port : null,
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

  Future<void> _connected(String ep, TraceResult r, {String? note, double? loss}) async {
    _xrayEndpoint = ep;
    warpTrace = r;
    warpLoss = loss;
    _lossTicks = 0;
    _lossDoubt = false;
    warpState = 'on';
    warpNote = note ?? '';
    _retryStep = 0;
    _retryAt = null;
    final n = _masque ? 'MASQUE ${_masqueH2 ? 'HTTP/2' : 'HTTP/3'}' : (_noise ?? noiseFor(settings.warp)).name;
    Log.add('warp', 'connected via $ep ($n): ${r.colo} ${r.ms} ms');
    if (_masque) {
      File(_lastMasquePath).writeAsStringSync(jsonEncode({'network': _netKey, 'blocked': _h3Blocked?.toIso8601String()}));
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

  /// Routes change: look again every five minutes. While something big is downloading, that alone
  /// drops packets, and one bad reading can be a passing hiccup, so it takes two in a row to warn.
  Future<void> _checkLoss() async {
    if (_masque && _masqueH2) return; // TCP hides it, and it was measured before connecting
    if (++_lossTicks < 10) return;
    if (traffic.down + traffic.up > 250000) return;
    final loss = await udpLoss(settings.warp.port);
    if (loss == null || warpState != 'on') return;
    if (isLossy(loss) && !isLossy(warpLoss)) {
      _lossDoubt = !_lossDoubt;
      if (_lossDoubt) return;
      Log.add('warp', 'now losing ${(loss * 100).round()}% of packets');
    }
    warpLoss = loss;
    _lossDoubt = false;
    _lossTicks = 0;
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
          await _checkLoss();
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
        final loss = r == null ? null : await udpLoss(w.port + 50);
        out.add({...h.toJson(), if (r != null) ...r.toJson(), 'loss': loss, 'ok': r != null});
        lastScan = [
          ...out,
          for (final x in hits.skip(out.length)) {...x.toJson(), 'ok': true},
        ];
      }
      bool clean(Map r) => r['ok'] == true && !isLossy(r['loss']);
      lastScan = [
        ...out.where(clean),
        ...out.where((r) => !clean(r)),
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
      'loss': warpLoss,
      'city': warpTrace == null ? null : colos[warpTrace!.colo],
      'account': account?.publicJson(),
      'scanning': scanning,
      'scan': lastScan,
    },
    'system': {'proxyPort': _systemProxyPort, 'dns': _systemDns, 'note': systemNote},
    'traffic': traffic.toJson(),
    'gaming': gaming.toJson(),
    'health': health.toJson(),
    'here': network?.toJson(),
    'autoNote': autoNote,
    'share': {...?_share?.toJson(), 'note': shareNote},
    'find': {'busy': findBusy, 'note': findNote, 'list': [for (final a in finding) a.toJson()]},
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
    await gaming.tick(GamingSettings());
    _trafficTimer?.cancel();
    updater.stop();
    await _setSystemProxy(null, settings.unblock.bypass);
    await _setSystemDns(false);
    await _front?.stop();
    await _relay?.stop();
    await _only?.stop();
    if (_share != null) {
      await _share?.stop();
      await _shareFirewall(null);
    }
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
