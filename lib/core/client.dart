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

  /// Save what [path] returns into [to] (the engine hands over downloaded updates this way).
  Future<void> download(String path, File to) async {
    final req = await _http.getUrl(base.resolve(path));
    req.headers.set('x-openair-token', token);
    final res = await req.close();
    if (res.statusCode != 200) {
      final text = await res.transform(utf8.decoder).join();
      throw EngineError(text.isEmpty ? 'HTTP ${res.statusCode}' : '${jsonDecode(text)['error']}');
    }
    await res.pipe(to.openWrite());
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
