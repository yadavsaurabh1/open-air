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

import 'package:cryptography/cryptography.dart';

import 'log.dart';

/// a newer than b, for versions like 1.0.10
bool isNewer(String a, String b) {
  List<int> parts(String v) => v.split(RegExp(r'[.+-]')).map((p) => int.tryParse(p) ?? 0).toList();
  final x = parts(a), y = parts(b);
  for (var i = 0; i < x.length || i < y.length; i++) {
    final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
    if (d != 0) return d > 0;
  }
  return false;
}

/// Put [from] at [to]. Windows won't overwrite a program that is running, but it lets one be
/// renamed out of the way; [sweepOld] clears those once they have stopped.
void swapIn(String from, String to) {
  final target = File(to), source = File(from);
  if (target.existsSync()) {
    if (target.lengthSync() == source.lengthSync() && _sameBytes(target, source)) return;
    target.renameSync('$to.old-${DateTime.now().microsecondsSinceEpoch}');
  }
  source.copySync(to);
}

bool _sameBytes(File a, File b) {
  final x = a.readAsBytesSync(), y = b.readAsBytesSync();
  for (var i = 0; i < x.length; i++) {
    if (x[i] != y[i]) return false;
  }
  return true;
}

void sweepOld(String dir) {
  try {
    for (final f in Directory(dir).listSync().whereType<File>()) {
      if (!f.path.contains('.old-') && !f.path.endsWith('.new')) continue;
      try {
        f.deleteSync();
      } catch (_) {}
    }
  } catch (_) {}
}

/// Updates come from the GitHub release. Each release carries latest.json, which lists every
/// package with its size and SHA-256, and latest.json.sig, its Ed25519 signature made in CI. Nothing
/// is used unless that signature matches the key below, so a swapped download can't get root.
class Updater {
  static const releases = 'https://github.com/yadavsaurabh1/open-air/releases';
  static const publicKey = 'J0ijGFj4cyJBRWtpXgYXhs8QCIg9uqy77t4nLbtXjfg=';

  final String dataDir;
  final String base; // another place to fetch from, for testing; the signature still has to match
  Updater(this.dataDir, {String? base}) : base = base ?? releases;

  Map<String, dynamic>? latest;

  /// While a game runs, the twice-a-day check waits.
  bool paused = false;
  String state = 'idle'; // idle, downloading, ready, failed
  String note = '';
  int received = 0, total = 0;
  String _readyKind = '', _readyVersion = '';
  File? _ready;
  Timer? _timer;

  Directory get _dir => Directory('$dataDir${Platform.pathSeparator}updates');

  void start() {
    if (_dir.existsSync()) _dir.deleteSync(recursive: true);
    _timer = Timer(const Duration(seconds: 20), () {
      check();
      _timer = Timer.periodic(const Duration(hours: 6), (_) {
        if (!paused) check();
      });
    });
  }

  void stop() => _timer?.cancel();

  Map<String, dynamic> toJson() => {
    'latest': latest?['version'],
    'files': {for (final e in ((latest?['files'] as Map?) ?? {}).entries) e.key: e.value['name']},
    'sizes': {for (final e in ((latest?['files'] as Map?) ?? {}).entries) e.key: e.value['size']},
    'state': state,
    'readyVersion': state == 'ready' ? _readyVersion : null,
    'note': note,
    'received': received,
    'total': total,
  };

  Uri _url(String? version, String name) =>
      Uri.parse(version == null ? '$base/latest/download/$name' : '$base/download/v$version/$name');

  Future<HttpClientResponse> _get(HttpClient http, Uri url) async {
    final req = await http.getUrl(url);
    req.headers.set('user-agent', 'OpenAir');
    final res = await req.close();
    if (res.statusCode != 200) {
      await res.drain<void>();
      throw StateError('${url.pathSegments.last}: HTTP ${res.statusCode}');
    }
    return res;
  }

  Future<List<int>> _small(Uri url, int max) async {
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final out = <int>[];
      await for (final c in (await _get(http, url)).timeout(const Duration(seconds: 30))) {
        out.addAll(c);
        if (out.length > max) throw StateError('${url.pathSegments.last} is too big');
      }
      return out;
    } finally {
      http.close(force: true);
    }
  }

  /// The signed list of a release; the newest one when [version] is null.
  Future<Map<String, dynamic>> manifest([String? version]) async {
    final body = await _small(_url(version, 'latest.json'), 1 << 16);
    final sig = await _small(_url(version, 'latest.json.sig'), 1024);
    final key = SimplePublicKey(base64.decode(publicKey), type: KeyPairType.ed25519);
    if (sig.length != 64 || !await Ed25519().verify(body, signature: Signature(sig, publicKey: key))) {
      throw StateError('the update list is not signed by OpenAir');
    }
    final m = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
    if (version != null && m['version'] != version) throw StateError('asked for $version, got ${m['version']}');
    return m;
  }

  Future<void> check() async {
    try {
      latest = await manifest();
      if (state == 'failed') state = 'idle';
      // a package fetched for a release that has since been replaced is no use any more
      if (state == 'ready' && _readyVersion != latest!['version']) _drop();
      note = '';
    } catch (e) {
      note = 'Could not check for updates: ${e is StateError ? e.message : e}';
      Log.add('update', note);
    }
  }

  /// Download [kind] of the newest release in the background; the app then fetches it with [ready].
  Future<void> fetch(String kind) async {
    if (state == 'downloading') return;
    state = 'downloading';
    note = '';
    try {
      // ask again first: the list from the last check may be hours old, and installing an older
      // release only to find the next one straight after downloads both
      Map<String, dynamic> m;
      try {
        m = await manifest();
        latest = m;
      } catch (_) {
        m = latest ?? (throw StateError('could not reach the update list'));
      }
      if (_ready != null && _readyVersion != m['version']) _drop();
      _ready = await download(kind, m);
      _readyKind = kind;
      _readyVersion = '${m['version']}';
      state = 'ready';
    } catch (e) {
      state = 'failed';
      note = e is StateError ? e.message : '$e';
      Log.add('update', 'download failed: $note');
    }
  }

  void _drop() {
    try {
      _ready?.deleteSync();
    } catch (_) {}
    _ready = null;
    if (state == 'ready') state = 'idle';
  }

  File ready(String kind) {
    final f = _ready;
    if (state != 'ready' || kind != _readyKind || f == null) throw StateError('no update is downloaded');
    return f;
  }

  /// One package of the release [m], checked against the size and hash in the signed list.
  Future<File> download(String kind, Map<String, dynamic> m) async {
    final f = (m['files'] as Map?)?[kind] as Map?;
    if (f == null) throw StateError('OpenAir ${m['version']} has no $kind package');
    final name = f['name'] as String, size = f['size'] as int, sha = f['sha256'] as String;
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9._+-]*$').hasMatch(name)) throw StateError('bad file name $name');
    _dir.createSync(recursive: true);
    final out = File('${_dir.path}${Platform.pathSeparator}$name');
    if (out.existsSync() && out.lengthSync() == size && await _sha256(out) == sha) return out;

    final part = File('${out.path}.part');
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    received = 0;
    total = size;
    try {
      final sink = part.openWrite();
      try {
        await for (final c in (await _get(
          http,
          _url(m['version'] as String, name),
        )).timeout(const Duration(seconds: 60))) {
          received += c.length;
          if (received > size) throw StateError('$name is bigger than the list says');
          sink.add(c);
        }
      } finally {
        await sink.close();
      }
    } finally {
      http.close(force: true);
    }
    if (received != size || await _sha256(part) != sha) {
      part.deleteSync();
      throw StateError('$name did not match the signed list');
    }
    part.renameSync(out.path);
    return out;
  }

  static Future<String> _sha256(File f) async {
    final sink = Sha256().newHashSink();
    await for (final c in f.openRead()) {
      sink.add(c);
    }
    sink.close();
    return (await sink.hash()).bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  /// The macOS and Linux service: swap the engine and its helpers in [binDir] for those of release
  /// [version], taken out of the app's own package. That is usually downloaded already, because the
  /// app updated itself from it a moment ago. Whoever runs the service (launchd, systemd or another init) starts the
  /// new engine once this one exits.
  Future<void> installEngine(String version, String binDir) async {
    final m = await manifest(version);
    final files = m['files'] as Map? ?? const {};
    bool here(String kind) => files[kind] != null && File('${_dir.path}/${files[kind]['name']}').existsSync();
    final kind = Platform.isMacOS ? 'macos' : (here('linux-appimage') ? 'linux-appimage' : 'linux-tar');
    final pack = await download(kind, m);
    final work = Directory('${_dir.path}/engine-$version');
    if (work.existsSync()) work.deleteSync(recursive: true);
    work.createSync(recursive: true);
    try {
      final from = await _unpackBin(kind, pack, work.path);
      final exe = '$from/openair-engine';
      if (!File(exe).existsSync()) throw StateError('the $kind package has no engine');
      await Process.run('chmod', ['755', exe]);
      final v = await Process.run(exe, ['version']);
      if ('${v.stdout}'.trim() != m['engine']) throw StateError('the new engine did not run');
      for (final f in Directory(from).listSync().whereType<File>()) {
        final name = f.uri.pathSegments.last;
        final tmp = '$binDir/.$name.new';
        f.copySync(tmp);
        await Process.run('chmod', ['755', tmp]);
        File(tmp).renameSync('$binDir/$name');
      }
    } finally {
      work.deleteSync(recursive: true);
      if (pack.existsSync()) pack.deleteSync();
    }
    Log.add('update', 'engine replaced with ${m['engine']} from OpenAir $version; restarting');
  }

  /// The Windows service: take the engine and its helpers from the updated app's folder [from].
  /// That folder is the user's, so every file has to match the hash in the release's signed list
  /// before it goes into [binDir]. An older engine than [current] is refused.
  Future<void> installEngineFrom(String version, String from, String binDir, String current) async {
    final m = await manifest(version);
    if (isNewer(current, '${m['engine']}')) throw StateError('OpenAir $version has an older engine');
    final files = (m['engineFiles'] as Map?)?['windows'] as Map?;
    if (files == null || files.isEmpty) throw StateError('OpenAir $version lists no Windows engine files');
    final staged = <String, String>{};
    try {
      for (final MapEntry(key: name as String, value: sha) in files.entries) {
        if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$').hasMatch(name)) throw StateError('bad file name $name');
        // hash our own copy: the original could be swapped between the check and the copy
        final temp = File('$from\\$name').copySync('$binDir\\.$name.new');
        staged[name] = temp.path;
        if (await _sha256(temp) != sha) throw StateError('$name is not the one OpenAir $version shipped');
      }
      for (final e in staged.entries) {
        swapIn(e.value, '$binDir\\${e.key}');
      }
    } finally {
      for (final temp in staged.values) {
        try {
          File(temp).deleteSync();
        } catch (_) {}
      }
    }
    Log.add('update', 'engine replaced with ${m['engine']} from OpenAir $version; restarting');
  }

  /// The package's bin folder, copied or unpacked under [work].
  static Future<String> _unpackBin(String kind, File pack, String work) async {
    Future<void> must(String exe, List<String> args, {String? cwd}) async {
      final r = await Process.run(exe, args, workingDirectory: cwd);
      if (r.exitCode != 0) throw StateError('could not unpack $kind: $exe ${'${r.stderr}'.trim()}');
    }

    switch (kind) {
      case 'macos':
        final mount = '$work/dmg';
        Directory(mount).createSync();
        await must('hdiutil', ['attach', '-nobrowse', '-readonly', '-noautoopen', '-mountpoint', mount, pack.path]);
        try {
          await must('ditto', ['$mount/OpenAir.app/Contents/Resources/bin', '$work/bin']);
        } finally {
          await Process.run('hdiutil', ['detach', mount, '-quiet']);
        }
        return '$work/bin';
      case 'linux-appimage':
        // its own runtime unpacks it, without FUSE; it was checked against the signed list already
        await Process.run('chmod', ['755', pack.path]);
        await must(pack.path, ['--appimage-extract', 'bin/*'], cwd: work);
        return '$work/squashfs-root/bin';
      default:
        await must('tar', ['-xzf', pack.path, '-C', work, 'OpenAir/bin']);
        return '$work/OpenAir/bin';
    }
  }
}
