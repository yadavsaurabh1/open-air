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

import 'engine.dart';
import 'log.dart';
import 'settings.dart';
import 'warp/account.dart';

const defaultApiPort = 47853;

/// A small HTTP API on 127.0.0.1 for the app. Every request needs the token, so other local
/// programs can't switch the network around.
class Api {
  final Engine engine;
  final String token;
  final int port;
  final void Function()? onQuit;
  HttpServer? _server;

  Api(this.engine, {required this.token, this.port = defaultApiPort, this.onQuit});

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _server!.listen((req) => _handle(req).catchError((_) {}));
    Log.add('api', 'listening on 127.0.0.1:$port');
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    res.headers.contentType = ContentType.json;
    try {
      if (req.headers.value('x-openair-token') != token) {
        res.statusCode = 401;
        res.write(jsonEncode({'error': 'bad token'}));
        return;
      }
      final body = req.method == 'POST' ? await utf8.decodeStream(req) : '';
      final j = body.isEmpty ? <String, dynamic>{} : jsonDecode(body) as Map<String, dynamic>;
      final out = await _route(req.method, req.uri, j);
      if (out is File) {
        res.headers.contentType = ContentType.binary;
        res.contentLength = await out.length();
        await res.addStream(out.openRead());
      } else {
        res.write(jsonEncode(out));
      }
    } catch (e) {
      res.statusCode = 500;
      res.write(jsonEncode({'error': e is StateError ? e.message : '$e'}));
    } finally {
      await res.close();
    }
  }

  Future<Object?> _route(String method, Uri uri, Map<String, dynamic> j) async {
    switch ((method, uri.path)) {
      case ('GET', '/state'):
        return engine.state(watching: uri.queryParameters['quiet'] != '1');
      case ('GET', '/log'):
        return Log.since(int.tryParse(uri.queryParameters['since'] ?? '0') ?? 0);
      case ('POST', '/android/revoked'):
        await engine.vpnRevoked();
        return engine.state();
      case ('POST', '/settings'):
        await engine.update(Settings.fromJson(j));
        return engine.state();
      case ('POST', '/warp/scan'):
        unawaited(
          engine.scan(deep: j['deep'] == true).catchError((Object e) {
            Log.add('warp', 'scan failed: $e');
            return <Map<String, dynamic>>[];
          }),
        );
        return engine.state();
      case ('POST', '/warp/scan/stop'):
        engine.stopScan();
        return engine.state();
      case ('POST', '/warp/reconnect'):
        await engine.reconnect();
        return engine.state();
      case ('POST', '/warp/register'):
        await engine.register(exit: j['exit'] == true);
        return engine.state();
      case ('POST', '/warp/import'):
        await engine.setAccount(WarpAccount.fromConf(j['conf'] as String), exit: j['exit'] == true);
        return engine.state();
      case ('POST', '/warp/remove'):
        await (j['masque'] == true ? engine.removeMasque() : engine.removeAccount(exit: j['exit'] == true));
        return engine.state();
      case ('POST', '/check'):
        return await engine.check(j['host'] as String);
      case ('POST', '/find'):
        unawaited(engine.find((j['sites'] as List).cast<String>()).catchError((Object e) {
          engine.findNote = e is StateError ? e.message : '$e';
        }));
        return engine.state();
      case ('POST', '/find/stop'):
        engine.stopFinding();
        return engine.state();
      case ('POST', '/auto/now'):
        unawaited(engine.autoNow().catchError((Object e) => Log.add('system', 'could not check the network: $e')));
        return engine.state();
      case ('POST', '/outages/clear'):
        engine.health.clear();
        return engine.state();
      case ('POST', '/report'):
        return {'text': engine.report(sites: j['sites'] == true, more: (j['more'] as List?)?.cast<String>() ?? const [])};
      case ('POST', '/dns/clear'):
        engine.clearDnsCache();
        return {'ok': true};
      case ('POST', '/restore'):
        await engine.restoreSystem();
        return engine.state();
      case ('POST', '/update/check'):
        await engine.updater.check();
        return engine.state();
      case ('POST', '/update/download'):
        unawaited(engine.updater.fetch(j['kind'] as String));
        return engine.state();
      case ('GET', '/update/file'):
        return engine.updater.ready(uri.queryParameters['kind'] ?? '');
      case ('POST', '/update/engine'):
        // the app was updated and wants the engine from its own release
        if (!engine.selfUpdate) throw StateError('this engine can\'t replace itself');
        if (Platform.isWindows) {
          await engine.updater.installEngineFrom(
            j['version'] as String,
            j['from'] as String,
            engine.binDir,
            engineVersion,
          );
        } else {
          await engine.updater.installEngine(j['version'] as String, engine.binDir);
        }
        Timer(const Duration(milliseconds: 300), () => onQuit?.call());
        return {'ok': true};
      case ('POST', '/quit'):
        Timer(const Duration(milliseconds: 100), () => onQuit?.call());
        return {'ok': true};
    }
    throw StateError('no route ${uri.path}');
  }

  Future<void> stop() async => _server?.close(force: true);
}
