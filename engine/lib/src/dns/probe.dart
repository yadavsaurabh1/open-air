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
import 'dart:io';

/// When set, test connections leave from this local address. Windows needs it while a TUN has the
/// default route: through the TUN a filter's reset arrives as an ordinary close.
InternetAddress? directSource;

// the mark openair-divert puts on its own packets and leaves alone (divert/linux.c)
const _divertMark = 0x20000000;

/// Linux, engine running as root: keep openair-divert out of this connection, so a test sees what the
/// network does rather than what divert's disguise gets past. Divert gets most handshakes to an
/// address-blocked range through and the filter cuts them later, which a handshake can't tell.
void _pastDivert(Socket s) {
  if (!Platform.isLinux) return;
  try {
    s.setRawOption(RawSocketOption.fromInt(1, 36, _divertMark)); // SOL_SOCKET, SO_MARK
  } catch (_) {}
}

/// Outcome of a TLS handshake attempt: ok, alert (the server answered but refused), reset (a
/// filter cut the connection), timeout, refused, error. [plain]: not through openair-divert.
Future<String> handshake(
  String ip,
  String sni, {
  int port = 443,
  bool verify = false,
  bool plain = false,
  Duration timeout = const Duration(seconds: 2),
  Socket? via,
}) async {
  Socket? raw;
  try {
    raw = via ?? await Socket.connect(ip, port, sourceAddress: directSource, timeout: timeout);
    if (plain) _pastDivert(raw);
    final s = await SecureSocket.secure(raw, host: sni, onBadCertificate: verify ? null : (_) => true).timeout(timeout);
    s.destroy();
    return 'ok';
  } catch (e) {
    raw?.destroy();
    return classify(e);
  }
}

/// A handshake and then a HEAD request: ok once the server answers anything. Some filters let the
/// handshake through (or are tricked past it by openair-divert) and cut the connection afterwards,
/// which a handshake alone can't tell: that reads as reset or stalled.
Future<String> request(String ip, String host, {Duration timeout = const Duration(seconds: 3)}) async {
  Socket? raw;
  SecureSocket? s;
  try {
    raw = await Socket.connect(ip, 443, sourceAddress: directSource, timeout: timeout);
    s = await SecureSocket.secure(raw, host: host, onBadCertificate: (_) => true).timeout(timeout);
    s.write('HEAD / HTTP/1.1\r\nHost: $host\r\nUser-Agent: Mozilla/5.0\r\nConnection: close\r\n\r\n');
    await s.first.timeout(timeout);
    return 'ok';
  } on TimeoutException {
    return s == null ? 'timeout' : 'stalled';
  } on StateError {
    return 'reset'; // closed without a word
  } catch (e) {
    return classify(e);
  } finally {
    s?.destroy();
    raw?.destroy();
  }
}

String classify(Object e) {
  final s = e.toString().toLowerCase();
  if (s.contains('reset') || s.contains('errno = 54') || s.contains('errno = 104') || s.contains('errno = 10054')) {
    return 'reset';
  }
  // how Windows reports a reset in mid-handshake; a server that refuses sends a TLS alert instead
  if (s.contains('terminated during handshake')) return 'reset';
  if (e is TimeoutException || s.contains('timed out')) return 'timeout';
  if (s.contains('refused')) return 'refused';
  if (e is HandshakeException || e is TlsException) return 'alert';
  return 'error';
}

// ---------------------------------------------------------------- Cloudflare

const cloudflareNets = [
  '173.245.48.0/20',
  '103.21.244.0/22',
  '103.22.200.0/22',
  '103.31.4.0/22',
  '141.101.64.0/18',
  '108.162.192.0/18',
  '190.93.240.0/20',
  '188.114.96.0/20',
  '197.234.240.0/22',
  '198.41.128.0/17',
  '162.158.0.0/15',
  '104.16.0.0/13',
  '104.24.0.0/14',
  '172.64.0.0/13',
  '131.0.72.0/22',
];

/// Cloudflare edges that got through on a filtered network. Cloudflare serves every site from every edge.
const cloudflareClean = [
  '104.18.32.1',
  '172.66.0.227',
  '104.16.106.144',
  '172.64.150.1',
  '188.114.96.1',
  '172.66.40.1',
];

int _ipInt(String ip) => ip.split('.').map(int.parse).fold(0, (a, b) => (a << 8) | b);

bool inNet(String ip, String cidr) {
  final parts = cidr.split('/');
  final bits = int.parse(parts[1]);
  final mask = bits == 0 ? 0 : (0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF;
  return (_ipInt(ip) & mask) == (_ipInt(parts[0]) & mask);
}

/// Cloudflare addresses that are not web edges, so no other edge can stand in for them: Spectrum
/// (one customer's own service and ports, such as Riot chat on 5223), WARP and the time service.
const cloudflareOwnService = ['172.65.0.0/16', '162.159.192.0/22', '162.159.200.0/24'];

bool ownService(String ip) => cloudflareOwnService.any((n) => inNet(ip, n));

bool onCloudflare(String ip) => cloudflareNets.any((n) => inNet(ip, n)) && !ownService(ip);
