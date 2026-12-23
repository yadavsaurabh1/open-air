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

/// Set by the release build (--dart-define=OPENAIR_VERSION=1.2.3); empty in a development build,
/// which never updates itself.
const appVersion = String.fromEnvironment('OPENAIR_VERSION');

/// The Google Play build (--dart-define=OPENAIR_STORE=play): Play updates it, so it never looks at GitHub.
const fromPlay = String.fromEnvironment('OPENAIR_STORE') == 'play';

const updatesItself = appVersion != '' && !fromPlay;

/// 1.2.3 -> 1.2.4 only changes the last number: a small fix that installs by itself. Anything
/// bigger asks first.
bool isSmallUpdate(String to, String from) {
  final a = to.split('.'), b = from.split('.');
  return a.length == 3 && b.length == 3 && a[0] == b[0] && a[1] == b[1];
}

/// Which package of a release this copy of OpenAir installs from.
String updateKind() {
  if (Platform.isMacOS) return 'macos';
  if (Platform.isWindows) return 'windows';
  if (Platform.isLinux) return Platform.environment['APPIMAGE'] != null ? 'linux-appimage' : 'linux-tar';
  if (Platform.version.contains('android_arm64')) return 'android-arm64-v8a';
  if (Platform.version.contains('android_x64')) return 'android-x86_64';
  return 'android-universal';
}

String _q(String s) => "'${s.replaceAll("'", r"'\''")}'";

Future<void> _run(String exe, List<String> args) async {
  final r = await Process.run(exe, args);
  if (r.exitCode != 0) throw StateError('$exe: ${'${r.stderr}'.trim()}');
}

/// Once this app has exited, run [then] in a shell. The caller exits right after.
Future<void> _afterExit(String then) => Process.start('/bin/sh', [
  '-c',
  'while kill -0 $pid 2>/dev/null; do sleep 0.2; done; $then',
], mode: ProcessStartMode.detached);

/// Put the downloaded [package] in place of this copy of OpenAir and start the new one, in the
/// tray if [hidden]. The caller must exit straight after.
Future<void> installAndRestart(String kind, File package, {bool hidden = false}) async {
  final args = hidden ? ' --background' : '';
  switch (kind) {
    case 'windows':
      // the installer stops OpenAir and its engine itself, then starts the new one (see openair.iss)
      await Process.start(package.path, [
        '/VERYSILENT',
        '/SUPPRESSMSGBOXES',
        '/NORESTART',
        '/relaunch=${hidden ? 2 : 1}',
      ], mode: ProcessStartMode.detached);

    case 'macos':
      final app = File(Platform.resolvedExecutable).parent.parent.parent.path;
      final staged = '${Directory(app).parent.path}/.OpenAir-update.app';
      final mount = (await Directory.systemTemp.createTemp('openair-dmg')).path;
      await _run('hdiutil', ['attach', '-nobrowse', '-readonly', '-noautoopen', '-mountpoint', mount, package.path]);
      try {
        if (Directory(staged).existsSync()) Directory(staged).deleteSync(recursive: true);
        await _run('ditto', ['$mount/OpenAir.app', staged]);
      } finally {
        await Process.run('hdiutil', ['detach', mount, '-quiet']);
      }
      await _afterExit('rm -rf ${_q(app)} && mv ${_q(staged)} ${_q(app)}; open ${_q(app)} --args$args');

    case 'linux-appimage':
      final target = Platform.environment['APPIMAGE']!;
      final staged = '$target.new';
      package.copySync(staged);
      await _run('chmod', ['755', staged]);
      await _afterExit('mv -f ${_q(staged)} ${_q(target)}; exec ${_q(target)}$args');

    case 'linux-tar':
      final dir = File(Platform.resolvedExecutable).parent.path;
      final staged = '${Directory(dir).parent.path}/.openair-update';
      if (Directory(staged).existsSync()) Directory(staged).deleteSync(recursive: true);
      Directory(staged).createSync(recursive: true);
      await _run('tar', ['-xzf', package.path, '-C', staged]);
      if (!File('$staged/OpenAir/openair').existsSync()) throw StateError('the package has no OpenAir in it');
      final d = _q(dir), old = _q('$dir.old');
      await _afterExit(
        'rm -rf $old && mv $d $old && mv ${_q('$staged/OpenAir')} $d && rm -rf $old ${_q(staged)}; '
        'exec $d/openair$args',
      );

    default:
      throw StateError('$kind updates are installed by hand');
  }
}
