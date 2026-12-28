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
import '../shell.dart';
import '../status.dart';
import '../theme.dart';
import '../widgets.dart';
import 'unblock.dart';
import 'warp_protocol.dart';

const _regions = {
  'India': ['BOM', 'DEL', 'CCU', 'MAA', 'BLR', 'HYD', 'AMD', 'COK', 'NAG', 'PAT', 'IXC', 'BBI'],
  'Nearby': ['KTM', 'CMB', 'DAC', 'KHI', 'DXB'],
  'Asia': ['SIN', 'KUL', 'BKK', 'HKG', 'NRT'],
  'Europe': ['FRA', 'AMS', 'LHR', 'CDG', 'MRS'],
  'Americas': ['SJC', 'LAX', 'IAD'],
};

/// WARP's state as it happens, for the pages whose changes make it reconnect.
class WarpStatus extends StatelessWidget {
  const WarpStatus({super.key});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final state = warpState(a);
    final busy = a.warp['state'] == 'connecting';
    return Section(
      children: [
        StatusRow(
          Icons.cloud_rounded,
          state,
          state == 'off'
              ? 'WARP is off. Changes here are used the next time it connects.'
              : a.settings.warp.enabled || !standby(a)
              ? warpLine(a)
              : backupLine(a),
          trailing: state == 'off'
              ? null
              : busy
              ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : OutlinedButton(
                  onPressed: a.online ? () => a.run('/warp/reconnect', null, 'Reconnecting WARP') : null,
                  child: const Text('Reconnect'),
                ),
        ),
      ],
    );
  }
}

class WarpPage extends StatelessWidget {
  const WarpPage({super.key});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final w = a.settings.warp;
    final ws = a.warp;
    final t = a.trace;
    final android = a.platform == 'android';
    final systemNote = '${ws['systemNote'] ?? ''}';
    final masque = w.protocol == 'masque';
    final by = standby(a);
    final how = switch (protocolInUse(ws)) {
      'masque' => 'MASQUE over ${ws['transport'] == 'h2' ? 'HTTP/2' : 'HTTP/3'}',
      'wireguard' => 'WireGuard',
      _ => noiseLabels[ws['disguise']] ?? '${ws['disguise']}',
    };
    return PageBody(
      title: 'WARP',
      lead:
          'Use this for anything Unblock doesn\'t open. '
          'Everything goes through Cloudflare\'s free network, so this network can\'t see what you open, '
          'but it can be a little slower.',
      trailing: Toggle(w.enabled, (v) => a.change((s) => s.turn(warp: true, on: v))),
      children: [
        if (by)
          const Note(
            'WARP is running in the background as Unblock\'s backup. '
            'Turn it on here to send everything through it instead.',
          ),
        if (lossAdvice(a) case final advice?) Note(advice, warn: true),
        if (ws['account'] == null && !masque)
          Note('WARP needs an account. Open Account to get one; it takes a few seconds.', warn: true),
        Section(
          children: [
            StatusRow(
              Icons.cloud_rounded,
              warpState(a),
              w.enabled
                  ? warpLine(a)
                  : by
                  ? backupLine(a)
                  : 'Off',
              trailing: warpState(a) != 'off' && ws['state'] != 'connecting'
                  ? OutlinedButton(
                      onPressed: a.online ? () => a.run('/warp/reconnect', null, 'Reconnecting WARP') : null,
                      child: const Text('Reconnect'),
                    )
                  : null,
            ),
            if (ws['state'] == 'on' && t != null) ...[
              Row2(title: 'Data centre', trailing: Text('${colos[t['colo']] ?? t['colo']} (${t['colo']})')),
              Row2(title: 'Round trip', trailing: Text('${t['ms']} ms')),
              if (warpLoss(a) case final loss?) Row2(title: 'Packets lost', trailing: Text(percent(loss))),
              Row2(
                title: 'Address seen by sites',
                trailing: SelectableText('${t['ip']}', style: mono(context)),
              ),
              Row2(
                title: 'Server',
                trailing: SelectableText('${ws['endpoint']} · $how', style: mono(context, color: p.muted)),
              ),
            ],
          ],
        ),
        if (masque)
          const Section(
            title: 'Location',
            children: [
              Row2(
                title: 'Picked by Cloudflare',
                subtitle:
                    'MASQUE has a single address, so the data centre is whichever one your network reaches. '
                    'AmneziaWG and WireGuard can choose.',
              ),
            ],
          )
        else
          Section(
            title: 'Location',
            footer:
                'Cloudflare picks the data centre from your network\'s routing, so OpenAir tries different '
                'addresses until one lands where you want. Pick none to take whatever is fastest.',
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final r in _regions.entries) ...[
                      Text(
                        r.key,
                        style: TextStyle(fontSize: 12, color: p.muted, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final code in r.value)
                            Tag(
                              label: colos[code] ?? code,
                              selected: w.locations.contains(code),
                              onTap: () => a.change((s) {
                                final l = s.warp.locations;
                                l.contains(code) ? l.remove(code) : l.add(code);
                              }),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                    ],
                  ],
                ),
              ),
              SwitchRow(
                title: 'Only these places',
                subtitle: 'Stay off instead of connecting somewhere else when none of them is reachable.',
                value: w.strictLocation,
                onChanged: (v) => a.change((s) => s.warp.strictLocation = v),
              ),
            ],
          ),
        Section(
          title: 'Use it for',
          footer: android
              ? 'Turning WARP on starts a VPN for the whole phone.'
              : w.applyTo == 'system'
              ? 'Every program goes through WARP while it is on, like a VPN. Local network traffic stays local.'
              : 'Set a SOCKS5 proxy of 127.0.0.1 port ${w.port} in the apps you want. Apps that '
                    'support SOCKS5 can send UDP through it too.',
          children: [
            if (!android)
              ChoiceRow<String>(
                title: 'Applies to',
                value: w.applyTo,
                options: {'system': 'All of ${deviceName(a)}', 'apps': 'Only apps I set up'},
                onChanged: (v) => a.change((s) => s.warp.applyTo = v),
              ),
            if (!android && w.applyTo == 'system' && systemNote.isNotEmpty)
              Row2(
                title: 'Not system-wide yet',
                subtitle: systemNote,
                trailing: OutlinedButton(onPressed: () => Shell.go(context, Spot.settings), child: const Text('Settings')),
              ),
            if (android || w.applyTo == 'system')
              Row2(
                title: 'Excluded apps',
                subtitle: w.exclude.isEmpty ? 'None' : '${w.exclude.length} skip WARP',
                trailing: const Chevron(),
                onTap: () => Shell.go(context, Spot.warpExclude),
              ),
            SwitchRow(
              title: 'WARP in WARP',
              subtitle:
                  'A second WARP tunnel inside the first, with its own account. Sites see a different '
                  'address; costs some speed. The second account is made for you through the first tunnel.',
              value: w.double,
              onChanged: (v) => a.change((s) => s.warp.double = v),
            ),
          ],
        ),
        Section(
          title: 'More',
          children: [
            Row2(
              title: 'Protocol',
              subtitle: protocolLabels[w.protocol],
              onTap: () => Shell.go(context, Spot.warpProtocol),
              trailing: const Chevron(),
            ),
            if (!masque)
              Row2(
                title: 'Servers and scanning',
                onTap: () => Shell.go(context, Spot.warpServers),
                trailing: const Chevron(),
              ),
            Row2(title: 'Account', onTap: () => Shell.go(context, Spot.warpAccount), trailing: const Chevron()),
            Row2(
              title: 'Proxy port',
              subtitle: 'SOCKS5 on 127.0.0.1.',
              trailing: Field(
                value: '${w.port}',
                width: 80,
                numeric: true,
                onDone: (v) => a.change((s) => s.warp.port = (int.tryParse(v) ?? 1090).clamp(1024, 65000)),
              ),
            ),
            if (!masque)
              Row2(
                title: 'MTU',
                subtitle: 'Lower it if big pages stall. 1280 is safe almost everywhere.',
                trailing: Field(
                  value: '${w.mtu}',
                  width: 80,
                  numeric: true,
                  onDone: (v) => a.change((s) => s.warp.mtu = (int.tryParse(v) ?? 1280).clamp(1100, 1420)),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
