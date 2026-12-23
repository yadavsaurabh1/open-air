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

import '../log.dart';
import '../settings.dart';

/// Points the device at the local proxy and DNS server, and puts everything back afterwards.
abstract class SystemNet {
  /// The port the local DNS server must listen on so the system can use it.
  int get dnsPort;

  /// Route the system's proxy setting to 127.0.0.1:[port]; null turns it off (restores).
  /// [exclude]: apps to leave out, where the system routes per app (Android's VPN).
  Future<void> setProxy(int? port, List<String> bypass, {List<String> exclude = const []});

  /// Null when WARP can take over the whole device with a TUN; otherwise what is missing.
  Future<String?> tunBlocker(String xray);

  /// Use the local DNS server (true) or put the previous DNS back (false).
  Future<void> setDns(bool on);

  /// Undo everything this app changed, even after a crash (from the saved backup).
  Future<void> restore();

  /// [user]: Linux, the account whose desktop proxy settings to change when the engine runs as root.
  static SystemNet forPlatform(String dataDir, {String? user}) {
    if (Platform.isMacOS) return MacNet(dataDir);
    if (Platform.isWindows) return WindowsNet(dataDir);
    if (Platform.isLinux) return LinuxNet(dataDir, user: user);
    return NoSystemNet();
  }
}

/// A system that can hold the Wi-Fi awake for a game itself (Android).
abstract class WifiKeeper {
  Future<void> keepWifiAwake(bool on);
}

/// For platforms where the app routes traffic itself (Android's VPN service) or the user only
/// wants apps they configure by hand.
class NoSystemNet implements SystemNet {
  @override
  int get dnsPort => 5353;
  @override
  Future<void> setProxy(int? port, List<String> bypass, {List<String> exclude = const []}) async {}
  @override
  Future<void> setDns(bool on) async {}
  @override
  Future<void> restore() async {}
  @override
  Future<String?> tunBlocker(String xray) async => 'System changes are turned off for this engine';
}

/// Remembers the settings we replaced, on disk, so a crash can't leave the system broken.
class Backup {
  final File file;
  Backup(String dataDir) : file = File('$dataDir${Platform.pathSeparator}system-backup.json');

  Map<String, dynamic> read() {
    try {
      return jsonDecode(file.readAsStringSync());
    } catch (_) {
      return {};
    }
  }

  void write(Map<String, dynamic> m) => writeWhole(file.path, jsonEncode(m));

  /// Save [value] under [key] unless something is already saved there (the original wins).
  void keep(String key, Object value) {
    final m = read();
    if (!m.containsKey(key)) {
      m[key] = value;
      write(m);
    }
  }

  Object? take(String key) {
    final m = read();
    final v = m.remove(key);
    write(m);
    return v;
  }
}

/// Windows: the background service's own folder. Only administrators can change what is in it, so
/// nothing running as the user can swap the engine, which runs with administrator rights.
String windowsServiceDir() {
  try {
    final r = Process.runSync('reg', [
      'query',
      r'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion',
      '/v',
      'ProgramFilesDir',
      '/reg:64',
    ]);
    final dir = RegExp(r'ProgramFilesDir\s+REG_\w+\s+(.+)').firstMatch('${r.stdout}')?.group(1)?.trim();
    if (dir != null && dir.isNotEmpty) return '$dir\\OpenAir Engine';
  } catch (_) {}
  return r'C:\Program Files\OpenAir Engine';
}

bool _isRoot() => Process.runSync('id', ['-u']).stdout.toString().trim() == '0';

bool runningAsRoot() => !Platform.isWindows && _isRoot();

Future<String> run(String exe, List<String> args) async {
  final r = await Process.run(exe, args);
  if (r.exitCode != 0) {
    final msg = '$exe ${args.join(' ')}: ${(r.stderr as String).trim()} ${(r.stdout as String).trim()}';
    Log.add('system', msg);
    throw ProcessException(exe, args, msg, r.exitCode);
  }
  return (r.stdout as String).trim();
}

// ---------------------------------------------------------------- macOS (engine runs as root)

class MacNet implements SystemNet {
  final Backup backup;
  MacNet(String dataDir) : backup = Backup(dataDir);

  /// The interface the Mac reaches the internet by, whatever tunnels sit on top of it.
  Future<String?> primaryInterface() async {
    try {
      final out = await run('scutil', ['--nwi']);
      final m = RegExp(r'^\s+(\w+) : flags', multiLine: true).firstMatch(out);
      final name = m?.group(1);
      return name == null || name.startsWith('utun') ? null : name;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String?> tunBlocker(String xray) async =>
      _isRoot() ? null : 'System-wide WARP needs the background service (Settings → Reinstall service)';

  @override
  int get dnsPort => 53;

  Future<List<String>> _services() async {
    final out = await run('networksetup', ['-listallnetworkservices']);
    return out.split('\n').skip(1).where((l) => l.trim().isNotEmpty && !l.startsWith('*')).toList();
  }

  @override
  Future<void> setDns(bool on) async {
    for (final s in await _services()) {
      if (on) {
        final cur = await run('networksetup', ['-getdnsservers', s]);
        final ips = cur.contains("aren't any")
            ? <String>[]
            : cur.split('\n').where((l) => l.trim() != '127.0.0.1').toList();
        backup.keep('dns:$s', ips);
        await run('networksetup', ['-setdnsservers', s, '127.0.0.1']);
      } else {
        // a service added while the fix was on was never changed, so it keeps what the user set
        final saved = (backup.read()['dns:$s'] as List?)?.cast<String>();
        if (saved == null) continue;
        await run('networksetup', [
          '-setdnsservers',
          s,
          ...(saved.isEmpty ? ['Empty'] : saved),
        ]);
        backup.take('dns:$s');
      }
    }
    await Process.run('dscacheutil', ['-flushcache']);
    await Process.run('killall', ['-HUP', 'mDNSResponder']);
    Log.add('system', on ? 'system DNS -> 127.0.0.1' : 'system DNS restored');
  }

  @override
  Future<void> setProxy(int? port, List<String> bypass, {List<String> exclude = const []}) async {
    for (final s in await _services()) {
      if (port != null) {
        final cur = await run('networksetup', ['-getsocksfirewallproxy', s]);
        String field(String k) => RegExp('^$k: (.*)\$', multiLine: true).firstMatch(cur)?.group(1)?.trim() ?? '';
        if (!(field('Server') == '127.0.0.1' && field('Enabled') == 'Yes')) {
          final bypassed = await run('networksetup', ['-getproxybypassdomains', s]);
          backup.keep('socks:$s', {
            'enabled': field('Enabled') == 'Yes',
            'server': field('Server'),
            'port': field('Port'),
            'bypass': bypassed.contains("aren't any") ? <String>[] : bypassed.split('\n').map((l) => l.trim()).toList(),
          });
        }
        await run('networksetup', ['-setsocksfirewallproxy', s, '127.0.0.1', '$port']);
        await run('networksetup', ['-setproxybypassdomains', s, ...bypass]);
      } else {
        final saved = backup.read()['socks:$s'] as Map?;
        if (saved != null && saved['enabled'] == true && (saved['server'] as String).isNotEmpty) {
          await run('networksetup', ['-setsocksfirewallproxy', s, saved['server'], saved['port']]);
        } else {
          await run('networksetup', ['-setsocksfirewallproxystate', s, 'off']);
        }
        final bypass = (saved?['bypass'] as List?)?.cast<String>().where((d) => d.isNotEmpty).toList();
        if (bypass != null) {
          await run('networksetup', [
            '-setproxybypassdomains',
            s,
            ...(bypass.isEmpty ? ['Empty'] : bypass),
          ]);
        }
        backup.take('socks:$s');
      }
    }
    Log.add('system', port != null ? 'system proxy -> 127.0.0.1:$port' : 'system proxy restored');
  }

  @override
  Future<void> restore() async {
    final keys = backup.read().keys.toList();
    if (keys.any((k) => k.startsWith('dns:'))) await setDns(false);
    if (keys.any((k) => k.startsWith('socks:'))) await setProxy(null, const []);
  }
}

// ---------------------------------------------------------------- Windows (engine runs as user)

class WindowsNet implements SystemNet {
  final Backup backup;
  WindowsNet(String dataDir) : backup = Backup(dataDir);

  @override
  Future<String?> tunBlocker(String xray) async {
    if ((await Process.run('net', ['session'])).exitCode != 0) {
      return 'System-wide WARP needs the background service, which runs as administrator';
    }
    final dll = '${File(xray).parent.path}${Platform.pathSeparator}wintun.dll';
    return File(dll).existsSync() ? null : 'wintun.dll is missing next to xray.exe';
  }

  static const _key = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings';

  @override
  int get dnsPort => 53; // Windows has no privileged ports

  Future<String?> _reg(String name) async {
    final r = await Process.run('reg', ['query', _key, '/v', name]);
    if (r.exitCode != 0) return null;
    final m = RegExp('$name\\s+REG_\\w+\\s+(.*)').firstMatch(r.stdout as String);
    return m?.group(1)?.trim();
  }

  Future<void> _set(String name, String type, String value) =>
      run('reg', ['add', _key, '/v', name, '/t', type, '/d', value, '/f']);

  /// Tell WinINet (and browsers that follow it) that the proxy setting changed.
  Future<void> _refresh() => Process.run('powershell', [
    '-NoProfile',
    '-Command',
    r'''$s='[DllImport("wininet.dll")] public static extern bool InternetSetOption(int a,int b,int c,int d);';
$t=Add-Type -MemberDefinition $s -Name W -Namespace I -PassThru; $t::InternetSetOption(0,39,0,0)|Out-Null; $t::InternetSetOption(0,37,0,0)|Out-Null''',
  ]);

  @override
  Future<void> setProxy(int? port, List<String> bypass, {List<String> exclude = const []}) async {
    if (port != null) {
      backup.keep('proxy', {
        'enable': await _reg('ProxyEnable') ?? '0x0',
        'server': await _reg('ProxyServer') ?? '',
        'override': await _reg('ProxyOverride') ?? '',
      });
      await _set('ProxyEnable', 'REG_DWORD', '1');
      await _set('ProxyServer', 'REG_SZ', 'socks=127.0.0.1:$port');
      await _set('ProxyOverride', 'REG_SZ', ['<local>', ...bypass].join(';'));
    } else {
      final saved = backup.read()['proxy'] as Map?;
      await _set('ProxyEnable', 'REG_DWORD', saved?['enable'] == '0x1' ? '1' : '0');
      if (saved != null) {
        await _set('ProxyServer', 'REG_SZ', saved['server']);
        await _set('ProxyOverride', 'REG_SZ', saved['override']);
      }
      backup.take('proxy');
    }
    await _refresh();
    Log.add('system', port != null ? 'system proxy -> 127.0.0.1:$port' : 'system proxy restored');
  }

  /// Changing adapter DNS needs admin, which the engine has as the background service.
  /// Stop makes a failed change exit non-zero, so it is reported instead of logged as done.
  Future<void> _elevated(String command) =>
      run('powershell', ['-NoProfile', '-NonInteractive', '-Command', "\$ErrorActionPreference = 'Stop'; $command"]);

  @override
  Future<void> setDns(bool on) async {
    if (on) {
      // the adapter's own setting from the registry: empty means DNS comes from DHCP, which is what
      // restoring must give back, not the servers DHCP happened to hand out on this network
      final cur = await run('powershell', [
        '-NoProfile',
        '-Command',
        r"Get-NetAdapter | ? Status -eq Up | % { $_.ifIndex.ToString() + '=' + (Get-ItemProperty -Path ('HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\' + $_.InterfaceGuid) -Name NameServer -ErrorAction SilentlyContinue).NameServer }",
      ]);
      final saved = _parseDns(backup.read()['dns'] as String? ?? '');
      for (final MapEntry(:key, :value) in _parseDns(cur).entries) {
        if (!value.contains('127.0.0.1')) saved.putIfAbsent(key, () => value);
      }
      if (saved.isNotEmpty) {
        final m = backup.read();
        m['dns'] = saved.entries.map((e) => '${e.key}=${e.value.join(',')}').join('\n');
        backup.write(m);
      }
      await _elevated(
        r"Get-NetAdapter | ? Status -eq Up | % { Set-DnsClientServerAddress -InterfaceIndex $_.ifIndex -ServerAddresses 127.0.0.1 }",
      );
    } else {
      final cmds = <String>[];
      for (final MapEntry(key: idx, value: ips) in _parseDns(backup.read()['dns'] as String? ?? '').entries) {
        final set = ips.isEmpty
            ? 'Set-DnsClientServerAddress -InterfaceIndex $idx -ResetServerAddresses'
            : "Set-DnsClientServerAddress -InterfaceIndex $idx -ServerAddresses ${ips.map((i) => "'$i'").join(',')}";
        // an adapter saved before a restart (WARP's, a hotspot) may be gone now
        cmds.add('if (Get-NetAdapter -InterfaceIndex $idx -ErrorAction SilentlyContinue) { $set }');
      }
      // anything still pointing at OpenAir (an adapter that wasn't saved) goes back to DHCP
      cmds.add(
        r"Get-NetAdapter | % { if ((Get-DnsClientServerAddress -InterfaceIndex $_.ifIndex -AddressFamily IPv4).ServerAddresses -contains '127.0.0.1') { Set-DnsClientServerAddress -InterfaceIndex $_.ifIndex -ResetServerAddresses } }",
      );
      await _elevated(cmds.join('; '));
      backup.take('dns');
    }
    await Process.run('ipconfig', ['/flushdns']);
    Log.add('system', on ? 'system DNS -> 127.0.0.1' : 'system DNS restored');
  }

  /// At boot, before anyone has logged in: DNS is the one setting that belongs to the whole PC.
  Future<void> restoreDns() async {
    if (backup.read().containsKey('dns')) await setDns(false);
  }

  /// "12=1.1.1.1,8.8.8.8" lines to index -> servers; an empty list means DHCP.
  static Map<String, List<String>> _parseDns(String text) => {
    for (final line in text.split('\n').where((l) => l.contains('=')))
      if (int.tryParse(line.split('=')[0].trim()) != null)
        line.split('=')[0].trim(): line
            .split('=')[1]
            .split(RegExp(r'[\s,]+'))
            .map((i) => i.trim())
            .where((i) => InternetAddress.tryParse(i) != null)
            .toList(),
  };

  @override
  Future<void> restore() async {
    final m = backup.read();
    if (m.containsKey('dns')) await setDns(false);
    if (m.containsKey('proxy')) await setProxy(null, const []);
  }

  /// The IPv4 address of the adapter that reaches the internet, ignoring a TUN on top of it
  /// (a TUN's default route has no next hop).
  Future<String?> physicalAddress() async {
    try {
      final ip = await run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r"$r = Get-NetRoute -DestinationPrefix 0.0.0.0/0 -ErrorAction SilentlyContinue | ? { $_.NextHop -ne '0.0.0.0' } | "
            r"Sort-Object { $_.RouteMetric + $_.InterfaceMetric } | Select-Object -First 1; "
            r"if ($r) { (Get-NetIPAddress -InterfaceIndex $r.ifIndex -AddressFamily IPv4 | Select-Object -First 1).IPAddress }",
      ]);
      return InternetAddress.tryParse(ip.trim())?.address;
    } catch (_) {
      return null;
    }
  }
}

// ---------------------------------------------------------------- Linux (engine runs as user)

class LinuxNet implements SystemNet {
  final Backup backup;
  final String? user;
  LinuxNet(String dataDir, {this.user}) : backup = Backup(dataDir);

  @override
  Future<String?> tunBlocker(String xray) async {
    if (!_isRoot()) return 'System-wide WARP needs the background service (Settings → Reinstall)';
    _loosen();
    return null;
  }

  // Some distributions drop what arrives on an interface the routes don't point to ("strict" reverse
  // path filtering). With the tunnel as the default route that is every answer from the internet.
  static File _rp(String link) => File('/proc/sys/net/ipv4/conf/$link/rp_filter');

  void _loosen() {
    try {
      final all = _rp('all').readAsStringSync().trim();
      final was = <String, String>{};
      for (final d in Directory('/proc/sys/net/ipv4/conf').listSync()) {
        final link = d.path.split('/').last;
        if (link == 'all' || link == 'default' || link == 'lo' || link.startsWith('utun')) continue;
        final own = _rp(link).readAsStringSync().trim();
        if (own == '2' || (own != '1' && all != '1')) continue;
        was[link] = own;
        _rp(link).writeAsStringSync('2');
      }
      if (was.isEmpty) return;
      final before = (backup.read()['rpfilter'] as Map?) ?? const {};
      backup.take('rpfilter');
      backup.keep('rpfilter', {...was, ...before});
      Log.add('system', 'reverse path filter loosened on ${was.keys.join(', ')}, so answers get past the tunnel');
    } catch (e) {
      Log.add('system', 'could not loosen the reverse path filter: $e');
    }
  }

  void _tighten(Map was) {
    was.forEach((link, value) {
      try {
        _rp('$link').writeAsStringSync('$value');
      } catch (_) {} // that interface is gone
    });
    backup.take('rpfilter');
  }

  // without systemd there is no systemd-resolved, and programs read /etc/resolv.conf themselves
  late final bool _resolvConf = _isRoot() && !Directory('/run/systemd/system').existsSync();

  // systemd-resolved accepts address:port; resolv.conf only knows port 53
  @override
  int get dnsPort => _resolvConf ? 53 : 5354;

  static final _conf = File('/etc/resolv.conf');
  static final _confBefore = File('/etc/resolv.conf.before-openair');
  static const _confMark = '# Written by OpenAir while its DNS fix is on.';
  Timer? _confWatch;

  bool get _confOurs {
    try {
      return _conf.readAsStringSync().startsWith(_confMark);
    } catch (_) {
      return false;
    }
  }

  // The file, or the link it often is, is moved aside and moved back. NetworkManager and DHCP
  // clients write it again whenever they please, so what they wrote last is what gets put back.
  void _takeConf() {
    if (_confOurs) return;
    final keep = <String>[];
    if (FileSystemEntity.typeSync(_conf.path, followLinks: false) != FileSystemEntityType.notFound) {
      try {
        keep.addAll(_conf.readAsLinesSync().where((l) => RegExp(r'^\s*(search|domain|options)\s').hasMatch(l)));
      } catch (_) {}
      _conf.renameSync(_confBefore.path);
    }
    final fresh = File('${_conf.path}.openair')
      ..writeAsStringSync([_confMark, 'nameserver 127.0.0.1', ...keep, ''].join('\n'));
    Process.runSync('chmod', ['644', fresh.path]);
    fresh.renameSync(_conf.path);
  }

  void _giveBackConf() {
    if (_confOurs) {
      if (FileSystemEntity.typeSync(_confBefore.path, followLinks: false) != FileSystemEntityType.notFound) {
        _confBefore.renameSync(_conf.path);
      } else {
        _conf.deleteSync();
      }
    } else if (FileSystemEntity.typeSync(_confBefore.path, followLinks: false) != FileSystemEntityType.notFound) {
      _confBefore.deleteSync();
    }
  }

  String? _bus;

  // the service runs as root, but the proxy setting lives in the user's desktop session
  Future<String> _gs(List<String> a) async {
    final u = user;
    if (u == null || !_isRoot()) return run('gsettings', a);
    _bus ??= 'unix:path=/run/user/${await run('id', ['-u', u])}/bus';
    return run('runuser', ['-u', u, '--', 'env', 'DBUS_SESSION_BUS_ADDRESS=$_bus', 'gsettings', ...a]);
  }

  @override
  Future<void> setProxy(int? port, List<String> bypass, {List<String> exclude = const []}) async {
    if (port != null) {
      backup.keep('proxy', {
        'mode': await _gs(['get', 'org.gnome.system.proxy', 'mode']),
        'host': await _gs(['get', 'org.gnome.system.proxy.socks', 'host']),
        'port': await _gs(['get', 'org.gnome.system.proxy.socks', 'port']),
        'ignore': await _gs(['get', 'org.gnome.system.proxy', 'ignore-hosts']),
      });
      await _gs(['set', 'org.gnome.system.proxy.socks', 'host', '127.0.0.1']);
      await _gs(['set', 'org.gnome.system.proxy.socks', 'port', '$port']);
      await _gs(['set', 'org.gnome.system.proxy', 'ignore-hosts', jsonEncode(bypass).replaceAll('"', "'")]);
      await _gs(['set', 'org.gnome.system.proxy', 'mode', 'manual']);
    } else {
      // taken only once it worked: at boot the user's session may not be there yet
      final s = backup.read()['proxy'] as Map?;
      if (s != null) {
        await _gs(['set', 'org.gnome.system.proxy.socks', 'host', s['host']]);
        await _gs(['set', 'org.gnome.system.proxy.socks', 'port', s['port']]);
        await _gs(['set', 'org.gnome.system.proxy', 'ignore-hosts', s['ignore']]);
        await _gs(['set', 'org.gnome.system.proxy', 'mode', s['mode']]);
        backup.take('proxy');
      } else {
        await _gs(['set', 'org.gnome.system.proxy', 'mode', 'none']);
      }
    }
    Log.add('system', port != null ? 'system proxy -> 127.0.0.1:$port' : 'system proxy restored');
  }

  Future<String> _defaultLink() async {
    final out = await run('ip', ['-4', 'route', 'show', 'default']);
    final links = RegExp(r'dev (\S+)').allMatches(out).map((m) => m[1]!);
    return links.where((l) => !l.startsWith('utun')).firstOrNull ?? ''; // utun: OpenAir's own tunnel
  }

  @override
  Future<void> setDns(bool on) async {
    if (_resolvConf) {
      _confWatch?.cancel();
      if (on) {
        backup.keep('resolvconf', true);
        _takeConf();
        _confWatch = Timer.periodic(const Duration(seconds: 5), (_) {
          try {
            _takeConf();
          } catch (_) {}
        });
      } else {
        _giveBackConf();
        backup.take('resolvconf');
      }
      Log.add('system', on ? 'system DNS -> 127.0.0.1 in /etc/resolv.conf' : '/etc/resolv.conf put back');
      return;
    }
    final link = on ? await _defaultLink() : (backup.read()['dnslink'] as String? ?? await _defaultLink());
    if (link.isEmpty) throw StateError('no default network interface');
    if (on) {
      backup.keep('dnslink', link);
      await run('resolvectl', ['--no-ask-password', 'dns', link, '127.0.0.1:$dnsPort']);
      await run('resolvectl', ['--no-ask-password', 'domain', link, '~.']);
    } else {
      await run('resolvectl', ['--no-ask-password', 'revert', link]);
      backup.take('dnslink');
    }
    Log.add('system', on ? 'system DNS -> 127.0.0.1:$dnsPort on $link' : 'system DNS restored on $link');
  }

  @override
  Future<void> restore() async {
    final m = backup.read();
    if (m.containsKey('dnslink') || m.containsKey('resolvconf')) await setDns(false);
    if (m.containsKey('proxy')) await setProxy(null, const []);
    if (m['rpfilter'] is Map) _tighten(m['rpfilter'] as Map);
  }
}
