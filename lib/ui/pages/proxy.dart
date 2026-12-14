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

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:openair_engine/openair_engine.dart' show ProxySettings;

import '../../core/app_state.dart';
import '../theme.dart';
import '../widgets.dart';

final _methods = {
  if (ProxySettings.canFake) 'auto': 'Automatic',
  if (ProxySettings.canFake) 'fake': 'Send a decoy first',
  'tlsrec': 'Split the TLS record',
  'tlsrec_split': 'Split the record and the packet',
  'tlsrec_disorder': 'Split the record, send out of order',
  'split': 'Split the packet',
  'disorder': 'Send out of order',
  'custom': 'Custom ByeDPI options',
};

class ProxyPage extends StatelessWidget {
  const ProxyPage({super.key});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final x = a.settings.unblock.proxy;
    final args = ['-i', '127.0.0.1', '-p', '${x.port}', ...x.desyncArgs()];
    // OpenAir's own core (openair-divert) is doing the work, not a ciadpi command line
    final ownCore = a.proxy['everyProgram'] == true || (Platform.isMacOS && (x.method == 'auto' || x.method == 'fake'));
    return PageBody(
      title: 'Split proxy',
      lead:
          'A local proxy (ByeDPI) that disguises the first message of each secure connection, which is where '
          'filters look for the site name.',
      trailing: Toggle(
        x.enabled,
        a.settings.unblock.enabled ? (v) => a.change((s) => s.unblock.proxy.enabled = v) : null,
      ),
      children: [
        Section(
          children: [
            Row2(
              title: 'Status',
              below: StatusLine(
                x.enabled && a.settings.unblock.enabled ? '${a.proxy['state']}' : 'off',
                x.enabled && a.settings.unblock.enabled ? '${a.proxy['note']}' : 'Off',
              ),
            ),
          ],
        ),
        Section(
          title: 'Method',
          footer: Platform.isMacOS
              ? 'Automatic sends a decoy, then the real first message in two pieces. A decoy is a harmless first '
                    'message that only travels a few hops: the filter reads it, the site never gets it.'
              : 'Automatic splits the TLS record, and where a server refuses that or the filter still '
                    'cuts in, it tries again with a decoy. A decoy is a harmless first message that only '
                    'travels a few hops: the filter reads it, the site never gets it. Chat and game servers '
                    'need it, but on its own it is less dependable when many connections open at once.',
          children: [
            ChoiceRow<String>(
              title: 'How to split',
              value: x.method,
              options: _methods,
              onChanged: (v) => a.change((s) => s.unblock.proxy.method = v),
            ),
            if (x.method == 'fake' || x.method == 'auto')
              Row2(
                title: 'How far the decoy travels',
                subtitle: 'In network hops. It has to pass the filter but stop before the site. 4 suits most networks.',
                trailing: Field(
                  value: '${x.fakeTtl}',
                  width: 70,
                  numeric: true,
                  onDone: (v) => a.change((s) => s.unblock.proxy.fakeTtl = (int.tryParse(v) ?? 4).clamp(1, 64)),
                ),
              ),
            if (!const ['custom', 'fake', 'auto'].contains(x.method))
              Row2(
                title: 'Where to split',
                subtitle: 'Byte position in the first message. 1 works on most filters.',
                trailing: Field(
                  value: '${x.position}',
                  width: 70,
                  numeric: true,
                  onDone: (v) => a.change((s) => s.unblock.proxy.position = int.tryParse(v) ?? 1),
                ),
              ),
            if (x.method == 'custom')
              Row2(
                title: 'ByeDPI options',
                subtitle: 'Passed to ciadpi as they are, after the listen address. See ByeDPI\'s README.',
                below: Field(
                  value: x.customArgs,
                  width: double.infinity,
                  mono: true,
                  hint: '-r 1 -s 1 -A torst -d 1',
                  onDone: (v) => a.change((s) => s.unblock.proxy.customArgs = v),
                ),
              ),
            if (!const ['custom', 'fake', 'auto'].contains(x.method))
              SwitchRow(
                title: 'Retry after a reset',
                subtitle: 'When the filter cuts a connection, try again once with the same trick.',
                value: x.autoRetry,
                onChanged: (v) => a.change((s) => s.unblock.proxy.autoRetry = v),
              ),
          ],
        ),
        Section(
          title: 'Proxy',
          children: [
            Row2(
              title: 'Port',
              subtitle: 'SOCKS5 on 127.0.0.1.',
              trailing: Field(
                value: '${x.port}',
                width: 80,
                numeric: true,
                onDone: (v) => a.change((s) => s.unblock.proxy.port = (int.tryParse(v) ?? 1080).clamp(1024, 65000)),
              ),
            ),
            if (!ownCore)
              Row2(
                title: 'Command',
                below: SelectableText('ciadpi ${args.join(' ')}', style: mono(context, color: p.muted)),
              ),
          ],
        ),
      ],
    );
  }
}
