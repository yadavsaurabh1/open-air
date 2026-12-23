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

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'core/android_tiles.dart';
import 'core/app_state.dart';
import 'core/desktop.dart';
import 'core/host.dart';
import 'ui/shell.dart';
import 'ui/theme.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final app = AppState(EngineHost.forPlatform());
  await app.loadPrefs();
  if (isDesktop) {
    // --background: restarted by an update while the window was closed
    final hidden = (args.contains('--hidden') && app.prefs.startHidden) || args.contains('--background');
    await DesktopShell(app).start(hidden: hidden);
    await applyLaunchAtLogin(app.prefs.startAtLogin && !kDebugMode);
  }
  runApp(OpenAir(app));
  await app.start();
  if (Platform.isAndroid) AndroidTiles(app).start();
}

class OpenAir extends StatefulWidget {
  final AppState app;
  const OpenAir(this.app, {super.key});

  @override
  State<OpenAir> createState() => _OpenAirState();
}

class _OpenAirState extends State<OpenAir> {
  late ThemeData _light, _dark;
  int? _accent;
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _build();
    if (phone) {
      _loadAccent();
      // poll slowly while nobody is looking; the wallpaper may have changed while we were away
      _life = AppLifecycleListener(
        onPause: () => widget.app.setWindowVisible(false),
        onResume: () {
          widget.app.setWindowVisible(true);
          _loadAccent();
        },
      );
    }
  }

  @override
  void dispose() {
    if (phone) _life.dispose();
    super.dispose();
  }

  Future<void> _loadAccent() async {
    final accent = await AndroidHost.channel.invokeMethod<int>('accent');
    if (accent == _accent || !mounted) return;
    setState(() {
      _accent = accent;
      _build();
    });
  }

  void _build() {
    final accent = _accent == null ? null : Color(_accent!);
    _light = phone ? buildPhoneTheme(Brightness.light, accent) : buildTheme(Brightness.light);
    _dark = phone ? buildPhoneTheme(Brightness.dark, accent) : buildTheme(Brightness.dark);
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    return AppScope(
      state: app,
      child: ListenableBuilder(
        listenable: app,
        builder: (context, _) => MaterialApp(
          title: 'OpenAir',
          debugShowCheckedModeBanner: false,
          theme: _light,
          darkTheme: _dark,
          themeMode: switch (app.prefs.theme) {
            'light' => ThemeMode.light,
            'dark' => ThemeMode.dark,
            _ => ThemeMode.system,
          },
          home: const Shell(),
        ),
      ),
    );
  }
}
