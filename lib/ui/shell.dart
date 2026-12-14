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

import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../core/app_state.dart';
import 'logo.dart';
import 'pages/about.dart';
import 'pages/check.dart';
import 'pages/dns.dart';
import 'pages/exclude.dart';
import 'pages/gaming.dart';
import 'pages/log.dart';
import 'pages/overview.dart';
import 'pages/proxy.dart';
import 'pages/settings.dart';
import 'pages/setup.dart';
import 'pages/unblock.dart';
import 'pages/warp.dart';
import 'pages/warp_account.dart';
import 'pages/warp_protocol.dart';
import 'pages/warp_servers.dart';
import 'status.dart';
import 'theme.dart';
import 'update_prompt.dart';
import 'widgets.dart';

enum Spot {
  overview('Overview'),
  unblock('Unblock'),
  proxy('Split proxy'),
  dns('DNS fix'),
  unblockExclude('Excluded apps'),
  warp('WARP'),
  warpProtocol('Protocol'),
  warpServers('Servers'),
  warpAccount('Account'),
  warpExclude('Excluded apps'),
  gaming('Gaming mode'),
  check('Site check'),
  log('Activity'),
  settings('Settings'),
  about('About');

  final String label;
  const Spot(this.label);
}

Widget pageFor(Spot s) => switch (s) {
  Spot.overview => const OverviewPage(),
  Spot.unblock => const UnblockPage(),
  Spot.proxy => const ProxyPage(),
  Spot.dns => const DnsPage(),
  Spot.unblockExclude => const ExcludePage(warp: false),
  Spot.warp => const WarpPage(),
  Spot.warpProtocol => const WarpProtocolPage(),
  Spot.warpServers => const WarpServersPage(),
  Spot.warpAccount => const WarpAccountPage(),
  Spot.warpExclude => const ExcludePage(warp: true),
  Spot.gaming => const GamingPage(),
  Spot.check => const CheckPage(),
  Spot.log => const LogPage(),
  Spot.settings => const SettingsPage(),
  Spot.about => const AboutPage(),
};

class Shell extends StatefulWidget {
  const Shell({super.key});

  /// Opens a page from outside the widget tree, such as the menu bar's Settings item.
  static final open = ValueNotifier<Spot?>(null);

  static void go(BuildContext context, Spot spot) {
    final shell = context.findAncestorStateOfType<_ShellState>();
    if (shell != null && MediaQuery.sizeOf(context).width >= 720) {
      shell.show(spot);
    } else {
      _push(context, spot);
    }
  }

  static void _push(BuildContext context, Spot spot) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => phone
            ? Scaffold(
                body: NestedScrollView(
                  headerSliverBuilder: (_, _) => [SliverAppBar.medium(title: Text(spot.label))],
                  body: pageFor(spot),
                ),
              )
            : Scaffold(
                appBar: AppBar(title: Text(spot.label), scrolledUnderElevation: 0),
                body: pageFor(spot),
              ),
      ),
    );
  }

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  Spot _spot = Spot.overview;
  String? _shownToast;
  String? _shownPrompt;

  void show(Spot s) => setState(() => _spot = s);

  AppState? _app;

  void _opened() {
    final s = Shell.open.value;
    if (s == null) return;
    Shell.open.value = null;
    Navigator.of(context).popUntil((r) => r.isFirst);
    if (MediaQuery.sizeOf(context).width >= 720) {
      show(s);
    } else {
      Shell._push(context, s);
    }
  }

  void _toAccount() => Shell.open.value = Spot.warpAccount;

  @override
  void initState() {
    super.initState();
    Shell.open.addListener(_opened);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final a = AppScope.of(context);
    if (a != _app) {
      _app?.accountWanted.removeListener(_toAccount);
      _app = a..accountWanted.addListener(_toAccount);
    }
  }

  @override
  void dispose() {
    Shell.open.removeListener(_opened);
    _app?.accountWanted.removeListener(_toAccount);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    if (a.toast != null && a.toast != _shownToast) {
      _shownToast = a.toast;
      final msg = a.toast!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) showToast(context, msg);
        a.toast = null;
        _shownToast = null;
      });
    }
    final v = a.updatePrompt;
    if (v != null && v != _shownPrompt && a.windowVisible) {
      _shownPrompt = v;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await showDialog<void>(context: context, barrierDismissible: false, builder: (_) => UpdatePrompt(v));
        _shownPrompt = null;
      });
    }
    if (a.phase != Phase.ready) return const SetupPage();
    final wide = MediaQuery.sizeOf(context).width >= 720;
    if (!wide && phone) return const _PhoneHome();
    if (!wide) {
      return Scaffold(
        appBar: AppBar(
          title: const Row(children: [Logo(size: 22), SizedBox(width: 8), Text('OpenAir')]),
          scrolledUnderElevation: 0,
        ),
        body: Sidebar(selected: null, onSelect: (s) => Shell.go(context, s)),
      );
    }
    return Scaffold(
      body: Row(
        children: [
          SizedBox(
            width: 252,
            child: ColoredBox(
              color: p.sidebar,
              child: Sidebar(selected: _spot, onSelect: (s) => setState(() => _spot = s)),
            ),
          ),
          VerticalDivider(width: 1, thickness: 1, color: p.line),
          Expanded(
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: KeyedSubtree(key: ValueKey(_spot), child: pageFor(_spot)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class Sidebar extends StatelessWidget {
  final Spot? selected;
  final ValueChanged<Spot> onSelect;
  const Sidebar({super.key, required this.selected, required this.onSelect});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final u = a.settings.unblock, w = a.settings.warp;
    final wide = selected != null;

    Widget item(Spot s, {int depth = 0, bool last = false, Widget? trailing, String? state, String? sub}) {
      final on = selected == s;
      return _TreeRow(
        depth: depth,
        last: last,
        selected: on,
        onTap: () => onSelect(s),
        state: state,
        label: s.label,
        sub: sub,
        trailing: trailing,
        roomy: !wide,
      );
    }

    return ListView(
      padding: EdgeInsets.fromLTRB(10, wide ? 18 : 8, 10, 16),
      children: [
        if (wide)
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => onSelect(Spot.overview),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
              child: Row(
                children: [
                  const Logo(size: 30, tile: true),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('OpenAir', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                        Text(
                          overallLine(a),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: p.muted),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          Padding(padding: const EdgeInsets.fromLTRB(8, 4, 8, 12), child: StatusLine(overallState(a), overallLine(a))),
        SizedBox(height: wide ? 18 : 4),
        item(
          Spot.unblock,
          state: unblockState(a),
          sub: wide ? null : unblockLine(a),
          trailing: Toggle(u.enabled, (v) => a.change((s) => s.unblock.enabled = v)),
        ),
        item(
          Spot.proxy,
          depth: 1,
          trailing: Toggle(
            u.proxy.enabled,
            u.enabled ? (v) => a.change((s) => s.unblock.proxy.enabled = v) : null,
            small: true,
          ),
        ),
        item(
          Spot.dns,
          depth: 1,
          last: !Platform.isAndroid,
          trailing: Toggle(
            u.dns.enabled,
            u.enabled ? (v) => a.change((s) => s.unblock.dns.enabled = v) : null,
            small: true,
          ),
        ),
        if (Platform.isAndroid) item(Spot.unblockExclude, depth: 1, last: true),
        const SizedBox(height: 6),
        item(
          Spot.warp,
          state: w.enabled ? '${a.warp['state']}' : 'off',
          sub: wide ? null : warpLine(a),
          trailing: Toggle(w.enabled, (v) => a.change((s) => s.warp.enabled = v)),
        ),
        item(Spot.warpProtocol, depth: 1),
        item(Spot.warpServers, depth: 1),
        item(Spot.warpExclude, depth: 1),
        item(Spot.warpAccount, depth: 1, last: true),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
          child: Divider(height: 1, color: p.line),
        ),
        if (Platform.isWindows)
          item(
            Spot.gaming,
            trailing: Toggle(a.settings.gaming.enabled, (v) => a.change((s) => s.gaming.enabled = v), small: true),
          ),
        item(Spot.check),
        item(Spot.log),
        item(Spot.settings),
        item(Spot.about),
      ],
    );
  }
}

class _PhoneHome extends StatelessWidget {
  const _PhoneHome();

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final u = a.settings.unblock, w = a.settings.warp;
    void go(Spot s) => Shell.go(context, s);

    Widget link(Spot s, IconData icon, {Widget? trailing}) => Row2(
      leading: Icon(icon, color: Palette.of(context).muted),
      title: s.label,
      trailing: trailing ?? const Chevron(),
      onTap: () => go(s),
    );

    return Scaffold(
      body: CustomScrollView(
        slivers: [
          const SliverAppBar(
            pinned: true,
            titleSpacing: 20,
            title: Row(
              children: [
                Logo(size: 30),
                SizedBox(width: 10),
                Text('OpenAir', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w500)),
              ],
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            sliver: SliverList.list(
              children: [
                _Hero(state: overallState(a), line: overallLine(a)),
                const SizedBox(height: 20),
                Section(
                  children: [
                    _Feature(
                      icon: Icons.lock_open_rounded,
                      title: 'Unblock',
                      state: unblockState(a),
                      line: u.enabled
                          ? unblockLine(a)
                          : 'For sites and apps this network blocks. Fast, keeps your own connection.',
                      value: u.enabled,
                      onChanged: (v) => a.change((s) => s.unblock.enabled = v),
                      onTap: () => go(Spot.unblock),
                    ),
                    link(
                      Spot.proxy,
                      Icons.call_split_rounded,
                      trailing: Toggle(
                        u.proxy.enabled,
                        u.enabled ? (v) => a.change((s) => s.unblock.proxy.enabled = v) : null,
                        small: true,
                      ),
                    ),
                    link(
                      Spot.dns,
                      Icons.dns_rounded,
                      trailing: Toggle(
                        u.dns.enabled,
                        u.enabled ? (v) => a.change((s) => s.unblock.dns.enabled = v) : null,
                        small: true,
                      ),
                    ),
                    link(Spot.unblockExclude, Icons.apps_rounded),
                  ],
                ),
                Section(
                  children: [
                    _Feature(
                      icon: Icons.cloud_rounded,
                      title: 'WARP',
                      state: w.enabled ? '${a.warp['state']}' : 'off',
                      line: w.enabled ? warpLine(a) : 'For anything Unblock doesn\'t open. Goes through Cloudflare.',
                      value: w.enabled,
                      onChanged: (v) => a.change((s) => s.warp.enabled = v),
                      onTap: () => go(Spot.warp),
                    ),
                    link(Spot.warpProtocol, Icons.masks_rounded),
                    link(Spot.warpServers, Icons.public_rounded),
                    link(Spot.warpExclude, Icons.apps_rounded),
                    link(Spot.warpAccount, Icons.person_rounded),
                  ],
                ),
                Section(
                  title: 'More',
                  children: [
                    link(Spot.check, Icons.travel_explore_rounded),
                    link(Spot.log, Icons.receipt_long_rounded),
                    link(Spot.settings, Icons.settings_rounded),
                    link(Spot.about, Icons.info_rounded),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Hero extends StatelessWidget {
  final String state, line;
  const _Hero({required this.state, required this.line});

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final (bg, fg, icon, head) = switch (state) {
      'on' => (s.primaryContainer, s.onPrimaryContainer, Icons.verified_user_rounded, 'Connected'),
      'starting' => (s.tertiaryContainer, s.onTertiaryContainer, Icons.sync_rounded, 'Connecting'),
      'failed' => (s.errorContainer, s.onErrorContainer, Icons.error_rounded, 'Something needs a look'),
      'waiting' => (s.surfaceContainerHighest, s.onSurfaceVariant, Icons.wifi_off_rounded, 'No network'),
      _ => (s.surfaceContainerHighest, s.onSurfaceVariant, Icons.shield_outlined, 'Everything is off'),
    };
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(28),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
        child: Row(
          children: [
            Icon(icon, size: 36, color: fg),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    head,
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w500, color: fg),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    state == 'off' ? 'Turn on Unblock or WARP below.' : line,
                    style: TextStyle(fontSize: 14, color: fg.withValues(alpha: 0.85)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Feature extends StatelessWidget {
  final IconData icon;
  final String title, state, line;
  final bool value;
  final ValueChanged<bool> onChanged;
  final VoidCallback onTap;

  const _Feature({
    required this.icon,
    required this.title,
    required this.state,
    required this.line,
    required this.value,
    required this.onChanged,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final (bg, fg) = switch (state) {
      'on' => (s.primary, s.onPrimary),
      'starting' || 'connecting' => (s.tertiaryContainer, s.onTertiaryContainer),
      'failed' || 'needs-account' => (s.errorContainer, s.onErrorContainer),
      _ => (s.secondaryContainer, s.onSecondaryContainer),
    };
    return Row2(
      leading: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
        child: Icon(icon, color: fg),
      ),
      title: title,
      subtitle: line,
      trailing: Toggle(value, onChanged),
      onTap: onTap,
    );
  }
}

class _TreeRow extends StatelessWidget {
  final int depth;
  final bool last, selected, roomy;
  final VoidCallback onTap;
  final String? state, sub;
  final String label;
  final Widget? trailing;

  const _TreeRow({
    required this.depth,
    required this.last,
    required this.selected,
    required this.onTap,
    required this.label,
    required this.roomy,
    this.state,
    this.sub,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final h = roomy ? (sub != null ? 58.0 : 46.0) : 34.0;
    return SizedBox(
      height: h,
      child: Material(
        color: selected ? p.accent.withValues(alpha: 0.12) : Colors.transparent,
        borderRadius: BorderRadius.circular(7),
        child: InkWell(
          borderRadius: BorderRadius.circular(7),
          onTap: onTap,
          child: Row(
            children: [
              if (depth > 0)
                SizedBox(
                  width: 26,
                  height: h,
                  child: CustomPaint(painter: _Branch(p.line, last)),
                ),
              SizedBox(width: depth > 0 ? 4 : 10),
              if (state != null) ...[Dot(p.forState(state)), const SizedBox(width: 9)],
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: roomy ? 15 : 13.5,
                        fontWeight: depth == 0 && state != null ? FontWeight.w600 : FontWeight.w400,
                        color: selected ? p.accent : p.text,
                      ),
                    ),
                    if (sub != null)
                      Text(
                        sub!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: p.muted),
                      ),
                  ],
                ),
              ),
              ?trailing,
              if (trailing == null && roomy) Icon(Icons.chevron_right, size: 18, color: p.muted),
              const SizedBox(width: 2),
            ],
          ),
        ),
      ),
    );
  }
}

class _Branch extends CustomPainter {
  final Color color;
  final bool last;
  _Branch(this.color, this.last);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;
    const x = 14.0;
    final mid = size.height / 2;
    final path = Path()
      ..moveTo(x, 0)
      ..lineTo(x, last ? mid - 5 : size.height);
    canvas.drawPath(path, paint);
    final curve = Path()
      ..moveTo(x, last ? mid - 5 : mid - 5)
      ..quadraticBezierTo(x, mid, x + 5, mid)
      ..lineTo(size.width, mid);
    canvas.drawPath(curve, paint);
  }

  @override
  bool shouldRepaint(_Branch old) => old.color != color || old.last != last;
}
