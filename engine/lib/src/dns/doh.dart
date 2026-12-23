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
import 'dart:typed_data';

/// DNS over HTTPS. Resolvers are addressed by IP, so no lookup is needed to reach them.
class Doh {
  static const known = {
    'cloudflare': ['https://1.1.1.1/dns-query', 'https://1.0.0.1/dns-query'],
    'google': ['https://8.8.8.8/dns-query', 'https://8.8.4.4/dns-query'],
    'quad9': ['https://9.9.9.9:5053/dns-query'],
  };

  HttpClient _http = _client();
  DateTime _fresh = DateTime.now();

  static HttpClient _client() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 5)
    ..idleTimeout = const Duration(seconds: 60)
    ..maxConnectionsPerHost = 8;

  /// Drop every open connection to the resolvers. After a network drop they can be dead without
  /// saying so, and each query that reuses one waits out its timeout.
  void reset() {
    _http.close(force: true);
    _http = _client();
    _fresh = DateTime.now();
  }

  List<String> urls;
  Doh(this.urls);

  static List<String> urlsFor(List<String> names, String custom) {
    final urls = [
      for (final n in names)
        if (n == 'custom' && custom.trim().isNotEmpty) custom.trim() else ...?known[n],
    ];
    return urls.isEmpty ? known['cloudflare']! : urls;
  }

  /// A resolver that has to look a name up from scratch can take a second; another provider often
  /// has it cached. So when the first is slow, ask the next provider too and take whichever answers.
  static const hedgeAfter = Duration(milliseconds: 250);

  /// The answer to [query], with the query's own ID, and the resolver that gave it.
  Future<(Uint8List, String)> resolve(Uint8List query, {List<String>? using}) {
    final list = using ?? urls;
    if (using != null || list.length < 2) return _inOrder(query, list);
    final first = list.first;
    final second = list.firstWhere((u) => _provider(u) != _provider(first), orElse: () => list[1]);
    final rest = list.where((u) => u != first && u != second).toList();
    final done = Completer<(Uint8List, String)>();
    var asked = 1, failed = 0;
    void ask(String url) {
      _ask(query, url).then((a) {
        if (!done.isCompleted) done.complete(a);
      }, onError: (Object e) {
        failed++;
        if (asked == 1) {
          asked = 2;
          ask(second);
        } else if (failed == 2 && !done.isCompleted) {
          done.complete(_inOrder(query, rest, e));
        }
      });
    }

    final timer = Timer(hedgeAfter, () {
      if (asked == 1 && !done.isCompleted) {
        asked = 2;
        ask(second);
      }
    });
    ask(first);
    return done.future.whenComplete(timer.cancel);
  }

  static String _provider(String url) =>
      known.entries.firstWhere((e) => e.value.contains(url), orElse: () => MapEntry(url, const [])).key;

  Future<(Uint8List, String)> _inOrder(Uint8List query, List<String> list, [Object? last]) async {
    for (final url in list) {
      try {
        return await _ask(query, url);
      } catch (e) {
        last = e;
      }
    }
    throw StateError('no resolver answered: $last');
  }

  Future<(Uint8List, String)> _ask(Uint8List query, String url) async {
    final asked = DateTime.now();
    try {
      return await _send(query, url);
    } on TimeoutException {
      if (asked.isAfter(_fresh)) reset();
      rethrow;
    }
  }

  Future<(Uint8List, String)> _send(Uint8List query, String url) async {
    final req = await _http.postUrl(Uri.parse(url)).timeout(const Duration(seconds: 5));
    req.headers.set('content-type', 'application/dns-message');
    req.headers.set('accept', 'application/dns-message');
    req.contentLength = query.length; // Cloudflare answers a chunked body with 400
    req.add(query);
    final res = await req.close().timeout(const Duration(seconds: 5));
    final body = BytesBuilder();
    await for (final chunk in res.timeout(const Duration(seconds: 5))) {
      body.add(chunk);
    }
    final a = body.toBytes();
    if (res.statusCode != 200 || a.length < 12) throw StateError('HTTP ${res.statusCode} from $url');
    a[0] = query[0];
    a[1] = query[1];
    return (a, url);
  }

  void close() => _http.close(force: true);
}
