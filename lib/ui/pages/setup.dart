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
import '../logo.dart';
import '../theme.dart';

class SetupPage extends StatelessWidget {
  const SetupPage({super.key});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final (title, body) = switch (a.phase) {
      Phase.needsSetup => (
        'One more step',
        'OpenAir runs a small background service that keeps Unblock and WARP working when the window is closed. '
            'Installing it asks for administrator permission once, because it changes network settings.',
      ),
      Phase.failed => ('Could not start', a.problem ?? ''),
      _ => (a.installing ? a.installLine : a.startLine, ''),
    };
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Logo(size: 52, tile: true),
                const SizedBox(height: 20),
                Text(title, style: Theme.of(context).textTheme.titleLarge),
                if (body.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(body, style: TextStyle(color: p.muted, height: 1.5)),
                ],
                if (a.phase == Phase.needsSetup && a.problem != null) ...[
                  const SizedBox(height: 12),
                  Text(a.problem!, style: TextStyle(color: p.bad, fontSize: 13)),
                ],
                const SizedBox(height: 22),
                if (a.phase == Phase.needsSetup)
                  FilledButton(
                    onPressed: a.busySetup ? null : a.setUp,
                    child: Text(a.busySetup ? 'Installing…' : a.host.setUpLabel),
                  ),
                if (a.phase == Phase.failed) OutlinedButton(onPressed: a.start, child: const Text('Try again')),
                if (a.phase == Phase.starting)
                  SizedBox(width: 120, child: LinearProgressIndicator(minHeight: 2, color: p.accent)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
