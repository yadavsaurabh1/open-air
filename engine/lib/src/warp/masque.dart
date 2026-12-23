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

import 'dart:convert';
import 'dart:io';

/// A WARP device enrolled for MASQUE, as usque keeps it in its config file.
class MasqueAccount {
  final String path;
  final String id;
  final String v4;
  final String endpointV4;
  final String endpointH2V4;

  MasqueAccount._(this.path, this.id, this.v4, this.endpointV4, this.endpointH2V4);

  static MasqueAccount? load(String path) {
    try {
      final j = jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
      if ((j['private_key'] ?? '') == '' || (j['endpoint_v4'] ?? '') == '') return null;
      return MasqueAccount._(
        path,
        j['id'] ?? '',
        j['ipv4'] ?? '',
        j['endpoint_v4'],
        (j['endpoint_h2_v4'] ?? '') == '' ? '162.159.198.2' : j['endpoint_h2_v4'],
      );
    } catch (_) {
      return null;
    }
  }

  /// The addresses usque itself talks to; on a TUN they have to go around the tunnel.
  List<String> get endpoints => {endpointV4, endpointH2V4}.map((ip) => '$ip/32').toList();

  Map<String, dynamic> publicJson() => {'id': id.length > 8 ? id.substring(0, 8) : id, 'v4': v4};

  /// usque registers the device and writes the file. Go's HTTP client follows HTTPS_PROXY, so a
  /// SOCKS port works around a filter that blocks the API by name.
  static Future<MasqueAccount> register(String usque, String path, {int? viaSocks}) async {
    final temp = '$path.new';
    final old = File(temp);
    if (old.existsSync()) old.deleteSync();
    final p = await Process.start(
      usque,
      ['register', '-a', '-c', temp],
      environment: {if (viaSocks != null) 'HTTPS_PROXY': 'socks5://127.0.0.1:$viaSocks'},
    );
    final out = StringBuffer();
    final reading = [
      for (final s in [p.stdout, p.stderr]) s.transform(const Utf8Decoder(allowMalformed: true)).forEach(out.write),
    ];
    final code = await p.exitCode.timeout(
      const Duration(seconds: 40),
      onTimeout: () {
        p.kill();
        throw StateError('usque did not finish registering within 40 seconds');
      },
    );
    await Future.wait(reading).catchError((_) => const <void>[]);
    if (code != 0 || !File(temp).existsSync()) {
      final lines = out.toString().trim().split('\n').where((l) => l.trim().isNotEmpty);
      throw StateError(lines.isEmpty ? 'usque exited with code $code' : _clean(lines.last));
    }
    File(temp).renameSync(path);
    if (!Platform.isWindows) Process.runSync('chmod', ['600', path]);
    return load(path) ?? (throw StateError('usque wrote an unreadable config'));
  }

  static String _clean(String line) => line.replaceFirst(RegExp(r'^\d{4}/\d\d/\d\d \d\d:\d\d:\d\d '), '');

  /// `usque socks` on [port], over HTTP/2 instead of HTTP/3 when [h2].
  List<String> socksArgs(int port, {bool h2 = false}) => [
    'socks',
    '-c',
    path,
    '-b',
    '127.0.0.1',
    '-p',
    '$port',
    '-d',
    '1.1.1.1',
    '-d',
    '1.0.0.1',
    '-r',
    '3s',
    if (h2) '--http2',
  ];
}
