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

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_state.dart';
import '../theme.dart';
import '../widgets.dart';

class WarpAccountPage extends StatefulWidget {
  const WarpAccountPage({super.key});

  @override
  State<WarpAccountPage> createState() => _WarpAccountPageState();
}

class _WarpAccountPageState extends State<WarpAccountPage> {
  Future<void> _import(AppState a, {bool exit = false}) async {
    final text = await showDialog<String>(context: context, builder: (_) => const _ImportDialog());
    if (text == null || text.trim().isEmpty) return;
    await a.run('/warp/import', {'conf': text, 'exit': exit}, 'Profile imported');
  }

  Future<void> _remove(AppState a, {bool exit = false, bool masque = false}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(
          masque
              ? 'Remove the MASQUE device?'
              : exit
              ? 'Remove the second account?'
              : 'Remove this WARP account?',
        ),
        content: const Text('OpenAir forgets the keys. Cloudflare keeps the device until it expires.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok == true) await a.run('/warp/remove', {'exit': exit, 'masque': masque}, 'Account removed');
  }

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final acc = a.warp['account'] as Map?;
    final exit = a.warp['exitAccount'] as Map?;
    final masque = a.warp['masqueAccount'] as Map?;
    return PageBody(
      title: 'Account',
      lead:
          'WARP needs a free device account from Cloudflare. OpenAir makes one for you, or uses a WireGuard '
          'profile you already have from another WARP app.',
      children: [
        if (acc == null)
          const Note(
            'Registering usually works even on filtered networks: OpenAir tries directly, then through the split '
            'proxy. If your network blocks it anyway, connect once to another network (a phone hotspot is fine), '
            'register, and switch back. The account keeps working on the filtered network.',
          ),
        Section(
          title: 'Main account',
          children: acc == null
              ? [
                  Row2(
                    title: 'No account yet',
                    trailing: Wrap(
                      spacing: 8,
                      children: [
                        OutlinedButton(onPressed: () => _import(a), child: const Text('Import profile…')),
                        FilledButton(
                          onPressed: a.registering || !a.online ? null : () => a.register(),
                          child: Text(a.registering ? 'Registering…' : 'Register'),
                        ),
                      ],
                    ),
                  ),
                ]
              : [
                  Row2(
                    title: 'Device',
                    trailing: SelectableText('${acc['id']}', style: mono(context, color: p.muted)),
                  ),
                  Row2(
                    title: 'Tunnel address',
                    trailing: SelectableText('${acc['v4']}', style: mono(context)),
                  ),
                  if ('${acc['v6'] ?? ''}'.isNotEmpty)
                    Row2(
                      title: 'IPv6',
                      trailing: SelectableText('${acc['v6']}', style: mono(context, size: 11.5)),
                    ),
                  if (acc['created'] != null) Row2(title: 'Made', trailing: Text('${acc['created']}'.split('T').first)),
                  Row2(
                    title: 'Change account',
                    below: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton(onPressed: () => _import(a), child: const Text('Import…')),
                        OutlinedButton(
                          onPressed: a.registering || !a.online ? null : () => a.register(),
                          child: Text(a.registering ? 'Registering…' : 'New account'),
                        ),
                        TextButton(
                          onPressed: () => _remove(a),
                          child: Text('Remove', style: TextStyle(color: p.bad)),
                        ),
                      ],
                    ),
                  ),
                ],
        ),
        Section(
          title: 'Second account (WARP in WARP)',
          footer: 'Made automatically the first time you turn on WARP in WARP.',
          children: exit == null
              ? [
                  Row2(
                    title: 'None',
                    trailing: Wrap(
                      spacing: 8,
                      children: [
                        OutlinedButton(onPressed: () => _import(a, exit: true), child: const Text('Import…')),
                        OutlinedButton(
                          onPressed: a.registering || !a.online ? null : () => a.register(exit: true),
                          child: Text(a.registering ? 'Registering…' : 'Register'),
                        ),
                      ],
                    ),
                  ),
                ]
              : [
                  Row2(
                    title: 'Device',
                    trailing: SelectableText('${exit['id']}', style: mono(context, color: p.muted)),
                  ),
                  Row2(
                    title: 'Remove',
                    trailing: TextButton(
                      onPressed: () => _remove(a, exit: true),
                      child: Text('Remove', style: TextStyle(color: p.bad)),
                    ),
                  ),
                ],
        ),
        if (a.warp['masqueAvailable'] == true)
          Section(
            title: 'MASQUE device',
            footer:
                'MASQUE uses a device of its own, with a different kind of key. OpenAir registers it the first '
                'time WARP connects over MASQUE.',
            children: masque == null
                ? [const Row2(title: 'None yet')]
                : [
                    Row2(
                      title: 'Device',
                      trailing: SelectableText('${masque['id']}', style: mono(context, color: p.muted)),
                    ),
                    Row2(
                      title: 'Tunnel address',
                      trailing: SelectableText('${masque['v4']}', style: mono(context)),
                    ),
                    Row2(
                      title: 'Remove',
                      subtitle: 'The next MASQUE connection registers a new one.',
                      trailing: TextButton(
                        onPressed: () => _remove(a, masque: true),
                        child: Text('Remove', style: TextStyle(color: p.bad)),
                      ),
                    ),
                  ],
          ),
      ],
    );
  }
}

class _ImportDialog extends StatefulWidget {
  const _ImportDialog();

  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog> {
  final _c = TextEditingController();

  Future<void> _pick() async {
    final f = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'WireGuard profile', extensions: ['conf']),
      ],
    );
    if (f != null) _c.text = await f.readAsString();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Import a WireGuard profile'),
    content: SizedBox(
      width: 480,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Paste a WARP profile (from wgcf, Hiddify or the 1.1.1.1 app\'s export), or open the file.'),
          const SizedBox(height: 12),
          TextField(
            controller: _c,
            maxLines: 9,
            style: mono(context, size: 12),
            decoration: const InputDecoration(hintText: '[Interface]\nPrivateKey = …\nAddress = 172.16.0.2/32\n…'),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: _pick, child: const Text('Open file…')),
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: () => Navigator.pop(context, _c.text), child: const Text('Import')),
    ],
  );
}
