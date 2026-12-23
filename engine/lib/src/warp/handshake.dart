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
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'account.dart';
import 'noise.dart';

final _blake = Blake2s();
final _x25519 = X25519();
final _aead = Chacha20.poly1305Aead();

Future<List<int>> _hash(List<int> a, [List<int> b = const []]) async => (await _blake.hash([...a, ...b])).bytes;

Future<List<int>> _hmac(List<int> key, List<int> data) async {
  final k = List<int>.filled(64, 0)..setAll(0, key.length > 64 ? await _hash(key) : key);
  final inner = await _hash([for (final x in k) x ^ 0x36], data);
  return _hash([for (final x in k) x ^ 0x5c], inner);
}

Future<(List<int>, List<int>)> _kdf2(List<int> chain, List<int> input) async {
  final t0 = await _hmac(chain, input);
  final t1 = await _hmac(t0, [1]);
  return (t1, await _hmac(t0, [...t1, 2]));
}

/// Sends a WireGuard handshake initiation with the account's keys and waits for Cloudflare's
/// answer, the way Hiddify's scanner checks an address before using it.
class WgProbe {
  final WarpAccount account;
  late final List<int> _peer, _ourPublic, _staticShared, _mac1Key, _h0, _c0;
  final _rnd = Random.secure();

  WgProbe(this.account);

  Future<void> init() async {
    _peer = base64.decode(account.peerPublicKey);
    final ours = await _x25519.newKeyPairFromSeed(base64.decode(account.privateKey));
    _ourPublic = (await ours.extractPublicKey()).bytes;
    _staticShared = await (await _x25519.sharedSecretKey(
      keyPair: ours,
      remotePublicKey: SimplePublicKey(_peer, type: KeyPairType.x25519),
    )).extractBytes();
    _mac1Key = await _hash(utf8.encode('mac1----'), _peer);
    _c0 = await _hash(utf8.encode('Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s'));
    _h0 = await _hash(await _hash(_c0, utf8.encode('WireGuard v1 zx2c4 Jason@zx2c4.com')), _peer);
  }

  Future<List<int>> initiation(int sender) async {
    final eph = await _x25519.newKeyPair();
    final ePub = (await eph.extractPublicKey()).bytes;
    var c = (await _kdf2(_c0, ePub)).$1;
    var h = await _hash(_h0, ePub);
    final es = await (await _x25519.sharedSecretKey(
      keyPair: eph,
      remotePublicKey: SimplePublicKey(_peer, type: KeyPairType.x25519),
    )).extractBytes();
    var (c1, k) = await _kdf2(c, es);
    final stat = await _seal(k, _ourPublic, h);
    h = await _hash(h, stat);
    (c, k) = await _kdf2(c1, _staticShared);
    final now = DateTime.now().toUtc();
    final ts = ByteData(12)
      ..setUint64(0, 0x400000000000000a + now.millisecondsSinceEpoch ~/ 1000)
      ..setUint32(8, now.microsecond * 1000 + now.millisecond * 1000000);
    final time = await _seal(k, ts.buffer.asUint8List(), h);
    final msg = [
      1,
      0,
      0,
      0,
      sender & 255,
      sender >> 8 & 255,
      sender >> 16 & 255,
      sender >> 24 & 255,
      ...ePub,
      ...stat,
      ...time,
    ];
    final mac1 = await Blake2s(hashLengthInBytes: 16).calculateMac(msg, secretKey: SecretKey(_mac1Key));
    return [...msg, ...mac1.bytes, ...List.filled(16, 0)];
  }

  Future<List<int>> _seal(List<int> key, List<int> plain, List<int> aad) async {
    final box = await _aead.encrypt(plain, secretKey: SecretKey(key), nonce: List.filled(12, 0), aad: aad);
    return [...box.cipherText, ...box.mac.bytes];
  }

  /// Round trip in ms, or null when nothing answered.
  Future<int?> probe(String ip, int port, Noise noise, {Duration timeout = const Duration(milliseconds: 1500)}) async {
    RawDatagramSocket? s;
    try {
      final addr = InternetAddress(ip);
      s = await RawDatagramSocket.bind(
        addr.type == InternetAddressType.IPv6 ? InternetAddress.anyIPv6 : InternetAddress.anyIPv4,
        0,
      );
      final sender = _rnd.nextInt(1 << 32);
      final packet = await initiation(sender);
      final done = Completer<int?>();
      late Stopwatch sw;
      s.listen(
        (ev) {
          if (ev != RawSocketEvent.read) return;
          final d = s!.receive();
          if (d == null || d.data.length != 92 || d.data[0] != 2) return;
          final r = d.data;
          final to = r[8] | r[9] << 8 | r[10] << 16 | r[11] << 24;
          if (to == sender && !done.isCompleted) done.complete(sw.elapsedMilliseconds);
        },
        onError: (_) {
          if (!done.isCompleted) done.complete(null);
        },
      );
      for (final (data, delay) in await noise.build()) {
        s.send(data, addr, port);
        if (delay > 0) await Future.delayed(Duration(milliseconds: delay));
      }
      sw = Stopwatch()..start();
      s.send(packet, addr, port);
      return await done.future.timeout(timeout, onTimeout: () => null);
    } catch (_) {
      return null;
    } finally {
      s?.close();
    }
  }
}
