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

import '../../core/app_state.dart';
import '../../core/desktop.dart';
import '../widgets.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final desktop = Platform.isMacOS || Platform.isWindows || Platform.isLinux;
    final mac = Platform.isMacOS;
    return PageBody(
      title: 'Settings',
      children: [
        Section(
          title: 'Appearance',
          children: [
            ChoiceRow<String>(
              title: 'Theme',
              value: a.prefs.theme,
              options: const {'system': 'Match the system', 'light': 'Light', 'dark': 'Dark'},
              onChanged: (v) => a.savePrefs((p) => p.theme = v),
            ),
          ],
        ),
        if (desktop)
          Section(
            title: 'Running in the background',
            footer: mac
                ? 'Closing the window keeps OpenAir in the menu bar. The engine is a system service, so Unblock '
                      'and WARP keep working even after you quit the app.'
                : 'Closing the window keeps OpenAir in the system tray. The engine is a background service, so '
                      'Unblock and WARP keep working even after you quit the app.',
            children: [
              SwitchRow(
                title: 'Open at login',
                value: a.prefs.startAtLogin,
                onChanged: (v) async {
                  await a.savePrefs((p) => p.startAtLogin = v);
                  await applyLaunchAtLogin(v);
                },
              ),
              SwitchRow(
                title: 'Start in the ${mac ? 'menu bar' : 'tray'}',
                subtitle: 'Don\'t show the window when opened at login.',
                value: a.prefs.startHidden,
                onChanged: (v) => a.savePrefs((p) => p.startHidden = v),
              ),
              if (a.host.runsInBackground)
                SwitchRow(
                  title: 'Turn everything off when quitting',
                  value: a.prefs.turnOffOnQuit,
                  onChanged: (v) => a.savePrefs((p) => p.turnOffOnQuit = v),
                ),
            ],
          ),
        Section(
          title: 'Network',
          children: [
            Row2(
              title: 'Restore network settings now',
              subtitle: 'If something was left behind after a crash, this puts the proxy and DNS back.',
              trailing: OutlinedButton(
                onPressed: () => a.run('/restore', null, 'Network settings restored'),
                child: const Text('Restore'),
              ),
            ),
          ],
        ),
        if (desktop)
          Section(
            title: 'Background service',
            footer: switch (a.platform) {
              'macos' =>
                'Installed in /Library/Application Support/OpenAir. It runs as administrator to answer DNS on '
                    'port 53, change network settings and carry WARP for the whole Mac.',
              'windows' =>
                'A scheduled task, "OpenAir Engine", that starts at sign-in as administrator. It needs that to '
                    'change network settings and carry WARP for the whole PC.',
              _ =>
                'A root service, openair-engine, installed in /opt/openair. It needs root to change DNS, '
                    'disguise every program\'s packets and carry WARP for the whole PC.',
            },
            children: [
              Row2(
                title: 'Reinstall',
                subtitle: 'Use after updating OpenAir if something misbehaves.',
                trailing: OutlinedButton(
                  onPressed: a.busySetup ? null : a.reinstall,
                  child: Text(a.busySetup ? 'Reinstalling…' : 'Reinstall'),
                ),
              ),
              Row2(
                title: 'Uninstall',
                subtitle: 'Stops everything, restores network settings and removes the service.',
                trailing: OutlinedButton(
                  onPressed: () async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (c) => AlertDialog(
                        title: const Text('Uninstall the background service?'),
                        content: const Text(
                          'Unblock and WARP stop and your network settings go back to how they were. '
                          'OpenAir asks to install it again the next time you open it.',
                        ),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Uninstall')),
                        ],
                      ),
                    );
                    if (ok == true) a.removeService();
                  },
                  child: const Text('Uninstall'),
                ),
              ),
            ],
          ),
        Section(
          title: 'Engine',
          children: [
            Row2(title: 'Version', trailing: Text('${a.raw['version'] ?? '?'}')),
            Row2(title: 'Runs on', trailing: Text(a.platform)),
          ],
        ),
      ],
    );
  }
}
