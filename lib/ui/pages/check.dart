import 'package:material_ui/material_ui.dart';

import '../../core/app_state.dart';
import '../theme.dart';
import '../widgets.dart';

class CheckPage extends StatefulWidget {
  const CheckPage({super.key});

  @override
  State<CheckPage> createState() => _CheckPageState();
}

class _CheckPageState extends State<CheckPage> {
  static final _history = <Map<String, dynamic>>[];
  final _c = TextEditingController();
  bool _busy = false;

  Future<void> _go(AppState a) async {
    final host = _c.text.trim();
    if (host.isEmpty || _busy) return;
    setState(() => _busy = true);
    final r = await a.check(host);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (r != null) _history.insert(0, r);
    });
  }

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    return PageBody(
      title: 'Site check',
      lead: 'Find out how a site does on this network: directly, through the split proxy and through WARP.',
      children: [
        Section(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _c,
                      autofocus: !phone,
                      decoration: const InputDecoration(hintText: 'discord.com'),
                      onSubmitted: (_) => _go(a),
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton(onPressed: _busy ? null : () => _go(a), child: Text(_busy ? 'Checking…' : 'Check')),
                ],
              ),
            ),
          ],
        ),
        for (final r in _history) _ResultCard(r),
      ],
    );
  }
}

String _word(String? v) => switch (v) {
  'ok' => 'Opens',
  'alert' => 'Opens (the server answered)',
  'reset' => 'Blocked: the network cut it',
  'timeout' => 'No answer',
  'refused' => 'Refused',
  'off' => 'Not running',
  null => '—',
  _ => v,
};

String _state(String? v) => switch (v) {
  'ok' || 'alert' => 'on',
  'off' || null => 'off',
  'timeout' => 'starting',
  _ => 'failed',
};

class _ResultCard extends StatelessWidget {
  final Map<String, dynamic> r;
  const _ResultCard(this.r);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    if (r['error'] != null) {
      return Section(
        title: '${r['host'] ?? ''}',
        children: [Row2(title: '${r['error']}')],
      );
    }
    final fixed = r['fixedIp'] != null && r['fixedIp'] != r['ip'];
    return Section(
      title: '${r['host']}',
      footer: fixed ? 'The DNS fix answers ${r['fixedIp']} instead of ${r['ip']}.' : 'Address ${r['ip']}',
      children: [
        for (final (label, key) in [('Directly', 'direct'), ('Split proxy', 'proxy'), ('WARP', 'warp')])
          Row2(
            title: label,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Dot(p.forState(_state(r[key]))),
                const SizedBox(width: 8),
                Text(_word(r[key]), style: const TextStyle(fontSize: 13)),
              ],
            ),
          ),
      ],
    );
  }
}
