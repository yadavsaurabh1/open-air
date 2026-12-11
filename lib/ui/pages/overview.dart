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

import 'package:material_ui/material_ui.dart';

import '../../core/app_state.dart';
import '../shell.dart';
import '../status.dart';
import '../theme.dart';
import '../widgets.dart';

class OverviewPage extends StatelessWidget {
  const OverviewPage({super.key});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final u = a.settings.unblock, w = a.settings.warp;
    final sysNote = '${a.system['note'] ?? ''}';
    return PageBody(
      title: 'Overview',
      lead:
          'Unblock is the quick fix for sites and apps that won\'t open. '
          'WARP is the full tunnel for when that isn\'t enough.',
      children: [
        if (sysNote.isNotEmpty) Note(sysNote, warn: true),
        _Card(
          title: 'Unblock',
          state: unblockState(a),
          line: unblockLine(a),
          value: u.enabled,
          onChanged: (v) => a.change((s) => s.unblock.enabled = v),
          onOpen: () => Shell.go(context, Spot.unblock),
          facts: [
            if (u.enabled && u.proxy.enabled) 'Proxy 127.0.0.1:${u.proxy.port}',
            if (u.enabled && u.dns.enabled) '${a.dns['answered'] ?? 0} DNS answers',
          ],
        ),
        _Card(
          title: 'WARP',
          state: w.enabled ? '${a.warp['state']}' : 'off',
          line: w.enabled ? warpLine(a) : 'Off',
          value: w.enabled,
          onChanged: (v) => a.change((s) => s.warp.enabled = v),
          onOpen: () => Shell.go(context, Spot.warp),
          facts: [
            if (a.warp['state'] == 'on') 'Proxy 127.0.0.1:${w.port}',
            if (a.warp['state'] == 'on' && a.warp['endpoint'] != null) 'via ${a.warp['endpoint']}',
            if (a.trace?['ip'] != null && a.warp['state'] == 'on') 'exit ${a.trace!['ip']}',
          ],
        ),
        const SizedBox(height: 6),
        if (a.traffic case final t?)
          Section(
            title: 'Traffic',
            footer: t['wholeDevice'] == true
                ? 'Counted on the network adapter, so this is everything the device sends and receives.'
                : null,
            children: [
              Row2(
                title: 'Speed now',
                trailing: Text(speedLine(t), style: mono(context, size: 13)),
              ),
              Row2(
                title: 'This session',
                subtitle: onFor(t),
                trailing: Text(totalLine(t), style: mono(context, size: 13)),
              ),
            ],
          ),
        const Section(
          title: 'Which one do I need?',
          children: [
            Row2(
              title: 'Unblock',
              subtitle:
                  'For websites and apps the network blocks. Fast, and you keep your own connection. '
                  'Start with this.',
            ),
            Row2(
              title: 'WARP',
              subtitle:
                  'For anything Unblock doesn\'t open. Hides what you do from the '
                  'network, but adds a stop through Cloudflare.',
            ),
          ],
        ),
        Section(
          title: 'Where it applies',
          footer: 'When both cover the whole device, WARP wins. Change this on each feature\'s page.',
          children: [
            Row2(
              title: 'Unblock',
              subtitle: u.applyTo == 'system' ? 'Whole device' : 'Only apps set to use 127.0.0.1:${u.proxy.port}',
            ),
            Row2(
              title: 'WARP',
              subtitle: w.applyTo == 'system' ? 'Whole device' : 'Only apps set to use 127.0.0.1:${w.port}',
            ),
          ],
        ),
      ],
    );
  }
}

class _Card extends StatelessWidget {
  final String title, state, line;
  final bool value;
  final ValueChanged<bool> onChanged;
  final VoidCallback onOpen;
  final List<String> facts;

  const _Card({
    required this.title,
    required this.state,
    required this.line,
    required this.value,
    required this.onChanged,
    required this.onOpen,
    required this.facts,
  });

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: p.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: p.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onOpen,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 10, 14),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Dot(p.forState(state), size: 9),
                          const SizedBox(width: 9),
                          Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(line, style: TextStyle(fontSize: 13.5, color: p.text)),
                      if (facts.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(facts.join('  ·  '), style: mono(context, size: 11.5, color: p.muted)),
                      ],
                    ],
                  ),
                ),
                Transform.scale(
                  scale: 0.9,
                  child: Switch(value: value, onChanged: onChanged),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
