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

import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener, WidgetsBinding;
import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:tray_manager/tray_manager.dart' as tray;
import 'package:window_manager/window_manager.dart' as win;

import '../ui/shell.dart';
import '../ui/status.dart';
import 'app_state.dart';

bool get isDesktop => Platform.isMacOS || Platform.isWindows || Platform.isLinux;

Future<void> applyLaunchAtLogin(bool on) async {
  if (!isDesktop || !LaunchAtLogin.isSupported()) return;
  final login = LaunchAtLogin.createWithIdAndDisplayName('app.openair', 'OpenAir');
  if (login == null) return;
  // inside an AppImage the executable sits on a mount that changes every run
  login.setProgram(Platform.environment['APPIMAGE'] ?? Platform.resolvedExecutable, const ['--hidden']);
  on ? login.enable() : login.disable();
  login.dispose();
}

/// The menu bar (macOS) or tray (Windows, Linux) icon, and a window that hides instead of closing.
class DesktopShell {
  final AppState app;
  tray.TrayIcon? _icon;
  late final tray.Menu _menu;
  late final tray.MenuItem _status, _unblock, _warp, _reconnect, _login;
  final _items = <tray.MenuItem>[];
  String _iconKey = '';
  String _menuKey = '';
  bool _quitting = false;

  DesktopShell(this.app);

  Future<win.Window> get _window async {
    for (;;) {
      final m = win.WindowManager.instance;
      final w = m.getCurrent() ?? m.getAll().firstOrNull;
      if (w != null) return w;
      await Future.delayed(const Duration(milliseconds: 50));
    }
  }

  Future<void> start({required bool hidden}) async {
    final w = await _window;
    w.title = 'OpenAir';
    // the pages are a single column, so a wider window would only add empty space
    w.minimumSize = const Size(760, 540).toNative();
    w.maximumSize = const Size(1100, 4000).toNative();
    w.isFullScreenable = false;
    final now = w.size;
    if (now.width > 1100 || now.height > 900) {
      w.setSize(const Size(1000, 720).toNative(), false);
      w.center();
    }
    if (Platform.isMacOS) {
      _mac.setMethodCallHandler((call) async {
        switch (call.method) {
          case 'hidden':
            app.setWindowVisible(false);
          case 'settings':
            Shell.open.value = Spot.settings;
        }
      });
      // Cmd+Q and logging out go through here, so quitting cleans up the same way as the menu's Quit
      AppLifecycleListener(
        onExitRequested: () async {
          if (!_quitting) {
            _quitting = true;
            await app.quit();
          }
          return AppExitResponse.exit;
        },
      );
    } else {
      // a second launch of OpenAir asks this one to show itself
      MethodChannel(Platform.isWindows ? 'openair/windows' : 'openair/linux').setMethodCallHandler((call) async {
        if (call.method == 'show') await show();
      });
      w.addListener((e) {
        if (e is win.WindowCloseRequestedEvent && !_quitting) {
          e.request.cancel();
          _hide();
        }
      });
    }
    if (hidden) await _hide();

    _icon = tray.TrayIcon.create();
    _status = _item('', enabled: false);
    _unblock = _item(
      'Unblock',
      type: tray.MenuItemType.checkbox,
      onTap: () {
        app.change((s) => s.unblock.enabled = !s.unblock.enabled);
      },
    );
    _warp = _item(
      'WARP',
      type: tray.MenuItemType.checkbox,
      onTap: () {
        app.change((s) => s.warp.enabled = !s.warp.enabled);
      },
    );
    _reconnect = _item('Reconnect WARP', onTap: () => app.run('/warp/reconnect'));
    _login = _item(
      'Start at login',
      type: tray.MenuItemType.checkbox,
      onTap: () async {
        await app.savePrefs((p) => p.startAtLogin = !p.startAtLogin);
        await applyLaunchAtLogin(app.prefs.startAtLogin);
      },
    );
    // held in fields so their native handles live as long as the icon
    _menu = tray.Menu.create()!
      ..addItem(_status)
      ..addSeparator()
      ..addItem(_unblock)
      ..addItem(_warp)
      ..addItem(_reconnect)
      ..addSeparator()
      ..addItem(_item('Open OpenAir', onTap: show))
      ..addItem(_login)
      ..addSeparator()
      ..addItem(_item('Quit OpenAir', onTap: quit));
    final icon = _icon;
    if (icon != null) {
      icon.setContextMenu(_menu);
      // left click opens the window, right click shows the menu
      icon.setContextMenuTrigger(tray.ContextMenuTrigger.rightClicked);
      icon.addListener((e) {
        if (e is tray.TrayIconClickedEvent || e is tray.TrayIconDoubleClickedEvent) show();
      });
      _refresh();
      icon.setVisible(true);
    }
    app.addListener(_refresh);
  }

  tray.MenuItem _item(
    String label, {
    tray.MenuItemType type = tray.MenuItemType.normal,
    bool enabled = true,
    VoidCallback? onTap,
  }) {
    final item = tray.MenuItem.createWithLabelAndType(label, type)!;
    item.isEnabled = enabled;
    _items.add(item);
    if (onTap != null) {
      item.addListener((e) {
        if (e is tray.MenuItemClickedEvent) onTap();
      });
    }
    return item;
  }

  void _refresh() {
    final icon = _icon;
    if (icon == null) return;
    final ready = app.phase == Phase.ready;
    final on = ready && overallState(app) == 'on';
    final key = '${Platform.operatingSystem}-$on';
    if (key != _iconKey) {
      _iconKey = key;
      final name = on ? 'on' : 'off';
      icon.icon = tray.ImageAsset.fromAsset(
        Platform.isWindows
            ? 'assets/tray/$name.ico'
            : (Platform.isMacOS ? 'assets/tray/mac_$name.png' : 'assets/tray/$name.png'),
      );
      if (Platform.isMacOS) icon.isIconTemplate = true;
    }
    final line = ready ? overallLine(app) : 'Starting…';
    final t = ready ? app.traffic : null;
    icon.setTooltip(t == null ? 'OpenAir · $line' : 'OpenAir · $line\n${speedLine(t)}');
    _status.label = line;
    _unblock.state = app.settings.unblock.enabled ? tray.MenuItemState.checked : tray.MenuItemState.unchecked;
    _warp.state = app.settings.warp.enabled ? tray.MenuItemState.checked : tray.MenuItemState.unchecked;
    _login.state = app.prefs.startAtLogin ? tray.MenuItemState.checked : tray.MenuItemState.unchecked;
    _unblock.isEnabled = ready;
    _warp.isEnabled = ready;
    _reconnect.isEnabled = ready && app.settings.warp.enabled;
    // the Linux tray host keeps its own copy of the menu and only fetches it again when the whole
    // menu is handed over, so changed labels and ticks would never show
    final menuKey = '$line ${app.settings.unblock.enabled} ${app.settings.warp.enabled} ${app.prefs.startAtLogin} $ready';
    if (Platform.isLinux && menuKey != _menuKey) {
      _menuKey = menuKey;
      icon.setContextMenu(_menu);
    }
  }

  static const _mac = MethodChannel('openair/mac');

  Future<void> show() async {
    if (Platform.isMacOS) {
      await _mac.invokeMethod('show');
    } else {
      final w = await _window;
      w.isVisibleInTaskbar = true;
      w.show();
      w.focus();
      // on Wayland a hidden window comes back with an empty surface, and Flutter only draws when
      // something changes, so the window would stay black: draw it again a few times as it maps
      if (Platform.isLinux) {
        for (final ms in const [0, 50, 150, 400]) {
          Timer(Duration(milliseconds: ms), WidgetsBinding.instance.scheduleForcedFrame);
        }
      }
    }
    app.setWindowVisible(true);
  }

  Future<void> _hide() async {
    if (Platform.isMacOS) {
      await _mac.invokeMethod('hide');
    } else {
      final w = await _window;
      w.hide();
      w.isVisibleInTaskbar = false;
    }
    app.setWindowVisible(false);
  }

  Future<void> quit() async {
    if (_quitting) return;
    _quitting = true;
    await app.quit();
    _icon?.setVisible(false);
    exit(0);
  }
}
