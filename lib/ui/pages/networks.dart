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
import '../motion.dart';
import '../shell.dart';
import '../theme.dart';
import '../widgets.dart';

IconData networkIcon(String kind) => switch (kind) {
  'cable' => Icons.settings_ethernet_rounded,
  'mobile' => Icons.signal_cellular_alt_rounded,
  _ => Icons.wifi_rounded,
};

/// Connect on the networks that need it and stay off on the others.
class NetworksPage extends StatelessWidget {
  const NetworksPage({super.key});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final auto = a.settings.auto;
    final here = a.raw['here'] is Map ? KnownNetwork.fromJson(a.raw['here']) : null;
    final note = '${a.raw['autoNote'] ?? ''}';
    final nets = auto.networks;
    final options = {
      'default': 'Like a new network',
      for (final e in AutoSettings.actions.entries) e.key: e.value,
    };

    Widget net(int i) {
      final n = nets[i];
      final now = here != null && n.same(here);
      return Appear(
        key: ValueKey('${n.kind} ${n.ssid} ${n.gateway} ${n.mac} ${n.domain}'),
        child: Row2(
          leading: Icon(networkIcon(n.kind), size: phone ? 24 : 20, color: now ? p.accent : p.muted),
          title: n.label,
          subtitle: now ? 'You are here' : [if (n.name.isNotEmpty) ...[n.domain, n.gateway].where((x) => x.isNotEmpty)].join(' · '),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Choice<String>(
                value: n.action,
                options: options,
                onChanged: (v) {
                  a.change((s) => s.auto.networks[i].action = v);
                  if (now) a.run('/auto/now');
                },
              ),
              PopupMenuButton<String>(
                tooltip: 'More',
                icon: Icon(Icons.more_vert_rounded, size: phone ? 22 : 17, color: p.muted),
                onSelected: (v) async {
                  if (v == 'forget') return a.change((s) => s.auto.networks.removeAt(i));
                  final name = await _askName(context, n.label);
                  if (name != null) a.change((s) => s.auto.networks[i].name = name);
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'name', child: Text('Rename')),
                  PopupMenuItem(value: 'forget', child: Text('Forget')),
                ],
              ),
            ],
          ),
        ),
      );
    }

    return PageBody(
      title: Spot.networks.label,
      back: Shell.back(context, Spot.networks),
      lead:
          'On at campus, off at home or on a hotspot, by itself. It decides when you join a network. Whatever you '
          'switch by hand after that stays until the next one.',
      children: [
        Section(
          footer: a.platform == 'android'
              ? 'Android only lets this work while OpenAir is running. When a network turned it off, open OpenAir once on the next.'
              : null,
          children: [
            SwitchRow(
              title: 'Connect and disconnect by itself',
              value: auto.enabled,
              onChanged: (v) async {
                await a.change((s) => s.auto.enabled = v);
                if (v) a.run('/auto/now');
              },
            ),
            if (auto.enabled)
              ChoiceRow<String>(
                title: 'On a new network',
                subtitle: auto.unknown == 'check' ? 'Tries a few sites campus networks often block.' : null,
                value: auto.unknown,
                options: AutoSettings.actions,
                onChanged: (v) => a.change((s) => s.auto.unknown = v),
              ),
            if (auto.enabled && note.isNotEmpty)
              Row2(
                title: 'Last decision',
                subtitle: note,
                trailing: OutlinedButton(
                  onPressed: a.online ? () => a.run('/auto/now') : null,
                  child: const Text('Decide again'),
                ),
              ),
          ],
        ),
        if (auto.enabled)
          Section(
            title: 'Networks you have used',
            footer: nets.isEmpty
                ? null
                : 'OpenAir tells them apart by their router, since a Wi-Fi\'s name would need the location permission. '
                      'The list stays on this device.',
            children: [
              if (nets.isEmpty)
                const Row2(title: 'None yet', subtitle: 'The next one you join shows up here.')
              else
                for (var i = 0; i < nets.length; i++) net(i),
            ],
          ),
      ],
    );
  }
}

Future<String?> _askName(BuildContext context, String now) {
  final c = TextEditingController(text: now);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Name this network'),
      content: TextField(controller: c, autofocus: true, maxLength: 40, onSubmitted: (v) => Navigator.pop(context, v.trim())),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, c.text.trim()), child: const Text('Save')),
      ],
    ),
  );
}
