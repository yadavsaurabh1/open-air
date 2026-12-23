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
import '../widgets.dart';

const _resolvers = {
  'cloudflare': ('Cloudflare', '1.1.1.1 and 1.0.0.1'),
  'google': ('Google', '8.8.8.8 and 8.8.4.4'),
  'quad9': ('Quad9', '9.9.9.9'),
  'custom': ('Your own', 'Any DNS-over-HTTPS address'),
};

class DnsPage extends StatelessWidget {
  const DnsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final d = a.settings.unblock.dns;
    final on = d.enabled && a.settings.unblock.enabled;
    return PageBody(
      title: 'DNS fix',
      lead:
          'Asks for addresses over encrypted DNS, so the network cannot change the answers, then checks '
          'whether the network blocks the address itself and swaps in one that works.',
      trailing: Toggle(
        d.enabled,
        a.settings.unblock.enabled ? (v) => a.change((s) => s.unblock.dns.enabled = v) : null,
      ),
      children: [
        Section(
          children: [
            StatusRow(Icons.dns_rounded, on ? '${a.dns['state']}' : 'off', on ? '${a.dns['note'] ?? ''}' : 'Off'),
            if (on)
              Row2(
                title: 'Answers given',
                subtitle: 'Since the engine started',
                trailing: Text('${a.dns['answered'] ?? 0}'),
              ),
          ],
        ),
        Section(
          title: 'Ask',
          footer: 'Tried in order. If one does not answer, the next one does.',
          children: [
            for (final e in _resolvers.entries)
              Row2(
                title: e.value.$1,
                subtitle: e.value.$2,
                trailing: Checkbox(
                  value: d.resolvers.contains(e.key),
                  onChanged: (v) => a.change((s) {
                    final r = s.unblock.dns.resolvers;
                    v == true ? r.add(e.key) : r.remove(e.key);
                    if (r.isEmpty) r.add('cloudflare');
                  }),
                ),
                below: e.key == 'custom' && d.resolvers.contains('custom')
                    ? Field(
                        value: d.customUrl,
                        width: double.infinity,
                        mono: true,
                        hint: 'https://dns.example/dns-query',
                        onDone: (v) => a.change((s) => s.unblock.dns.customUrl = v.trim()),
                      )
                    : null,
              ),
          ],
        ),
        Section(
          title: 'Fixing',
          children: [
            SwitchRow(
              title: 'Swap blocked addresses',
              subtitle:
                  'When the network blocks a site\'s address, answer with another address of the same site that works.',
              value: d.fixAddresses,
              onChanged: (v) => a.change((s) => s.unblock.dns.fixAddresses = v),
            ),
            SwitchRow(
              title: 'Cloudflare fallback',
              subtitle:
                  'For sites behind Cloudflare whose every address is blocked, use a Cloudflare address that is not.',
              value: d.cloudflareFallback,
              onChanged: (v) => a.change((s) => s.unblock.dns.cloudflareFallback = v),
            ),
            Row2(
              title: 'Forget saved answers',
              subtitle: 'Answers are kept for up to five minutes.',
              trailing: OutlinedButton(
                onPressed: on ? () => a.run('/dns/clear', null, 'DNS answers cleared') : null,
                child: const Text('Clear'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
