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
      if (call.method != 'set') return;
      final what = call.arguments['what'] as String, on = call.arguments['on'] as bool;
      await app.change((s) => what == 'warp' ? s.warp.enabled = on : s.unblock.enabled = on);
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
