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

import 'dart:io';

/// The program that starts and watches services on this Linux system. The engine needs one: it runs
/// as root from boot, is started again if it dies, and restarts itself by exiting after an update.
enum InitSystem {
  systemd,
  openrc,
  runit,
  dinit,
  s6,
  sysv;

  static const service = 'openair-engine';
  static const _root = '/opt/openair';
  static const _script = '$_root/service.sh';

  /// Null when none of them runs this system.
  static InitSystem? detect() {
    bool dir(String p) => Directory(p).existsSync();
    if (dir('/run/systemd/system')) return systemd;
    var first = '';
    try {
      first = File('/proc/1/comm').readAsStringSync().trim();
    } catch (_) {}
    if (first == 'dinit') return dinit;
    if (first == 'runit' || dir('/run/runit')) return runit;
    if (dir('/run/openrc')) return openrc;
    if (dir('/run/s6-rc') && _has('s6-service') && _has('s6-db-reload')) return s6;
    if (dir('/etc/init.d') && (_has('update-rc.d') || _has('chkconfig'))) return sysv;
    return null;
  }

  static bool _has(String exe) => [
    '/usr/bin',
    '/usr/sbin',
    '/bin',
    '/sbin',
  ].any((d) => FileSystemEntity.typeSync('$d/$exe') != FileSystemEntityType.notFound);

  static String _first(List<String> dirs) => dirs.firstWhere((d) => Directory(d).existsSync(), orElse: () => dirs.last);

  // Void and Devuan keep runit's services in /etc/sv, Artix in /etc/runit/sv
  static String get _runitService => '${_first(['/etc/runit/sv', '/etc/sv'])}/$service';
  static String get _runitLink => '${_first(['/etc/runit/runsvdir/default', '/etc/service'])}/$service';
  static String get _s6Service => '${_first(['/etc/s6/adminsv', '/etc/s6/sv'])}/$service';
  static const _systemdUnit = '/etc/systemd/system/$service.service';
  static const _dinitService = '/etc/dinit.d/$service';
  static const _initScript = '/etc/init.d/$service';

  static Future<String> _must(String exe, List<String> args) async {
    final r = await Process.run(exe, args);
    if (r.exitCode != 0) {
      final said = '${r.stderr}'.trim();
      throw StateError('$exe ${args.join(' ')}: ${said.isEmpty ? '${r.stdout}'.trim() : said}');
    }
    return '${r.stdout}'.trim();
  }

  static Future<void> _try(String exe, List<String> args) async {
    try {
      await Process.run(exe, args);
    } on ProcessException {
      // not on this system
    }
  }

  static Future<void> _write(String path, String text, {bool run = false}) async {
    File(path)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);
    await _must('chmod', [run ? '755' : '644', path]);
  }

  /// Start [command] now and at every boot, as root.
  Future<void> install(String command) async {
    if (this != systemd) {
      await _write(_script, '''#!/bin/sh
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
umask 077
exec $command >/dev/null 2>&1
''', run: true);
    }
    switch (this) {
      case systemd:
        await _write(_systemdUnit, '''[Unit]
Description=OpenAir engine (Unblock, DNS and WARP)
Wants=network-online.target
After=network-online.target

[Service]
ExecStart=$command
Restart=always
RestartSec=2
UMask=0077

[Install]
WantedBy=multi-user.target
''');
        await _must('systemctl', ['daemon-reload']);
        await _must('systemctl', ['enable', '--now', service]);
      case openrc:
        await _write(_initScript, '''#!/sbin/openrc-run
description="OpenAir engine (Unblock, DNS and WARP)"
supervisor=supervise-daemon
command=$_script
respawn_delay=2
respawn_max=0

depend() {
	after net
}
''', run: true);
        await _must('rc-update', ['add', service, 'default']);
        await _must('rc-service', [service, 'start']);
      case runit:
        await _write('$_runitService/run', '#!/bin/sh\nexec $_script\n', run: true);
        final link = Link(_runitLink);
        if (!link.existsSync()) link.createSync(_runitService);
        // runit looks for new services every five seconds
        for (var i = 0; i < 20 && !_runitUp; i++) {
          await Future.delayed(const Duration(milliseconds: 500));
        }
        if (!_runitUp) throw StateError('runit did not pick up $_runitLink');
        await _must('sv', ['up', _runitService]);
      case dinit:
        await _write(_dinitService, '''type = process
command = $_script
restart = true
restart-delay = 2
restart-limit-count = 0
''');
        // a description dinit has read before is kept until told otherwise
        await _try('dinitctl', ['reload', service]);
        await _must('dinitctl', ['enable', service]);
        await _must('dinitctl', ['start', service]);
      case s6:
        await _write('$_s6Service/type', 'longrun\n');
        await _write('$_s6Service/run', '#!/bin/sh\nexec $_script\n', run: true);
        await _must('s6-service', ['add', 'default', service]);
        await _must('s6-db-reload', []);
        await _must('s6-rc', ['-u', 'change', service]);
      case sysv:
        await _write(_initScript, _sysvScript, run: true);
        if (_has('update-rc.d')) {
          await _must('update-rc.d', [service, 'defaults']);
        } else {
          await _must('chkconfig', ['--add', service]);
        }
        await _must(_initScript, ['start']);
    }
  }

  static bool get _runitUp => FileSystemEntity.typeSync('$_runitService/supervise/ok') != FileSystemEntityType.notFound;

  /// Stop it until the next boot or [install]. Fine when it was never installed.
  Future<void> stop() => switch (this) {
    systemd => _try('systemctl', ['stop', service]),
    openrc => File(_initScript).existsSync() ? _try('rc-service', [service, 'stop']) : Future.value(),
    runit => _runitUp ? _try('sv', ['-w', '15', 'force-stop', _runitService]) : Future.value(),
    dinit => _try('dinitctl', ['stop', service]),
    s6 => _try('s6-rc', ['-d', 'change', service]),
    sysv => File(_initScript).existsSync() ? _try(_initScript, ['stop']) : Future.value(),
  };

  Future<void> remove() async {
    void gone(String path) {
      final t = FileSystemEntity.typeSync(path, followLinks: false);
      if (t == FileSystemEntityType.directory) Directory(path).deleteSync(recursive: true);
      if (t == FileSystemEntityType.file) File(path).deleteSync();
      if (t == FileSystemEntityType.link) Link(path).deleteSync();
    }

    await stop();
    switch (this) {
      case systemd:
        await _try('systemctl', ['disable', service]);
        gone(_systemdUnit);
        await _try('systemctl', ['daemon-reload']);
      case openrc:
        await _try('rc-update', ['del', service, 'default']);
        gone(_initScript);
      case runit:
        gone(_runitLink);
        // its watcher leaves once the link is gone, and until then would put its files back
        await _try('sv', ['exit', _runitService]);
        await Future.delayed(const Duration(seconds: 1));
        gone(_runitService);
      case dinit:
        await _try('dinitctl', ['disable', service]);
        await _try('dinitctl', ['unload', service]);
        gone(_dinitService);
      case s6:
        await _try('s6-service', ['delete', 'default', service]);
        gone(_s6Service);
        await _try('s6-db-reload', []);
      case sysv:
        if (_has('chkconfig') && !_has('update-rc.d')) await _try('chkconfig', ['--del', service]);
        gone(_initScript);
        if (_has('update-rc.d')) await _try('update-rc.d', [service, 'remove']);
    }
    gone(_script);
  }

  // SysV starts things and forgets them, so the script brings its own watcher
  static const _sysvScript =
      '''#!/bin/sh
### BEGIN INIT INFO
# Provides:          $service
# Required-Start:    \$local_fs \$remote_fs \$network
# Required-Stop:     \$local_fs \$remote_fs \$network
# Default-Start:     2 3 4 5
# Default-Stop:      0 1 6
# Short-Description: OpenAir engine (Unblock, DNS and WARP)
### END INIT INFO
# chkconfig: 2345 90 10
# description: OpenAir engine (Unblock, DNS and WARP)

pidfile=/run/$service.pid

running() {
  [ -f "\$pidfile" ] && pid=\$(cat "\$pidfile") && [ -n "\$pid" ] && grep -q $service "/proc/\$pid/cmdline" 2>/dev/null
}

case "\$1" in
  watch)
    echo \$\$ > "\$pidfile"
    stop=
    child=
    trap 'stop=1; kill "\$child" 2>/dev/null' TERM INT
    while [ -z "\$stop" ]; do
      $_script &
      child=\$!
      wait "\$child"
      [ -n "\$stop" ] || sleep 2
    done
    # the engine puts the network back before it leaves
    while kill -0 "\$child" 2>/dev/null; do wait "\$child"; done
    rm -f "\$pidfile"
    ;;
  start)
    running && exit 0
    setsid "\$0" watch </dev/null >/dev/null 2>&1 &
    ;;
  stop)
    running || exit 0
    kill "\$pid"
    n=0
    while running && [ \$n -lt 15 ]; do sleep 1; n=\$((n + 1)); done
    ! running
    ;;
  restart|force-reload)
    "\$0" stop
    "\$0" start
    ;;
  status)
    if running; then echo "$service is running"; else echo "$service is stopped"; exit 3; fi
    ;;
  *)
    echo "Usage: \$0 {start|stop|restart|status}"
    exit 2
    ;;
esac
''';
}
