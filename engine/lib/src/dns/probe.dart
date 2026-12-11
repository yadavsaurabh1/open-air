import 'dart:async';
import 'dart:io';

/// Outcome of a TLS handshake attempt: ok, alert (the server answered but refused), reset (a
/// filter cut the connection), timeout, refused, error.
Future<String> handshake(
  String ip,
  String sni, {
  int port = 443,
  bool verify = false,
  Duration timeout = const Duration(seconds: 2),
  Socket? via,
}) async {
  Socket? raw;
  try {
    raw = via ?? await Socket.connect(ip, port, timeout: timeout);
    final s = await SecureSocket.secure(raw, host: sni, onBadCertificate: verify ? null : (_) => true).timeout(timeout);
    s.destroy();
    return 'ok';
  } catch (e) {
    raw?.destroy();
    return classify(e);
  }
}

String classify(Object e) {
  final s = e.toString().toLowerCase();
  if (s.contains('reset') || s.contains('errno = 54') || s.contains('errno = 104') || s.contains('errno = 10054')) {
    return 'reset';
  }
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

bool onCloudflare(String ip) => cloudflareNets.any((n) => inNet(ip, n));
