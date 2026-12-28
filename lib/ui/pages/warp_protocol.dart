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
import '../theme.dart';
import '../widgets.dart';
import 'warp.dart';

const protocolLabels = {'awg': 'AmneziaWG', 'wireguard': 'WireGuard', 'masque': 'MASQUE'};

const _protocolAbout = {
  'awg':
      'WireGuard with disguise packets sent just before the handshake, so the filter files it under something '
      'harmless. Gets through most filters.',
  'wireguard': 'Plain WireGuard with nothing added. Fine where WireGuard isn\'t blocked, and the quickest to connect.',
  'masque':
      'Cloudflare\'s newer protocol. The tunnel runs inside HTTP/3, or HTTP/2 when UDP is blocked, on port 443, '
      'so it looks like web traffic. It gets a WARP device of its own the first time.',
};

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
  'custom': 'Your own packets and junk, below.',
};

const _groups = [
  ('Random junk', 'Packets of random bytes.', ['awg', 'xray-random', 'knocker']),
  (
    'Looks like QUIC',
    'The start of an HTTP/3 connection, like a browser opening a site.',
    ['awg-quic', 'quic', 'quic-mimic'],
  ),
  (
    'Looks like DNS',
    'Name lookups, which most networks let through.',
    ['awg-dns', 'dns-google', 'dns-cloudflare', 'dns-www-cloudflare'],
  ),
  ('Looks like a call', 'The first packets of a voice or video call.', ['sip', 'stun']),
  ('Your own', 'Packets and junk you write yourself.', ['custom']),
];

/// The protocol in use right now, from what the engine reports.
String? protocolInUse(Map ws) {
  if (ws['state'] != 'on') return null;
  if (ws['transport'] != null) return 'masque';
  return ws['disguise'] == 'none' ? 'wireguard' : 'awg';
}

class WarpProtocolPage extends StatefulWidget {
  const WarpProtocolPage({super.key});

  @override
  State<WarpProtocolPage> createState() => _WarpProtocolPageState();
}

class _WarpProtocolPageState extends State<WarpProtocolPage> {
  Set<String>? _open;

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final w = a.settings.warp;
    final ws = a.warp;
    final inUse = ws['disguise'] as String?;
    final protocol = protocolInUse(ws);
    final masqueOk = ws['masqueAvailable'] != false;
    final open = _open ??= {
      for (final g in _groups)
        if (g.$3.contains(w.disguise)) g.$1,
    };

    Widget radio(bool on) =>
        Icon(on ? Icons.radio_button_checked : Icons.radio_button_unchecked, size: 18, color: on ? p.accent : p.muted);
    final inUseTag = Text('in use', style: TextStyle(fontSize: 12, color: p.good));

    return PageBody(
      title: 'Protocol',
      lead:
          'How OpenAir talks to Cloudflare. Each one gets you the same WARP; they differ in what this network '
          'sees and so in what it can block.',
      children: [
        const WarpStatus(),
        Section(
          children: [
            for (final e in protocolLabels.entries)
              Row2(
                title: e.key == 'awg' ? '${e.value} (recommended)' : e.value,
                subtitle: e.key == 'masque' && !masqueOk ? 'Not available on this device.' : _protocolAbout[e.key],
                leading: radio(w.protocol == e.key),
                trailing: protocol == e.key ? inUseTag : null,
                onTap: e.key == 'masque' && !masqueOk ? null : () => a.change((s) => s.warp.protocol = e.key),
              ),
          ],
        ),
        if (w.protocol == 'masque')
          Section(
            title: 'MASQUE',
            footer:
                'Automatic tries HTTP/3 first, then HTTP/2 over TCP for networks that block UDP or lose packets. '
                'MASQUE has one address, so there are no locations or servers to pick.',
            children: [
              ChoiceRow<String>(
                title: 'Transport',
                value: w.masqueTransport,
                options: const {'auto': 'Automatic', 'h3': 'HTTP/3 (QUIC)', 'h2': 'HTTP/2 (TCP)'},
                onChanged: (v) => a.change((s) => s.warp.masqueTransport = v),
              ),
              if (ws['transport'] != null)
                Row2(title: 'In use right now', trailing: Text(ws['transport'] == 'h2' ? 'HTTP/2' : 'HTTP/3')),
            ],
          ),
        if (w.protocol == 'awg') ...[
          Section(
            children: [
              SwitchRow(
                title: 'Try the others if this one fails',
                subtitle: 'When no server answers, go through every disguise until one gets a reply.',
                value: w.searchDisguise,
                onChanged: (v) => a.change((s) => s.warp.searchDisguise = v),
              ),
              if (inUse != null && inUse != w.disguise)
                Row2(title: 'In use right now', trailing: Text(noiseLabels[inUse] ?? inUse)),
            ],
          ),
          Section(
            title: 'Disguise',
            footer: 'Cloudflare ignores these packets. The presets are the ones AmneziaWG, Xray and Hiddify use.',
            children: [
              for (final g in _groups) ...[
                Row2(
                  title: g.$1,
                  subtitle: g.$3.contains(w.disguise) && !open.contains(g.$1)
                      ? 'Using ${noiseLabels[w.disguise] ?? 'your own'}'
                      : g.$2,
                  trailing: Icon(open.contains(g.$1) ? Icons.expand_less : Icons.expand_more, size: 20, color: p.muted),
                  onTap: () => setState(() => open.contains(g.$1) ? open.remove(g.$1) : open.add(g.$1)),
                ),
                if (open.contains(g.$1))
                  for (final n in g.$3)
                    Row2(
                      title: noiseLabels[n] ?? 'Custom',
                      subtitle: _about[n],
                      leading: Padding(padding: const EdgeInsets.only(left: 14), child: radio(w.disguise == n)),
                      trailing: inUse == n ? inUseTag : null,
                      onTap: () => a.change((s) => s.warp.disguise = n),
                    ),
              ],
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
      ],
    );
  }
}
