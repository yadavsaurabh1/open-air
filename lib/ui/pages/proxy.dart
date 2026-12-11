import 'package:material_ui/material_ui.dart';

import '../../core/app_state.dart';
import '../theme.dart';
import '../widgets.dart';

const _methods = {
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
    return PageBody(
      title: 'Split proxy',
      lead:
          'A local proxy (ByeDPI) that breaks the first message of each secure connection into pieces. '
          'Filters that look for the site name in that message stop seeing it.',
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
          footer:
              'Splitting the TLS record at byte 1 got through the strictest filter we tested about 85% of the '
              'time on the first try. If a site only loads on the second try, turn on retry.',
          children: [
            ChoiceRow<String>(
              title: 'How to split',
              value: x.method,
              options: _methods,
              onChanged: (v) => a.change((s) => s.unblock.proxy.method = v),
            ),
            if (x.method != 'custom')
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
            if (x.method != 'custom')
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
                onDone: (v) => a.change((s) => s.unblock.proxy.port = int.tryParse(v) ?? 1080),
              ),
            ),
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
