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
import '../motion.dart';
import '../shell.dart';
import '../status.dart';
import '../theme.dart';
import '../widgets.dart';
import 'unblock.dart' show deviceName;

/// A proxy for the devices around: consoles, TVs, a phone without OpenAir.
class SharePage extends StatelessWidget {
  const SharePage({super.key});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final s = a.settings.share;
    final now = Map<String, dynamic>.from(a.raw['share'] ?? const {});
    final note = '${now['note'] ?? ''}';
    final addresses = [for (final x in now['addresses'] as List? ?? const []) '$x'];
    final asking = [for (final x in now['asking'] as List? ?? const []) '${(x as Map)['ip']}'];
    final used = now['used'] as Map? ?? const {};
    final up = addresses.isNotEmpty;

    Widget copy(String title, String value, [String? subtitle]) => Row2(
      title: title,
      subtitle: subtitle,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: SelectableText(value, style: mono(context, size: phone ? 14 : 13))),
          IconButton(
            tooltip: 'Copy',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.copy_rounded, size: phone ? 20 : 15, color: p.muted),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: value));
              showToast(context, 'Copied');
            },
          ),
        ],
      ),
    );

    return PageBody(
      title: Spot.share.label,
      back: Shell.back(context, Spot.share),
      lead:
          'A console, a TV or another phone on the same network can use ${deviceName(a)}\'s connection, with whatever '
          'mode is on here.',
      children: [
        if (s.enabled && note.isNotEmpty && !up) Note(note, warn: true),
        Section(
          footer: s.enabled ? 'Only devices you allow get through. Everyone else on the network is turned away.' : null,
          children: [
            SwitchRow(title: 'Share this connection', value: s.enabled, onChanged: (v) => a.change((s) => s.share.enabled = v)),
            if (s.enabled && up) ...[
              for (final ip in addresses) copy(addresses.length > 1 ? 'Server ($ip)' : 'Server', ip),
              Row2(
                title: 'Port',
                trailing: Field(
                  value: '${s.port}',
                  width: 90,
                  numeric: true,
                  onDone: (v) => a.change((x) => x.share.port = (int.tryParse(v) ?? 8118).clamp(1024, 65000)),
                ),
              ),
            ],
          ],
        ),
        if (s.enabled && asking.isNotEmpty)
          Section(
            title: 'Asking to use it',
            footer: 'Allow it only if you just set a device up. Look for the same address in that device\'s network settings.',
            children: [
              for (final ip in asking)
                Appear(
                  key: ValueKey(ip),
                  child: Row2(
                    leading: Icon(Icons.devices_other_rounded, size: phone ? 24 : 20, color: p.accent),
                    title: ip,
                    trailing: FilledButton(onPressed: () => a.change((s) => s.share.allowed.add(ip)), child: const Text('Allow')),
                  ),
                ),
            ],
          ),
        if (s.enabled && s.allowed.isNotEmpty)
          Section(
            title: 'Allowed',
            children: [
              for (final ip in s.allowed)
                Appear(
                  key: ValueKey(ip),
                  child: Row2(
                    leading: Icon(Icons.devices_other_rounded, size: phone ? 24 : 20, color: p.muted),
                    title: ip,
                    subtitle: used[ip] is num ? '${dataSize(used[ip])} so far' : 'Nothing yet',
                    trailing: TextButton(
                      onPressed: () => a.change((s) => s.share.allowed.remove(ip)),
                      child: const Text('Remove'),
                    ),
                  ),
                ),
            ],
          ),
        if (s.enabled)
          Section(
            title: 'On the other device',
            footer:
                'Many campus and hostel networks don\'t let devices see each other. If the other device can\'t connect, '
                'put both on a hotspot or a router of your own.',
            children: [
              const Row2(
                title: 'PlayStation and Nintendo Switch',
                subtitle: 'Open the network\'s settings, set Proxy Server to Use, then enter the server and port above.',
              ),
              const Row2(
                title: 'Android phone or TV',
                subtitle: 'In the Wi-Fi network\'s advanced options, set Proxy to Manual and enter the server and port.',
              ),
              if (up)
                copy('iPhone, iPad and Apple TV', 'http://${addresses.first}:${s.port}/proxy.pac', 'In the Wi-Fi\'s Configure Proxy, pick Automatic and enter this.'),
              const Row2(
                title: 'What it can carry',
                subtitle:
                    'Sign-in, stores, downloads and streaming. Online matches usually don\'t follow a proxy, and Xbox has no '
                    'proxy setting at all.',
              ),
            ],
          ),
      ],
    );
  }
}
