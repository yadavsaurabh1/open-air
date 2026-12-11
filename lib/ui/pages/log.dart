import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_state.dart';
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
        ],
      ),
      children: [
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
                                text: '${l['src']}'.padRight(6),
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
