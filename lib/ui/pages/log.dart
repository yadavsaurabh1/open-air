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

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_state.dart';
import '../shell.dart';
import '../theme.dart';
import '../widgets.dart';

class LogPage extends StatefulWidget {
  const LogPage({super.key});

  @override
  State<LogPage> createState() => _LogPageState();
}

class _LogPageState extends State<LogPage> {
  String _filter = 'all';

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final lines = a.log.reversed.where((l) => _filter == 'all' || l['src'] == _filter).take(400).toList();
    return PageBody(
      title: 'Activity',
      lead: 'What the engine has been doing, newest first.',
      trailing: Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Choice<String>(
            value: _filter,
            options: const {'all': 'Everything', 'proxy': 'Split proxy', 'dns': 'DNS', 'warp': 'WARP', 'api': 'Engine'},
            onChanged: (v) => setState(() => _filter = v),
          ),
          OutlinedButton(
            onPressed: () {
              Clipboard.setData(
                ClipboardData(text: a.log.map((l) => '${l['t']} [${l['src']}] ${l['msg']}').join('\n')),
              );
              showToast(context, 'Copied');
            },
            child: const Text('Copy'),
          ),
          TextButton(onPressed: () => Shell.go(context, Spot.report), child: const Text('Report a problem')),
        ],
      ),
      children: [
        if (a.raw['logFile'] case final String f)
          Padding(
            padding: const EdgeInsets.only(bottom: 12, left: 2),
            child: SelectableText(
              'The last 15 minutes. Everything is also saved to $f',
              style: TextStyle(fontSize: phone ? 13 : 12, color: p.muted),
            ),
          ),
        Container(
          decoration: BoxDecoration(
            color: p.card,
            border: Border.all(color: p.line),
            borderRadius: BorderRadius.circular(9),
          ),
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: lines.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text('Nothing yet.', style: TextStyle(color: p.muted)),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final l in lines)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                        child: SelectableText.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: '${'${l['t']}'.substring(11, 19)}  ',
                                style: mono(context, size: 11.5, color: p.muted),
                              ),
                              TextSpan(
                                text: '${l['src']}'.padRight(8),
                                style: mono(context, size: 11.5, color: p.accent),
                              ),
                              TextSpan(text: '${l['msg']}', style: mono(context, size: 11.5)),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}
