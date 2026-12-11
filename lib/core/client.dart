import 'dart:async';
import 'dart:convert';
import 'dart:io';

class EngineError implements Exception {
  final String message;
  EngineError(this.message);
  @override
  String toString() => message;
}

class EngineClient {
  final Uri base;
  final String token;
  final _http = HttpClient()..connectionTimeout = const Duration(seconds: 3);

  EngineClient(this.base, this.token);

  Future<dynamic> get(String path) => _send('GET', path, null, const Duration(seconds: 5));

  Future<dynamic> post(String path, [Object? body, Duration timeout = const Duration(minutes: 5)]) =>
      _send('POST', path, body ?? const {}, timeout);

  Future<dynamic> _send(String method, String path, Object? body, Duration timeout) async {
    final req = await _http.openUrl(method, base.resolve(path));
    req.headers.set('x-openair-token', token);
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
    }
    final res = await req.close().timeout(timeout);
    final text = await res.transform(utf8.decoder).join().timeout(timeout);
    final data = text.isEmpty ? null : jsonDecode(text);
    if (res.statusCode != 200) {
      throw EngineError(data is Map && data['error'] != null ? '${data['error']}' : 'HTTP ${res.statusCode}');
    }
    return data;
  }

  Future<bool> alive() async {
    try {
      await get('/state');
      return true;
    } catch (_) {
      return false;
    }
  }

  void close() => _http.close(force: true);
}
