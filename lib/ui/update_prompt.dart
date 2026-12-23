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

import '../core/app_state.dart';
import '../core/updates.dart';
import 'theme.dart';

/// Asks about a bigger update. Small ones (only the last number changes) never come here.
class UpdatePrompt extends StatelessWidget {
  final String version;
  const UpdatePrompt(this.version, {super.key});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    if (!a.installing && a.updatePrompt == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) Navigator.of(context).pop();
      });
    }
    return AlertDialog(
      title: Text('OpenAir $version is available'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: a.installing
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(a.installLine),
                  const SizedBox(height: 14),
                  LinearProgressIndicator(minHeight: 2, color: p.accent),
                ],
              )
            : Text(
                Platform.isAndroid
                    ? 'You have $appVersion. Update downloads the new version; open it to install. '
                          'Your settings stay as they are.'
                    : 'You have $appVersion. Update downloads the new version and restarts OpenAir. '
                          'Your settings stay as they are.',
                style: TextStyle(color: p.muted, height: 1.5),
              ),
      ),
      actions: a.installing
          ? null
          : [
              TextButton(onPressed: () => a.dismissUpdate(skip: true), child: const Text('Skip this version')),
              TextButton(onPressed: () => a.dismissUpdate(skip: false), child: const Text('Remind me later')),
              FilledButton(onPressed: a.installUpdate, child: const Text('Update')),
            ],
    );
  }
}
