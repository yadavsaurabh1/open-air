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
import '../status.dart';
import '../theme.dart';
import '../widgets.dart';
import 'warp.dart';

class WarpServersPage extends StatefulWidget {
  const WarpServersPage({super.key});

  @override
  State<WarpServersPage> createState() => _WarpServersPageState();
}

class _WarpServersPageState extends State<WarpServersPage> {
  bool _wasScanning = false;

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final w = a.settings.warp;
    final scanning = a.warp['scanning'] == true;
    final results = [for (final r in (a.warp['scan'] as List? ?? const [])) Map<String, dynamic>.from(r)];
    if (_wasScanning && !scanning) {
      final n = results.length;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) showToast(context, n == 0 ? 'Scan finished. No server answered.' : 'Scan finished. $n answered.');
      });
    }
    _wasScanning = scanning;
    final auto = w.endpoint == 'auto';
    final hasAccount = a.warp['account'] != null && w.protocol != 'masque';
    return PageBody(
      title: 'Servers',
      lead:
          'WARP answers on many Cloudflare addresses and ports. OpenAir first tries the ones known to work, '
          'then, like Hiddify, scans Cloudflare\'s WARP ranges with real WireGuard handshakes. '
          'It passes over servers that lose packets.',
      children: [
        if (w.protocol == 'masque')
          const Note(
            'These are WireGuard servers, for AmneziaWG and WireGuard. MASQUE always uses its one address.',
          ),
        if (lossAdvice(a) case final advice?) Note(advice, warn: true),
        const WarpStatus(),
        Section(
          title: 'Which server',
          children: [
            ChoiceRow<bool>(
              title: 'Server',
              value: auto,
              options: const {true: 'Pick automatically', false: 'Always use one address'},
              onChanged: (v) =>
                  a.change((s) => s.warp.endpoint = v ? 'auto' : (a.warp['endpoint'] ?? '8.34.146.239:2408')),
            ),
            if (!auto)
              Row2(
                title: 'Address',
                subtitle: 'IP:port of a WARP server.',
                trailing: Field(
                  value: w.endpoint,
                  width: 190,
                  mono: true,
                  onDone: (v) => a.change((s) => s.warp.endpoint = v.trim().isEmpty ? 'auto' : v.trim()),
                ),
              ),
            if (auto)
              SwitchRow(
                title: 'Scan when the known ones fail',
                subtitle:
                    'Try random addresses from Cloudflare\'s WARP ranges if none of the known ones answer '
                    'or land where you want.',
                value: w.deepScan,
                onChanged: (v) => a.change((s) => s.warp.deepScan = v),
              ),
          ],
        ),
        Section(
          title: 'Scanning',
          footer:
              'Ranges: ${warpRanges.length} Cloudflare blocks, including 8.x addresses that tend to land in India. '
              'Ports: ${warpPorts.length} known WARP ports. A scan also measures where each answer lands and how many packets get lost on the way.',
          children: [
            Row2(
              title: 'Addresses per scan',
              subtitle: 'How many random address and port pairs a deep scan tries.',
              trailing: Field(
                value: '${w.scanBudget}',
                width: 80,
                numeric: true,
                onDone: (v) => a.change((s) => s.warp.scanBudget = (int.tryParse(v) ?? 200).clamp(20, 2000)),
              ),
            ),
            Row2(
              title: 'Ports',
              subtitle: 'Leave empty for all known WARP ports, or list your own, separated by commas.',
              below: Field(
                value: w.ports.join(', '),
                width: double.infinity,
                mono: true,
                hint: 'all',
                onDone: (v) => a.change(
                  (s) => s.warp.ports = [
                    for (final x in v.split(RegExp(r'[,\s]+')))
                      if (int.tryParse(x) case final n? when n > 0 && n < 65536) n,
                  ],
                ),
              ),
            ),
            Row2(
              title: scanning ? 'Scanning… ${results.length} answered so far' : 'Scan now',
              subtitle: !hasAccount
                  ? 'Needs a WARP account first. Get one on the Account page.'
                  : !a.online
                  ? 'Needs a network connection.'
                  : 'WARP pauses during a scan and comes back after.',
              trailing: Wrap(
                spacing: 8,
                children: scanning
                    ? [OutlinedButton(onPressed: () => a.run('/warp/scan/stop'), child: const Text('Stop'))]
                    : [
                        OutlinedButton(
                          onPressed: hasAccount && a.online ? () => a.run('/warp/scan', {'deep': false}) : null,
                          child: const Text('Known servers'),
                        ),
                        FilledButton(
                          onPressed: hasAccount && a.online ? () => a.run('/warp/scan', {'deep': true}) : null,
                          child: const Text('Deep scan'),
                        ),
                      ],
              ),
            ),
          ],
        ),
        if (results.isNotEmpty)
          Section(
            title: 'Results',
            children: [
              for (final r in results)
                _Result(
                  r,
                  state: !auto && w.endpoint == r['endpoint'] ? warpState(a) : null,
                  onUse: () {
                    a.change((s) {
                      s.warp.endpoint = r['endpoint'];
                      if (r['noise'] != null) s.warp.disguise = r['noise'];
                    });
                    showToast(
                      context,
                      warpState(a) == 'off'
                          ? 'Saved. WARP uses ${r['endpoint']} the next time it connects.'
                          : 'Switching WARP to ${r['endpoint']}…',
                    );
                  },
                ),
            ],
          ),
      ],
    );
  }
}

class _Result extends StatelessWidget {
  final Map<String, dynamic> r;
  final VoidCallback onUse;

  /// WARP's state when this is the server picked; null for the others.
  final String? state;
  const _Result(this.r, {required this.onUse, this.state});

  @override
  Widget build(BuildContext context) {
    final colo = r['colo'] as String?;
    final place = colo == null
        ? (r['ok'] == false ? 'Answers, but no traffic' : 'Checking…')
        : '${colos[colo] ?? colo} · ${r['ms']} ms';
    final loss = (r['loss'] as num?)?.toDouble();
    final disguise = noiseLabels[r['noise']] ?? '${r['noise']}';
    return Row2(
      title: place,
      subtitle: '${r['endpoint']} · $disguise · handshake ${r['handshakeMs']} ms'
          '${loss == null ? '' : ' · ${percent(loss)} of packets lost'}',
      trailing: state == null
          ? TextButton(onPressed: onUse, child: const Text('Use'))
          : Pill(
              switch (state) {
                'on' => 'In use',
                'connecting' || 'starting' => 'Connecting',
                'off' => 'Picked',
                _ => 'Not connecting',
              },
              Palette.of(context).forState(state == 'off' ? null : state),
            ),
    );
  }
}
