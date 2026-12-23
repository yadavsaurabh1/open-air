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

import 'package:material_ui/material_ui.dart';
import 'package:openair_engine/openair_engine.dart';

import '../../core/app_state.dart';
import '../motion.dart';
import '../shell.dart';
import '../theme.dart';
import '../widgets.dart';

/// Runs every Unblock method against a list of sites and keeps the one that opens most.
class FinderPage extends StatefulWidget {
  const FinderPage({super.key});

  @override
  State<FinderPage> createState() => _FinderPageState();
}

class _FinderPageState extends State<FinderPage> {
  static final _sites = [...Engine.findSites]; // kept while the app runs
  final _add = TextEditingController();
  String? _wrong;

  @override
  void dispose() {
    _add.dispose();
    super.dispose();
  }

  void _addSite() {
    if (_add.text.trim().isEmpty) return;
    final site = Rule.site(_add.text, www: true);
    setState(() {
      _wrong = site == null
          ? 'That doesn\'t look like a site. Try example.com.'
          : _sites.length >= 12
          ? 'Twelve at most. Remove one first.'
          : null;
      if (_wrong != null) return;
      if (!_sites.contains(site)) _sites.add(site!);
      _add.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final find = Map<String, dynamic>.from(a.raw['find'] ?? const {});
    final busy = find['busy'] == true, note = '${find['note'] ?? ''}';
    final list = [for (final x in find['list'] as List? ?? const []) Map<String, dynamic>.from(x)];
    final done = [for (final x in list) if (x['state'] == 'done') x];
    final most = done.fold<double>(0, (m, x) => _share(x) > m ? _share(x) : m);
    final warp = a.settings.warp.enabled;

    return PageBody(
      title: Spot.finder.label,
      back: Shell.back(context, Spot.finder),
      lead:
          'Opens the sites below with each Unblock method in turn, then keeps the one that opens most of them. Useful '
          'when the filter has changed and something stopped opening.',
      children: [
        if (warp) const Note('WARP is carrying your traffic. Switch to Unblock to compare its methods.', warn: true),
        Section(
          footer: busy
              ? 'Connections may stall for a moment while methods change.'
              : 'Takes one to three minutes. Connections may stall for a moment while methods change.',
          children: [
            Row2(
              title: busy ? 'Trying method ${(done.length + 1).clamp(1, list.length)} of ${list.length}' : 'Ready',
              subtitle: busy ? null : (note.isEmpty ? '${_sites.length} sites to test with' : note),
              trailing: busy
                  ? OutlinedButton(onPressed: () => a.run('/find/stop'), child: const Text('Stop'))
                  : FilledButton(
                      onPressed: !a.online || warp || _sites.isEmpty ? null : () => a.run('/find', {'sites': _sites}),
                      child: Text(list.isEmpty ? 'Start' : 'Start again'),
                    ),
              below: busy ? _Bar(list.isEmpty ? 0 : done.length / list.length, p.accent) : null,
            ),
          ],
        ),
        if (list.isNotEmpty)
          Section(
            title: 'Methods',
            children: [
              for (final x in list)
                Row2(
                  title: '${x['label']}',
                  subtitle: switch (x['state']) {
                    'waiting' => 'Waiting',
                    'testing' => 'Testing…',
                    'failed' => 'Didn\'t start',
                    _ => _missed(x),
                  },
                  trailing: x['state'] != 'done'
                      ? null
                      : Appear(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_share(x) == most && most > 0) ...[
                                Icon(Icons.check_circle_rounded, size: 16, color: p.good),
                                const SizedBox(width: 6),
                              ],
                              Text(
                                '${(100 * _share(x)).round()}%',
                                style: const TextStyle(fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()]),
                              ),
                              if ((x['ms'] as num? ?? 0) > 0)
                                Text('  ${x['ms']} ms', style: TextStyle(fontSize: 12.5, color: p.muted)),
                            ],
                          ),
                        ),
                ),
            ],
          ),
        Section(
          title: 'Sites to test with',
          footer: 'Pick ones the network blocks. A site that opens anyway says nothing about a method.',
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final s in _sites)
                    InputChip(
                      label: Text(s, style: const TextStyle(fontSize: 13)),
                      onDeleted: busy ? null : () => setState(() => _sites.remove(s)),
                      deleteButtonTooltipMessage: 'Remove',
                      visualDensity: VisualDensity.compact,
                      color: WidgetStatePropertyAll(p.surface),
                      side: BorderSide(color: p.line),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _add,
                      style: TextStyle(fontSize: phone ? 15 : 13),
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      decoration: InputDecoration(hintText: 'Another site', errorText: _wrong),
                      onSubmitted: (_) => _addSite(),
                    ),
                  ),
                  const SizedBox(width: 10),
                  OutlinedButton(onPressed: busy ? null : _addSite, child: const Text('Add site')),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  static double _share(Map x) => (x['tried'] as num? ?? 0) == 0 ? 0 : (x['opened'] as num) / (x['tried'] as num);

  static String _missed(Map x) {
    final f = [for (final s in x['failed'] as List? ?? const []) '$s'.replaceFirst('www.', '')];
    if (f.isEmpty) return 'Opened every site';
    if (_share(x) == 0) return 'Opened none';
    return 'Not ${f.take(3).join(', ')}${f.length > 3 ? ' and ${f.length - 3} more' : ''}';
  }
}

class _Bar extends StatelessWidget {
  final double value;
  final Color color;
  const _Bar(this.value, this.color);

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(end: value),
    duration: motion(context, 400),
    curve: Curves.easeOutCubic,
    builder: (_, v, _) => ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: LinearProgressIndicator(value: v, minHeight: 5, color: color, backgroundColor: color.withValues(alpha: 0.15)),
    ),
  );
}
