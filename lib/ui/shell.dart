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
import 'connect.dart';
import 'logo.dart';
import 'motion.dart';
import 'pages/about.dart';
import 'pages/advanced.dart';
import 'pages/check.dart';
import 'pages/dns.dart';
import 'pages/exclude.dart';
import 'pages/finder.dart';
import 'pages/gaming.dart';
import 'pages/log.dart';
import 'pages/networks.dart';
import 'pages/outages.dart';
import 'pages/overview.dart';
import 'pages/ping.dart';
import 'pages/proxy.dart';
import 'pages/report.dart';
import 'pages/rules.dart';
import 'pages/settings.dart';
import 'pages/setup.dart';
import 'pages/share.dart';
import 'pages/speed.dart';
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
  speed('Speed test'),
  check('Site check'),
  log('Activity'),
  advanced('Advanced'),
  rules('Rules'),
  networks('Connect by network'),
  share('Share with other devices'),
  finder('Find what works'),
  outages('Outages'),
  report('Report a problem'),
  ping('Server ping'),
  settings('Settings'),
  about('About');

  final String label;
  const Spot(this.label);

  /// The page this one is opened from.
  Spot? get parent => switch (this) {
    proxy || dns || unblockExclude => unblock,
    warpProtocol || warpServers || warpAccount || warpExclude => warp,
    rules || networks || share || finder || outages || report => advanced,
    ping => gaming,
    _ => null,
  };

  IconData get icon => switch (this) {
    overview => Icons.space_dashboard_rounded,
    unblock => Icons.lock_open_rounded,
    proxy => Icons.call_split_rounded,
    dns => Icons.dns_rounded,
    unblockExclude || warpExclude => Icons.apps_rounded,
    warp => Icons.cloud_rounded,
    warpProtocol => Icons.masks_rounded,
    warpServers => Icons.public_rounded,
    warpAccount => Icons.person_rounded,
    gaming => Icons.sports_esports_rounded,
    speed => Icons.speed_rounded,
    check => Icons.travel_explore_rounded,
    log => Icons.receipt_long_rounded,
    advanced => Icons.tune_rounded,
    rules => Icons.alt_route_rounded,
    networks => Icons.wifi_find_rounded,
    share => Icons.devices_other_rounded,
    finder => Icons.manage_search_rounded,
    outages => Icons.monitor_heart_rounded,
    report => Icons.outgoing_mail,
    ping => Icons.network_ping_rounded,
    settings => Icons.settings_rounded,
    about => Icons.info_rounded,
  };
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
  Spot.speed => const SpeedPage(),
  Spot.check => const CheckPage(),
  Spot.log => const LogPage(),
  Spot.advanced => const AdvancedPage(),
  Spot.rules => const RulesPage(),
  Spot.networks => const NetworksPage(),
  Spot.share => const SharePage(),
  Spot.finder => const FinderPage(),
  Spot.outages => const OutagesPage(),
  Spot.report => const ReportPage(),
  Spot.ping => const PingPage(),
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

  /// The way back that a page inside another one shows on a computer.
  static (String, VoidCallback)? back(BuildContext context, Spot spot) {
    final to = spot.parent;
    return to == null ? null : (to.label, () => go(context, to));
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
            width: sidebarWidth - 1,
            child: Material(
              color: p.sidebar,
              child: SafeArea(
                right: false,
                bottom: false,
                child: Sidebar(selected: _spot, onSelect: (s) => setState(() => _spot = s)),
              ),
            ),
          ),
          VerticalDivider(width: 1, thickness: 1, color: p.line),
          Expanded(
            child: SafeArea(
              left: false,
              bottom: false,
              child: Appear(key: ValueKey(_spot), rise: 8, ms: 180, child: pageFor(_spot)),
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

  static const _listed = {
    Spot.proxy, Spot.dns, Spot.unblockExclude, Spot.warpProtocol, Spot.warpServers, Spot.warpExclude, Spot.warpAccount, //
  };

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final wide = selected != null;

    Widget item(Spot s, {bool child = false, String? state}) => _NavRow(
      spot: s,
      child: child,
      // pages under Advanced and Gaming mode aren't listed, so the one they belong to stays lit
      selected: selected == s || (selected?.parent == s && !_listed.contains(selected)),
      onTap: () => onSelect(s),
      state: state,
      roomy: !wide,
    );

    // a section's own pages show while one of them is open
    Widget inside(Spot parent, List<Spot> pages) => Grow(
      child: selected == parent || selected?.parent == parent
          ? Column(children: [for (final s in pages) item(s, child: true)])
          : const SizedBox(width: double.infinity),
    );

    Widget label(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(10, 16, 10, 6),
      child: Text(
        text,
        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: p.muted, letterSpacing: 0.2),
      ),
    );

    return Column(
      children: [
        if (wide)
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 20, 18, 12),
            child: Row(
              children: [
                const Logo(size: 28, tile: true),
                const SizedBox(width: 10),
                const Text('OpenAir', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, letterSpacing: -0.2)),
              ],
            ),
          ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
            children: [
              item(Spot.overview),
              label('Ways to connect'),
              item(Spot.unblock, state: unblockState(a)),
              inside(Spot.unblock, [Spot.proxy, Spot.dns, if (Platform.isAndroid) Spot.unblockExclude]),
              item(Spot.warp, state: warpState(a)),
              inside(Spot.warp, [Spot.warpProtocol, Spot.warpServers, Spot.warpExclude, Spot.warpAccount]),
              label('Tools'),
              item(Spot.gaming, state: a.settings.gaming.enabled ? 'on' : null),
              item(Spot.speed),
              item(Spot.check),
              item(Spot.log),
              item(Spot.advanced),
              label('App'),
              item(Spot.settings),
              item(Spot.about),
            ],
          ),
        ),
        const _ConnectBar(),
      ],
    );
  }
}

class _NavRow extends StatelessWidget {
  final Spot spot;
  final bool child, selected, roomy;
  final VoidCallback onTap;
  final String? state;

  const _NavRow({
    required this.spot,
    required this.child,
    required this.selected,
    required this.onTap,
    required this.roomy,
    this.state,
  });

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final ink = selected ? p.accent : (child ? p.muted : p.text);
    return Padding(
      padding: const EdgeInsets.only(bottom: 1),
      child: Material(
        color: selected ? p.accent.withValues(alpha: 0.13) : Colors.transparent,
        animationDuration: motion(context, 150),
        borderRadius: BorderRadius.circular(7),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: roomy ? 46 : (child ? 30 : 34),
            child: Row(
              children: [
                SizedBox(width: child ? 37 : 10),
                if (!child) ...[
                  Icon(spot.icon, size: roomy ? 20 : 17, color: selected ? p.accent : p.muted),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Text(
                    spot.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: roomy ? 15 : (child ? 13 : 13.5),
                      fontWeight: selected ? FontWeight.w600 : (child ? FontWeight.w400 : FontWeight.w500),
                      color: ink,
                    ),
                  ),
                ),
                if (state != null && state != 'off') Dot(p.forState(state), size: 7),
                if (roomy) Icon(Icons.chevron_right_rounded, size: 18, color: p.muted),
                const SizedBox(width: 10),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// Connect from any page: it sits under the list.
class _ConnectBar extends StatelessWidget {
  const _ConnectBar();

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final on = a.settings.connected;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
      child: Material(
        color: p.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: p.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => a.change((s) => s.connect(!on)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 9, 4, 9),
            child: Row(
              children: [
                Dot(p.forState(overallState(a))),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(overallHead(a), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                      Text(
                        modeShort[a.settings.mode] ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: p.muted),
                      ),
                    ],
                  ),
                ),
                Toggle(on, (v) => a.change((s) => s.connect(v)), small: true),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PhoneHome extends StatelessWidget {
  const _PhoneHome();

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final u = a.settings.unblock, w = a.settings.warp;
    final sysNote = '${a.system['note'] ?? ''}';
    void go(Spot s) => Shell.go(context, s);

    Widget link(Spot s) => Row2(
      leading: Icon(s.icon, color: p.muted),
      title: s.label,
      opens: true,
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
                if (sysNote.isNotEmpty) Note(sysNote, warn: true),
                const HealthBanner(),
                const _Hero(),
                const SizedBox(height: 24),
                const _Heading('How to connect'),
                const ModePicker(),
                const SizedBox(height: 24),
                Section(
                  title: 'Set up',
                  children: [
                    _Feature(
                      icon: Spot.unblock.icon,
                      title: 'Unblock',
                      state: unblockState(a),
                      line: u.enabled ? unblockLine(a) : 'Split proxy, DNS fix, excluded apps',
                      onTap: () => go(Spot.unblock),
                    ),
                    _Feature(
                      icon: Spot.warp.icon,
                      title: 'WARP',
                      state: warpState(a),
                      line: w.enabled
                          ? warpLine(a)
                          : standby(a)
                          ? backupLine(a)
                          : 'Location, protocol, servers, account',
                      onTap: () => go(Spot.warp),
                    ),
                  ],
                ),
                Section(title: 'Tools', children: [link(Spot.gaming), link(Spot.speed), link(Spot.check), link(Spot.log), link(Spot.advanced)]),
                Section(title: 'App', children: [link(Spot.settings), link(Spot.about)]),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  final String text;
  const _Heading(this.text);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
    child: Text(
      text,
      style: Theme.of(
        context,
      ).textTheme.titleSmall?.copyWith(color: Palette.of(context).accent, fontWeight: FontWeight.w600),
    ),
  );
}

class _Hero extends StatelessWidget {
  const _Hero();

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final s = Theme.of(context).colorScheme;
    final state = overallState(a);
    final (bg, fg) = switch (state) {
      'on' => (s.primaryContainer, s.onPrimaryContainer),
      'starting' => (s.surfaceContainerHigh, s.onSurface),
      'failed' => (s.errorContainer, s.onErrorContainer),
      _ => (s.surfaceContainerHigh, s.onSurface),
    };
    final t = a.traffic;
    return AnimatedContainer(
      duration: motion(context, 260),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(28)),
      padding: const EdgeInsets.fromLTRB(20, 26, 20, 22),
      child: Column(
        children: [
          const PowerButton(size: 104),
          const SizedBox(height: 14),
          SwapText(
            overallHead(a),
            align: TextAlign.center,
            style: TextStyle(fontSize: 24, fontWeight: FontWeight.w500, color: fg),
          ),
          const SizedBox(height: 4),
          Text(
            state == 'off' ? offLine(a, 'Tap') : overallLine(a),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, height: 1.4, color: fg.withValues(alpha: 0.8)),
          ),
          if (t != null && state != 'off') ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(color: fg.withValues(alpha: 0.07), borderRadius: BorderRadius.circular(14)),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _HeroStat(Icons.south_rounded, '${dataSize(t['down'] ?? 0)}/s', fg),
                  _HeroStat(Icons.north_rounded, '${dataSize(t['up'] ?? 0)}/s', fg),
                  _HeroStat(Icons.schedule_rounded, onTime(t), fg),
                ],
              ),
            ),
          ],
          if (a.settings.connected) ...[const SizedBox(height: 6), PauseButton(color: fg.withValues(alpha: 0.85))],
        ],
      ),
    );
  }
}

class _HeroStat extends StatelessWidget {
  final IconData icon;
  final String text;
  final Color color;
  const _HeroStat(this.icon, this.text, this.color);

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 15, color: color.withValues(alpha: 0.7)),
      const SizedBox(width: 5),
      Text(
        text,
        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500, color: color),
      ),
    ],
  );
}

class _Feature extends StatelessWidget {
  final IconData icon;
  final String title, state, line;
  final VoidCallback onTap;

  const _Feature({
    required this.icon,
    required this.title,
    required this.state,
    required this.line,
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
      opens: true,
      onTap: onTap,
    );
  }
}
