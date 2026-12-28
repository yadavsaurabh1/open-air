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

import 'package:openair_engine/openair_engine.dart' show isLossy;

import '../core/app_state.dart';

double? warpLoss(AppState a) => (a.warp['loss'] as num?)?.toDouble();

String percent(double share) => '${(share * 100).round()}%';

/// What to do about a route that loses packets; null while it doesn't.
String? lossAdvice(AppState a) {
  final loss = warpLoss(a);
  if (a.warp['state'] != 'on' || !isLossy(loss)) return null;
  final masque = a.warp['transport'] != null;
  if (loss == 1) {
    return 'WARP connected, but UDP doesn\'t get through it, so sites may not load and games won\'t connect. '
        '${masque ? 'Try AmneziaWG instead.' : 'Try another server or protocol.'}';
  }
  final p = percent(loss!);
  if (masque) {
    return 'Your network loses $p of packets on the way to Cloudflare\'s MASQUE servers, so WARP is slow and '
        'games will stutter. MASQUE has no other servers. AmneziaWG can look for one on a better route.';
  }
  return a.settings.warp.endpoint == 'auto'
      ? 'Your network loses $p of packets on the way to this server, so WARP is slow and games will stutter. '
            'Reconnect to look for a better one.'
      : 'Your network loses $p of packets on the way to this server, so WARP is slow and games will stutter. '
            'Set Server to Pick automatically and OpenAir will look for a better one.';
}

String warpLine(AppState a) {
  final w = a.warp;
  final note = '${w['note'] ?? ''}';
  switch (w['state']) {
    case 'on':
      final t = a.trace;
      final place = w['city'] ?? t?['colo'] ?? 'Cloudflare';
      final extra = w['double'] == true ? ' · WARP in WARP' : '';
      final loss = isLossy(warpLoss(a)) ? ' · losing ${percent(warpLoss(a)!)} of packets' : '';
      return t == null ? 'Connected' : 'Connected through $place · ${t['ms']} ms$extra$loss';
    case 'connecting':
      return note.isEmpty ? 'Connecting…' : '$note…';
    case 'failed':
      final retry = DateTime.tryParse('${w['retryAt'] ?? ''}');
      if (retry == null) return note;
      final s = retry.difference(DateTime.now()).inSeconds;
      final when = s < 5
          ? 'now'
          : s < 90
          ? 'in $s s'
          : 'in ${(s / 60).round()} min';
      return '$note Trying again $when.';
    case 'waiting':
      return 'Waiting for the network to come back';
    case 'needs-account':
      return 'Needs a WARP account';
    default:
      return 'Off';
  }
}

String unblockState(AppState a) {
  final u = a.settings.unblock;
  if (!u.enabled) return 'off';
  final states = [if (u.proxy.enabled) a.proxy['state'], if (u.dns.enabled) a.dns['state']];
  if (states.isEmpty) return 'off';
  if (!a.online) return 'waiting';
  if (states.contains('failed')) return 'failed';
  if (states.every((s) => s == 'on')) return 'on';
  return 'starting';
}

String unblockLine(AppState a) {
  final u = a.settings.unblock;
  if (!u.enabled) return 'Off';
  if (!u.proxy.enabled && !u.dns.enabled) return 'On, but both parts are switched off';
  if (!a.online) return 'Waiting for the network';
  final bad = [
    if (u.proxy.enabled && a.proxy['state'] == 'failed') a.proxy['note'],
    if (u.dns.enabled && a.dns['state'] == 'failed') a.dns['note'],
  ];
  if (bad.isNotEmpty) return bad.join(' · ');
  final parts = [if (u.proxy.enabled) 'splitting', if (u.dns.enabled) 'fixing DNS'];
  final where = u.applyTo == 'system' ? 'for the whole device' : 'for apps you point at it';
  final s = '${parts.join(' and ')} $where';
  return s[0].toUpperCase() + s.substring(1);
}

/// WARP is running only to catch what Unblock can't open.
bool standby(AppState a) => a.settings.unblock.enabled && a.settings.mode == 'backup' && a.warp['standby'] == true;

String warpState(AppState a) => a.settings.warp.enabled || standby(a) ? '${a.warp['state']}' : 'off';

String backupLine(AppState a) => switch (a.warp['state']) {
  'on' => 'Ready for what Unblock can\'t open',
  'needs-account' => 'The WARP backup needs an account',
  'failed' => 'The WARP backup isn\'t connecting right now',
  _ => 'WARP backup is connecting',
};

const modeNames = {'unblock': 'Unblock', 'backup': 'Unblock with WARP backup', 'warp': 'WARP'};
const modeShort = {'unblock': 'Unblock', 'backup': 'Unblock + WARP', 'warp': 'WARP'};

String overallHead(AppState a) => switch (overallState(a)) {
  'on' => 'Connected',
  'starting' => 'Connecting…',
  'failed' => 'Something needs a look',
  'waiting' => 'No network',
  _ => a.pausedUntil == null ? 'Not connected' : 'Paused',
};

/// Under the button while everything is off.
String offLine(AppState a, String press) {
  final t = a.pausedUntil;
  if (t == null) return '$press to start ${modeNames[a.settings.mode]}.';
  final left = t.difference(DateTime.now()).inSeconds;
  return '${modeShort[a.settings.mode]} comes back ${left < 60 ? 'in less than a minute' : 'in ${(left / 60).ceil()} min'}. $press for now.';
}

String overallLine(AppState a) {
  if (!a.online) return 'No network connection';
  final s = a.settings;
  if (s.warp.enabled && !s.unblock.enabled) return warpLine(a);
  if (!s.unblock.enabled) return a.pausedUntil == null ? 'Everything is off' : 'Back on in ${(a.pausedUntil!.difference(DateTime.now()).inSeconds / 60).ceil()} min';
  final u = switch (unblockState(a)) {
    'on' => 'Unblocking',
    'failed' => 'Unblock failed',
    _ => 'Unblock starting',
  };
  if (s.warp.enabled) return '$u · ${warpLine(a)}';
  if (!standby(a)) return unblockState(a) == 'failed' ? unblockLine(a) : u;
  return '$u · ${switch (a.warp['state']) {
    'on' => 'WARP backup ready',
    'needs-account' => 'WARP backup needs an account',
    'failed' => 'WARP backup down',
    _ => 'WARP backup connecting',
  }}';
}

String overallState(AppState a) {
  final s = [if (a.settings.unblock.enabled) unblockState(a), if (a.settings.warp.enabled) '${a.warp['state']}'];
  if (s.isEmpty) return 'off';
  if (!a.online) return 'waiting';
  if (s.contains('failed') || s.contains('needs-account')) return 'failed';
  if (s.every((x) => x == 'on')) return 'on';
  return 'starting';
}

String dataSize(num n) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = n.toDouble(), i = 0;
  while (v >= 1000 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${i == 0 || v >= 100 ? v.round() : v.toStringAsFixed(1)} ${units[i]}';
}

String speedLine(Map<String, dynamic> t) => '↓ ${dataSize(t['down'] ?? 0)}/s   ↑ ${dataSize(t['up'] ?? 0)}/s';

String totalLine(Map<String, dynamic> t) => '↓ ${dataSize(t['totalDown'] ?? 0)}   ↑ ${dataSize(t['totalUp'] ?? 0)}';

String onFor(Map<String, dynamic> t) {
  final d = DateTime.now().difference(DateTime.tryParse('${t['since']}') ?? DateTime.now());
  if (d.inMinutes < 1) return 'On for less than a minute';
  if (d.inHours < 1) return 'On for ${d.inMinutes} min';
  return 'On for ${d.inHours} h ${d.inMinutes % 60} min';
}

String onTime(Map<String, dynamic> t) {
  final d = DateTime.now().difference(DateTime.tryParse('${t['since']}') ?? DateTime.now());
  if (d.inMinutes < 1) return '< 1 min';
  if (d.inHours < 1) return '${d.inMinutes} min';
  return '${d.inHours} h ${d.inMinutes % 60} min';
}
