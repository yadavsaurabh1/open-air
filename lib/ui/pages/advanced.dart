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

import 'package:material_ui/material_ui.dart';
import 'package:openair_engine/openair_engine.dart';

import '../../core/app_state.dart';
import '../../core/files.dart';
import '../shell.dart';
import '../theme.dart';
import '../widgets.dart';

/// Everything most people never need, one line each, saying how it stands now.
class AdvancedPage extends StatelessWidget {
  const AdvancedPage({super.key});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final s = a.settings;
    final asking = ((a.raw['share'] as Map?)?['asking'] as List?)?.length ?? 0;
    final find = a.raw['find'] as Map? ?? const {};
    final outages = a.health['history'] as List? ?? const [];
    final week = DateTime.now().subtract(const Duration(days: 7)).toIso8601String();
    final recent = outages.where((o) => '${(o as Map)['from']}'.compareTo(week) > 0).length;

    Widget row(Spot spot, String line, {bool on = false}) => Row2(
      leading: phone
          ? Icon(spot.icon, color: on ? p.accent : p.muted)
          : Badge2(spot.icon, color: on ? p.accent : p.muted, size: 32),
      title: spot.label,
      subtitle: line,
      opens: true,
      onTap: () => Shell.go(context, spot),
    );

    return PageBody(
      title: 'Advanced',
      lead: 'Extras for when the Connect button isn\'t enough. Nothing here has to be touched.',
      children: [
        Section(
          title: 'Connection',
          children: [
            row(
              Spot.rules,
              s.rules.isEmpty
                  ? 'Send a site or an app through WARP, Unblock or neither'
                  : '${s.rules.length} rule${s.rules.length == 1 ? '' : 's'}',
              on: s.rules.isNotEmpty,
            ),
            row(
              Spot.networks,
              s.auto.enabled ? 'On' : 'On at campus, off at home, by itself',
              on: s.auto.enabled,
            ),
            row(
              Spot.share,
              !s.share.enabled
                  ? 'Let a console or a TV use this connection'
                  : asking > 0
                  ? '$asking new device${asking == 1 ? '' : 's'} asking'
                  : 'On, for ${s.share.allowed.length} device${s.share.allowed.length == 1 ? '' : 's'}',
              on: s.share.enabled,
            ),
          ],
        ),
        Section(
          title: 'When something doesn\'t open',
          children: [
            row(
              Spot.finder,
              find['busy'] == true ? 'Looking…' : 'Tries every Unblock method and keeps the best',
              on: find['busy'] == true,
            ),
            row(
              Spot.outages,
              recent == 0
                  ? 'Tells a broken network from a broken OpenAir'
                  : '$recent time${recent == 1 ? '' : 's'} down in the last 7 days',
            ),
            row(Spot.report, 'Logs and settings in one file, private details removed'),
          ],
        ),
        Section(
          title: 'Your settings',
          footer:
              'Everything set in OpenAir, rules and networks included. WARP accounts stay out of the file, so it is '
              'safe to keep anywhere.',
          children: [
            Row2(
              title: 'Settings file',
              subtitle: 'Move to another device, or go back later.',
              trailing: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(onPressed: () => _load(context, a), child: const Text('Load…')),
                  OutlinedButton(onPressed: () => _save(context, a), child: const Text('Save…')),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _save(BuildContext context, AppState a) async {
    try {
      final text = const JsonEncoder.withIndent('  ').convert(settingsFile(a.settings));
      if (await saveText('openair-settings.json', text, type: 'application/json')) a.say('Settings saved');
    } catch (e) {
      a.say('Could not save: $e');
    }
  }

  Future<void> _load(BuildContext context, AppState a) async {
    final Settings? next;
    try {
      final text = await openText('json');
      if (text == null) return;
      next = readSettingsFile(text, a.settings);
    } catch (e) {
      return a.say(e is FormatException ? 'That isn\'t an OpenAir settings file' : 'Could not read it: $e');
    }
    if (!context.mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Replace your settings?'),
        content: const Text('What you have set now is lost. Your WARP account stays, and so does the connection.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Replace')),
        ],
      ),
    );
    if (ok != true) return;
    await a.change((s) => s.take(next!));
    a.say('Settings loaded');
  }
}

Map<String, dynamic> settingsFile(Settings s) {
  final j = s.toJson()..remove('pausedUntil');
  (j['gaming'] as Map?)?.remove('forceUntil');
  return {'app': 'openair', 'kind': 'settings', 'settings': j};
}

/// The settings in a saved file, with what is on now left as it is. Sharing stays off: which devices
/// may use this one was decided on another network.
Settings readSettingsFile(String text, Settings now) {
  final j = jsonDecode(text);
  if (j is! Map || j['app'] != 'openair' || j['settings'] is! Map) throw const FormatException('not a settings file');
  final Settings s;
  try {
    s = Settings.fromJson(Map<String, dynamic>.from(j['settings']));
  } catch (_) {
    throw const FormatException('not a settings file');
  }
  if (!const ['unblock', 'backup', 'warp'].contains(s.mode)) s.mode = 'unblock';
  s.share = ShareSettings(port: s.share.port);
  s.connect(now.connected);
  s.pausedUntil = now.pausedUntil;
  return s;
}
