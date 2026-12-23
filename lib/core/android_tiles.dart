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

import 'package:flutter/services.dart';

import 'app_state.dart';

/// The WARP and Unblock tiles in Android's Quick Settings.
class AndroidTiles {
  static const _channel = MethodChannel('openair/tiles');
  final AppState app;
  String _sent = '';

  AndroidTiles(this.app);

  void start() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'revoked') return app.vpnRevoked();
      if (call.method != 'set') return;
      final what = call.arguments['what'] as String, on = call.arguments['on'] as bool;
      await app.change((s) => s.turn(warp: what == 'warp', on: on));
    });
    app.addListener(_push);
    _push();
    _channel.invokeMethod('ready');
  }

  void _push() {
    final u = app.settings.unblock, w = app.settings.warp;
    final state = {
      'warp': w.enabled,
      'warpLabel': w.enabled ? _warpLabel() : 'Off',
      'unblock': u.enabled,
      'unblockLabel': u.enabled ? _unblockLabel() : 'Off',
    };
    final json = jsonEncode(state);
    if (json == _sent) return;
    _sent = json;
    _channel.invokeMethod('state', state);
  }

  String _warpLabel() => switch (app.warp['state']) {
    'on' => app.warp['city'] as String? ?? 'Connected',
    'connecting' => 'Connecting…',
    'needs-account' => 'Open the app',
    'failed' => 'Failed',
    'waiting' => 'No network',
    _ => 'Starting…',
  };

  String _unblockLabel() {
    final u = app.settings.unblock;
    if (u.proxy.enabled && app.proxy['state'] == 'failed') return 'Failed';
    if (u.proxy.enabled && u.dns.enabled) return 'Split + DNS';
    if (u.proxy.enabled) return 'Split proxy';
    if (u.dns.enabled) return 'DNS fix';
    return 'Nothing picked';
  }
}
