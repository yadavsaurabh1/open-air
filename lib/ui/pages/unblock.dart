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

import '../../core/app_state.dart';
import '../shell.dart';
import '../status.dart';
import '../widgets.dart';

String deviceName(AppState a) => switch (a.platform) {
  'macos' => 'this Mac',
  'windows' => 'this PC',
  'android' => 'this phone',
  _ => 'this computer',
};

class UnblockPage extends StatelessWidget {
  const UnblockPage({super.key});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final u = a.settings.unblock;
    final android = a.platform == 'android';
    return PageBody(
      title: 'Unblock',
      lead:
          'Try this first when a site or app won\'t open on this network. Your traffic still goes straight '
          'to the site, so everything stays as fast as usual and sites see your normal location.',
      trailing: Toggle(u.enabled, (v) => a.change((s) => s.turn(warp: false, on: v))),
      children: [
        Section(
          children: [StatusRow(Icons.lock_open_rounded, unblockState(a), unblockLine(a))],
        ),
        Section(
          title: 'Parts',
          children: [
            Row2(
              title: 'Split proxy',
              subtitle: 'Cuts the first packet of each secure connection so the filter cannot read the site name.',
              trailing: Toggle(u.proxy.enabled, (v) => a.change((s) => s.unblock.proxy.enabled = v)),
              opens: true,
              onTap: () => Shell.go(context, Spot.proxy),
            ),
            Row2(
              title: 'DNS fix',
              subtitle: 'Looks names up over encrypted DNS and swaps addresses the network blocks for ones that work.',
              trailing: Toggle(u.dns.enabled, (v) => a.change((s) => s.unblock.dns.enabled = v)),
              opens: true,
              onTap: () => Shell.go(context, Spot.dns),
            ),
          ],
        ),
        if (android)
          Section(
            footer:
                'Turning Unblock on starts a local VPN that hands every app\'s traffic to the split proxy. '
                'Nothing leaves your phone through a server.',
            children: [
              Row2(
                title: 'Excluded apps',
                subtitle: u.exclude.isEmpty ? 'None' : '${u.exclude.length} skip Unblock',
                trailing: const Chevron(),
                onTap: () => Shell.go(context, Spot.unblockExclude),
              ),
            ],
          )
        else
          Section(
            title: 'Use it for',
            footer: u.applyTo == 'system'
                ? 'Changes the system proxy and DNS while Unblock is on, and puts them back when it goes off.'
                : 'Set a SOCKS5 proxy of 127.0.0.1 port ${u.proxy.port} in the apps you want. '
                      'For DNS, use 127.0.0.1 port ${u.dns.port}.',
            children: [
              ChoiceRow<String>(
                title: 'Applies to',
                value: u.applyTo,
                options: {'system': 'All of ${deviceName(a)}', 'apps': 'Only apps I set up'},
                onChanged: (v) => a.change((s) => s.unblock.applyTo = v),
              ),
            ],
          ),
        if (!android)
          Section(
            title: 'Never through the proxy',
            footer: 'One per line. Local network addresses are here by default so printers and routers keep working.',
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: Field(
                  value: u.bypass.join('\n'),
                  width: double.infinity,
                  maxLines: 8,
                  mono: true,
                  onDone: (v) => a.change(
                    (s) => s.unblock.bypass = v.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList(),
                  ),
                ),
              ),
            ],
          ),
      ],
    );
  }
}
