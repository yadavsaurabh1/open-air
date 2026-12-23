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
import 'dart:math';

import 'package:cryptography/cryptography.dart';

// QUIC v1 client Initials (RFC 9000/9001) carrying a real TLS 1.3 ClientHello for sni, so DPI that
// decrypts Initials sees an ordinary h3 connection start.

final _rnd = Random.secure();
final _salt = [
  for (var i = 0; i < 40; i += 2) int.parse('38762cf7f55934b34d179ae6a4c80cadccbb7f0a'.substring(i, i + 2), radix: 16),
];

Future<List<int>> _hmac(List<int> key, List<int> data) async =>
    (await Hmac.sha256().calculateMac(data, secretKey: SecretKey(key))).bytes;

Future<List<int>> _expandLabel(List<int> secret, String label, int length) async {
  final l = utf8.encode('tls13 $label');
  final info = [length >> 8, length & 255, l.length, ...l, 0];
  return (await _hmac(secret, [...info, 1])).sublist(0, length);
}

/// (key, iv, hp) of the client's Initial packets for this destination connection id.
Future<(List<int>, List<int>, List<int>)> quicClientKeys(List<int> dcid) async {
  final initial = await _hmac(_salt, dcid);
  final client = await _expandLabel(initial, 'client in', 32);
  return (
    await _expandLabel(client, 'quic key', 16),
    await _expandLabel(client, 'quic iv', 12),
    await _expandLabel(client, 'quic hp', 16),
  );
}

List<int> _varint(int v) {
  if (v < 64) return [v];
  if (v < 16384) return [0x40 | v >> 8, v & 255];
  return [0x80 | v >> 24 & 0x3f, v >> 16 & 255, v >> 8 & 255, v & 255];
}

List<int> _u16(int v) => [v >> 8 & 255, v & 255];
List<int> _vec16(List<int> b) => [..._u16(b.length), ...b];
List<int> _ext(int type, List<int> body) => [..._u16(type), ..._vec16(body)];

List<int> _bytes(int n) => List.generate(n, (_) => _rnd.nextInt(256));

Future<List<int>> clientHello(String sni, List<int> scid) async {
  final name = utf8.encode(sni);
  final share = await (await X25519().newKeyPair()).extractPublicKey();
  List<int> param(int id, List<int> v) => [..._varint(id), ..._varint(v.length), ...v];
  final transport = [
    ...param(0x01, _varint(30000)),
    ...param(0x03, _varint(1472)),
    ...param(0x04, _varint(15728640)),
    ...param(0x05, _varint(6291456)),
    ...param(0x06, _varint(6291456)),
    ...param(0x07, _varint(6291456)),
    ...param(0x08, _varint(100)),
    ...param(0x09, _varint(103)),
    ...param(0x0f, scid),
  ];
  final extensions = [
    ..._ext(0x0000, _vec16([0, ..._vec16(name)])),
    ..._ext(0x000a, _vec16([0x00, 0x1d, 0x00, 0x17, 0x00, 0x18])),
    ..._ext(0x000d, _vec16([4, 3, 8, 4, 4, 1, 5, 3, 8, 5, 5, 1, 8, 6, 6, 1])),
    ..._ext(0x0010, _vec16([2, ...utf8.encode('h3')])),
    ..._ext(0x002b, [2, 3, 4]),
    ..._ext(0x002d, [1, 1]),
    ..._ext(0x0033, _vec16([0x00, 0x1d, ..._vec16(share.bytes)])),
    ..._ext(0x0039, transport),
  ];
  final body = [
    3,
    3,
    ..._bytes(32),
    0,
    ..._vec16([0x13, 0x01, 0x13, 0x02, 0x13, 0x03]),
    1,
    0,
    ..._vec16(extensions),
  ];
  return [1, body.length >> 16 & 255, body.length >> 8 & 255, body.length & 255, ...body];
}

Future<List<List<int>>> quicInitials(String sni, int count) async {
  if (count <= 0) return [];
  final dcid = _bytes(8), scid = _bytes(8);
  final (key, iv, hp) = await quicClientKeys(dcid);
  final hello = await clientHello(sni, scid);
  final out = <List<int>>[];
  for (var pn = 0; pn < count; pn++) {
    final frames = pn == 0 ? [6, 0, ..._varint(hello.length), ...hello] : [1];
    final payload = [...frames, ...List.filled(max(0, 1200 - 30 - 16 - frames.length), 0)];
    final pnBytes = [pn >> 24 & 255, pn >> 16 & 255, pn >> 8 & 255, pn & 255];
    final len = 4 + payload.length + 16;
    final header = [0xc3, 0, 0, 0, 1, 8, ...dcid, 8, ...scid, 0, 0x40 | len >> 8, len & 255, ...pnBytes];
    final nonce = List.of(iv);
    for (var i = 0; i < 4; i++) {
      nonce[8 + i] ^= pnBytes[i];
    }
    final box = await AesGcm.with128bits().encrypt(payload, secretKey: SecretKey(key), nonce: nonce, aad: header);
    final sealed = [...box.cipherText, ...box.mac.bytes];
    final mask = (await AesCbc.with128bits(
      macAlgorithm: MacAlgorithm.empty,
    ).encrypt(sealed.sublist(0, 16), secretKey: SecretKey(hp), nonce: List.filled(16, 0))).cipherText;
    final pnAt = header.length - 4;
    header[0] ^= mask[0] & 0x0f;
    for (var i = 0; i < 4; i++) {
      header[pnAt + i] ^= mask[1 + i];
    }
    out.add([...header, ...sealed]);
  }
  return out;
}
