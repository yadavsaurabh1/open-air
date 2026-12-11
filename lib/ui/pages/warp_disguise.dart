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
import 'package:openair_engine/openair_engine.dart';

import '../../core/app_state.dart';
import '../theme.dart';
import '../widgets.dart';

const _about = {
  'awg': 'Four random packets before the handshake, as AmneziaWG sends. Worked first on our test network.',
  'awg-quic': 'One packet shaped like the start of a QUIC connection, then junk.',
  'awg-dns': 'One packet shaped like a DNS query for google.com, then junk.',
  'xray-random': 'Five tiny random packets, as Xray\'s WARP noise.',
  'quic': 'Real QUIC Initial packets with a TLS hello for www.google.com.',
  'dns-google': 'DNS queries for google.com (A, AAAA, HTTPS), then junk.',
  'dns-cloudflare': 'DNS queries for cloudflare.com, then junk.',
  'dns-www-cloudflare': 'DNS queries for www.cloudflare.com, then junk.',
  'quic-mimic': 'A recorded QUIC Initial and a short-header packet, then junk.',
  'sip': 'A SIP call invite and its reply, then junk.',
  'stun': 'STUN binding requests, as video calls send, then junk.',
  'knocker': 'A few small packets with a QUIC-like header (Hiddify\'s old default).',
  'none': 'Plain WireGuard. Many filters block it.',
  'custom': 'Your own packets and junk, below.',
};

class WarpDisguisePage extends StatelessWidget {
  const WarpDisguisePage({super.key});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final w = a.settings.warp;
    final inUse = a.warp['disguise'] as String?;
    final names = [...noisePresets.keys, 'custom'];
    return PageBody(
      title: 'Disguise',
      lead:
          'Packets sent just before the WireGuard handshake so the filter files the connection under something '
          'harmless. Cloudflare ignores them. The presets are the ones AmneziaWG, Xray and Hiddify use.',
      children: [
        Section(
          children: [
            SwitchRow(
              title: 'Try the others if this one fails',
              subtitle: 'When no server answers, go through every preset until one gets a reply.',
              value: w.searchDisguise,
              onChanged: (v) => a.change((s) => s.warp.searchDisguise = v),
            ),
            if (inUse != null && inUse != w.disguise)
              Row2(title: 'In use right now', trailing: Text(noiseLabels[inUse] ?? inUse)),
          ],
        ),
        Section(
          title: 'Preset',
          children: [
            for (final n in names)
              Row2(
                title: noiseLabels[n] ?? 'Custom',
                subtitle: _about[n],
                leading: Icon(
                  w.disguise == n ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                  size: 18,
                  color: w.disguise == n ? p.accent : p.muted,
                ),
                trailing: inUse == n ? Text('in use', style: TextStyle(fontSize: 12, color: p.good)) : null,
                onTap: () => a.change((s) => s.warp.disguise = n),
              ),
          ],
        ),
        if (w.disguise == 'custom') ...[
          Section(
            title: 'Custom packets',
            footer:
                'One packet per line, in AmneziaWG\'s I1–I5 format: <b 0xHEX> bytes, <r N> random bytes, '
                '<rc N> letters, <rd N> digits, <t> time, <qi host> a QUIC Initial.',
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: Field(
                  value: w.customPackets.join('\n'),
                  width: double.infinity,
                  maxLines: 6,
                  mono: true,
                  hint: '<r 2><b 0x0100000100000000000106676f6f676c6503636f6d0000010001>',
                  onDone: (v) => a.change(
                    (s) =>
                        s.warp.customPackets = v.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList(),
                  ),
                ),
              ),
            ],
          ),
          Section(
            title: 'Custom junk',
            footer: 'Ranges like 40-70 or single numbers. Delay is in milliseconds, after each packet.',
            children: [
              ChoiceRow<String>(
                title: 'Kind',
                value: w.customMode,
                options: const {'raw': 'Random bytes', 'knocker': 'QUIC-like header', 'quic': 'Real QUIC Initials'},
                onChanged: (v) => a.change((s) => s.warp.customMode = v),
              ),
              Row2(
                title: 'How many',
                trailing: Field(
                  value: w.customCount,
                  width: 90,
                  onDone: (v) => a.change((s) => s.warp.customCount = v.trim()),
                ),
              ),
              if (w.customMode != 'quic')
                Row2(
                  title: 'Size (bytes)',
                  trailing: Field(
                    value: w.customSize,
                    width: 90,
                    onDone: (v) => a.change((s) => s.warp.customSize = v.trim()),
                  ),
                ),
              Row2(
                title: 'Delay (ms)',
                trailing: Field(
                  value: w.customDelay,
                  width: 90,
                  onDone: (v) => a.change((s) => s.warp.customDelay = v.trim()),
                ),
              ),
              if (w.customMode == 'quic')
                Row2(
                  title: 'QUIC site name',
                  trailing: Field(
                    value: w.customSni,
                    width: 190,
                    onDone: (v) => a.change((s) => s.warp.customSni = v.trim()),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}
