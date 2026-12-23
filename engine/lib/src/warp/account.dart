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

import 'package:cryptography/cryptography.dart';

import '../log.dart';
import '../settings.dart';
import '../socks.dart';

/// A WARP device registration: our WireGuard key, Cloudflare's peer key, our tunnel addresses.
class WarpAccount {
  final String privateKey, peerPublicKey, v4, v6;
  final String id, token, created;
  WarpAccount({
    required this.privateKey,
    required this.peerPublicKey,
    required this.v4,
    required this.v6,
    this.id = '',
    this.token = '',
    this.created = '',
  });

  static const defaultPeer = 'bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=';

  Map<String, dynamic> toJson() => {
    'privateKey': privateKey,
    'peerPublicKey': peerPublicKey,
    'v4': v4,
    'v6': v6,
    'id': id,
    'token': token,
    'created': created,
  };

  /// What the app may show: never the keys or the token.
  Map<String, dynamic> publicJson() => {'id': id, 'v4': v4, 'v6': v6, 'created': created};

  factory WarpAccount.fromJson(Map<String, dynamic> j) => WarpAccount(
    privateKey: j['privateKey'],
    peerPublicKey: j['peerPublicKey'] ?? defaultPeer,
    v4: j['v4'],
    v6: j['v6'] ?? '',
    id: j['id'] ?? '',
    token: j['token'] ?? '',
    created: j['created'] ?? '',
  );

  static WarpAccount? load(String path) {
    final f = File(path);
    if (!f.existsSync()) return null;
    try {
      return WarpAccount.fromJson(jsonDecode(f.readAsStringSync()));
    } catch (_) {
      return null;
    }
  }

  void save(String path) {
    writeWhole(path, jsonEncode(toJson()));
    if (!Platform.isWindows) Process.runSync('chmod', ['600', path]);
  }

  static bool _isKey(String k) {
    try {
      return base64.decode(k).length == 32;
    } catch (_) {
      return false;
    }
  }

  /// From a WireGuard .conf (wgcf-profile.conf, or one exported from another WARP client).
  static WarpAccount fromConf(String text) {
    String? get(String key) {
      final m = RegExp('^\\s*$key\\s*=\\s*(.+)\$', multiLine: true, caseSensitive: false).firstMatch(text);
      return m?.group(1)?.trim();
    }

    final key = get('PrivateKey');
    final addr = get('Address');
    if (key == null || addr == null) throw const FormatException('No PrivateKey or Address in that config');
    for (final (name, k) in [('PrivateKey', key), ('PublicKey', get('PublicKey'))]) {
      if (k != null && !_isKey(k)) throw FormatException('The $name in that config is not a WireGuard key');
    }
    final addrs = addr.split(',').map((a) => a.trim().split('/').first).toList();
    return WarpAccount(
      privateKey: key,
      peerPublicKey: get('PublicKey') ?? defaultPeer,
      v4: addrs.firstWhere((a) => a.contains('.'), orElse: () => '172.16.0.2'),
      v6: addrs.firstWhere((a) => a.contains(':'), orElse: () => ''),
      created: DateTime.now().toIso8601String(),
    );
  }

  /// Register a new device with Cloudflare, the way the official client does. The API host is
  /// blocked by name on some networks, so this can go through the split proxy ([viaSocks]).
  static Future<WarpAccount> register({int? viaSocks}) async {
    final pair = await X25519().newKeyPair();
    final priv = base64.encode(await pair.extractPrivateKeyBytes());
    final pub = base64.encode((await pair.extractPublicKey()).bytes);
    final body = jsonEncode({
      'key': pub,
      'install_id': '',
      'fcm_token': '',
      'tos': DateTime.now().toUtc().toIso8601String(),
      'model': 'PC',
      'serial_number': '',
      'locale': 'en_US',
    });
    const host = 'api.cloudflareclient.com';
    final conn = await Conn.open(host, 443, socksPort: viaSocks, tlsSni: host, verify: true);
    try {
      conn.write(
        utf8.encode(
          'POST /v0a2158/reg HTTP/1.1\r\n'
          'Host: $host\r\n'
          'User-Agent: okhttp/3.12.1\r\n'
          'CF-Client-Version: a-6.10-2158\r\n'
          'Content-Type: application/json; charset=UTF-8\r\n'
          'Content-Length: ${utf8.encode(body).length}\r\n'
          'Connection: close\r\n\r\n$body',
        ),
      );
      final (status, _, resBody) = await conn.readHttp(const Duration(seconds: 15));
      if (status != 200) {
        throw HttpException('registration failed: HTTP $status ${utf8.decode(resBody, allowMalformed: true)}');
      }
      final j = jsonDecode(utf8.decode(resBody));
      final cfg = j['config'];
      final acct = WarpAccount(
        privateKey: priv,
        peerPublicKey: cfg['peers'][0]['public_key'],
        v4: cfg['interface']['addresses']['v4'],
        v6: cfg['interface']['addresses']['v6'] ?? '',
        id: j['id'] ?? '',
        token: j['token'] ?? '',
        created: DateTime.now().toIso8601String(),
      );
      Log.add('warp', 'registered a new WARP device ${acct.id}');
      return acct;
    } finally {
      conn.close();
    }
  }
}
