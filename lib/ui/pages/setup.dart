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
      _ => ('Starting…', ''),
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
