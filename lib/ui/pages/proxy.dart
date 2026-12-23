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

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:openair_engine/openair_engine.dart' show ProxySettings, Settings;

import '../../core/app_state.dart';
import '../status.dart';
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
            StatusRow(
              Icons.call_split_rounded,
              x.enabled && a.settings.unblock.enabled ? '${a.proxy['state']}' : 'off',
              x.enabled && a.settings.unblock.enabled ? '${a.proxy['note'] ?? ''}' : 'Off',
            ),
          ],
        ),
        Section(
          title: 'Method',
          footer: Platform.isMacOS
              ? 'Automatic sends a decoy, then the real first message in two pieces. A decoy is a harmless first '
                    'message that only travels a few hops: the filter reads it, the site never gets it.'
              : 'Automatic sends a decoy ahead of each connection and tries again if the filter still cuts '
                    'in. A decoy is a harmless first message that only travels a few hops: the filter reads '
                    'it, the site never gets it.',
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
        if (Platform.isMacOS && (x.method == 'auto' || x.method == 'fake') && a.settings.mode != 'warp')
          Section(
            title: 'Programs that ignore the system proxy',
            footer:
                'Most games and some apps ignore the system proxy. With this on, a tunnel carries every program '
                'through Unblock, and games over UDP get a disguise too. Everything takes one more hop inside '
                'this Mac, so leave it off if browsers are all you need.',
            children: [
              SwitchRow(
                title: 'Cover every program',
                subtitle: !a.settings.unblock.everyProgram
                    ? 'Off: only programs that follow the system proxy use Unblock.'
                    : a.proxy['everyProgram'] == true
                    ? 'On. Every program on this Mac goes through Unblock.'
                    : '${a.proxy['everyProgramNote'] ?? ''}'.isNotEmpty
                    ? '${a.proxy['everyProgramNote']}'
                    : 'On. Starts when you connect.',
                value: a.settings.unblock.everyProgram,
                onChanged: (v) => a.change((s) => s.unblock.everyProgram = v),
              ),
            ],
          ),
        if (Settings.backupAvailable && ownCore && a.settings.mode != 'warp')
          Section(
            title: 'When Unblock can\'t open something',
            footer:
                'Each connection tries Unblock first. If the filter stops it, the same request goes through WARP '
                'instead, and that place uses WARP for the next half hour. What Unblock opens is not affected.'
                '${Platform.isWindows ? ' On this PC that covers every program, games and launchers too. A server that never answers moves to WARP '
                    'about 3 seconds in. Game traffic over UDP, such as matches and voice audio, stays on Unblock.' : ''}'
                '${Platform.isLinux ? ' On this PC that covers every program, games and launchers too. When a server never answers, the program\'s '
                    'next try goes through WARP. Game traffic over UDP, such as matches and voice audio, stays on Unblock.' : ''}',
            children: [
              SwitchRow(
                title: 'Send it through WARP',
                subtitle: _fallbackLine(a),
                value: a.settings.mode == 'backup',
                onChanged: (v) => a.change((s) => s.setMode(v ? 'backup' : 'unblock')),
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

String _fallbackLine(AppState a) {
  if (a.settings.mode != 'backup') return 'Off: what Unblock can\'t open stays blocked.';
  if (!a.settings.unblock.enabled) return 'On. WARP starts in the background when you connect.';
  return '${backupLine(a)}.';
}
