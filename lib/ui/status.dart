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

import '../core/app_state.dart';

String warpLine(AppState a) {
  final w = a.warp;
  final note = '${w['note'] ?? ''}';
  switch (w['state']) {
    case 'on':
      final t = a.trace;
      final place = w['city'] ?? t?['colo'] ?? 'Cloudflare';
      final extra = w['double'] == true ? ' · WARP in WARP' : '';
      return t == null ? 'Connected' : 'Connected through $place · ${t['ms']} ms$extra';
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

String overallLine(AppState a) {
  if (!a.online) return 'No network connection';
  final parts = <String>[];
  if (a.settings.unblock.enabled) {
    parts.add(switch (unblockState(a)) {
      'on' => 'Unblocking',
      'failed' => 'Unblock failed',
      _ => 'Unblock starting',
    });
  }
  if (a.settings.warp.enabled) {
    final t = a.trace;
    parts.add(switch (a.warp['state']) {
      'on' when t != null => 'WARP · ${a.warp['city'] ?? t['colo']} ${t['ms']} ms',
      'on' => 'WARP connected',
      'failed' => 'WARP failed',
      'needs-account' => 'WARP needs an account',
      _ => 'WARP connecting',
    });
  }
  return parts.isEmpty ? 'Everything is off' : parts.join(' · ');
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
