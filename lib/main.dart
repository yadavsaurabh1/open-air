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
  await app.start();
  if (Platform.isAndroid) AndroidTiles(app).start();
  if (isDesktop) {
    await DesktopShell(app).start(hidden: args.contains('--hidden') && app.prefs.startHidden);
    await applyLaunchAtLogin(app.prefs.startAtLogin && !kDebugMode);
  }
  runApp(OpenAir(app));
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
      // the wallpaper may have changed while we were away
      _life = AppLifecycleListener(onResume: _loadAccent);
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
