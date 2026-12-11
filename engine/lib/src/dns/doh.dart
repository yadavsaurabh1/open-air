import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

/// DNS over HTTPS. Resolvers are addressed by IP, so no lookup is needed to reach them.
class Doh {
  static const known = {
    'cloudflare': ['https://1.1.1.1/dns-query', 'https://1.0.0.1/dns-query'],
    'google': ['https://8.8.8.8/dns-query', 'https://8.8.4.4/dns-query'],
    'quad9': ['https://9.9.9.9:5053/dns-query'],
  };

  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 5)
    ..idleTimeout = const Duration(seconds: 60)
    ..maxConnectionsPerHost = 8;

  List<String> urls;
  Doh(this.urls);

  static List<String> urlsFor(List<String> names, String custom) => [
    for (final n in names)
      if (n == 'custom' && custom.trim().isNotEmpty) custom.trim() else ...?known[n],
  ];

  /// The answer to [query], with the query's own ID, and the resolver that gave it.
  Future<(Uint8List, String)> resolve(Uint8List query, {List<String>? using}) async {
    Object? last;
    for (final url in using ?? urls) {
      try {
        final req = await _http.postUrl(Uri.parse(url)).timeout(const Duration(seconds: 5));
        req.headers.set('content-type', 'application/dns-message');
        req.headers.set('accept', 'application/dns-message');
        req.add(query);
        final res = await req.close().timeout(const Duration(seconds: 5));
        final body = BytesBuilder();
        await for (final chunk in res.timeout(const Duration(seconds: 5))) {
          body.add(chunk);
        }
        final a = body.toBytes();
        if (res.statusCode == 200 && a.length >= 12) {
          a[0] = query[0];
          a[1] = query[1];
          return (a, url);
        }
        last = 'HTTP ${res.statusCode} from $url';
      } catch (e) {
        last = e;
      }
    }
    throw StateError('no resolver answered: $last');
  }

  void close() => _http.close(force: true);
}
