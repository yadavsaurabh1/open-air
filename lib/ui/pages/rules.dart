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

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openair_engine/openair_engine.dart';

import '../../core/app_state.dart';
import '../../core/apps.dart';
import '../motion.dart';
import '../shell.dart';
import '../theme.dart';
import '../widgets.dart';
import 'exclude.dart' show AppIcon;

const _ways = {'warp': 'WARP', 'unblock': 'Unblock', 'direct': 'Neither'};

/// Sites and apps that always go one way, whatever the mode.
class RulesPage extends StatefulWidget {
  const RulesPage({super.key});

  @override
  State<RulesPage> createState() => _RulesPageState();
}

class _RulesPageState extends State<RulesPage> {
  final _site = TextEditingController();
  String? _wrong;

  @override
  void dispose() {
    _site.dispose();
    super.dispose();
  }

  void _put(AppState a, Rule r) => a.change((s) {
    final at = s.rules.indexWhere((x) => x.app == r.app && x.value == r.value);
    at < 0 ? s.rules.add(r) : s.rules[at] = r;
  });

  void _addSite(AppState a) {
    if (_site.text.trim().isEmpty) return;
    final site = Rule.site(_site.text);
    setState(() => _wrong = site == null ? 'That doesn\'t look like a site. Try example.com.' : null);
    if (site == null) return;
    if (a.settings.rules.any((r) => !r.app && r.value == site)) {
      setState(() => _wrong = '$site already has a rule');
      return;
    }
    _site.clear();
    _put(a, Rule(app: false, value: site, way: 'warp'));
  }

  Future<void> _addApp(AppState a) async {
    final app = await pickApp(context);
    if (app == null) return;
    _put(a, Rule(app: true, value: app.value, name: app.name, way: Platform.isAndroid ? 'direct' : 'warp'));
  }

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final s = a.settings;
    final sites = [for (final r in s.rules) if (!r.app) r], apps = [for (final r in s.rules) if (r.app) r];
    final android = Platform.isAndroid;
    final noAccount = s.rules.any((r) => r.way == 'warp') && a.raw.isNotEmpty && a.warp['account'] == null;

    Widget line(Rule r) => Appear(
      key: ValueKey((r.app, r.value)),
      child: Row2(
        leading: r.app
            ? AppIcon(r.value.endsWith('.app/') ? r.value.substring(0, r.value.length - 1) : r.value, r.label, size: phone ? 36 : 26)
            : Icon(Icons.public_rounded, size: phone ? 24 : 20, color: p.muted),
        title: r.label,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (r.app && android)
              Text('Skips OpenAir', style: TextStyle(fontSize: 14, color: p.muted))
            else
              Choice<String>(value: r.way, options: _ways, onChanged: (v) => _put(a, r.via(v))),
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'Remove',
              visualDensity: phone ? null : VisualDensity.compact,
              icon: Icon(Icons.close_rounded, size: phone ? 22 : 17, color: p.muted),
              onPressed: () => a.change((s) => s.rules.removeWhere((x) => x.app == r.app && x.value == r.value)),
            ),
          ],
        ),
      ),
    );

    return PageBody(
      title: Spot.rules.label,
      back: Shell.back(context, Spot.rules),
      lead:
          'Sites and apps that always go the way you pick, in every mode. Neither means your normal connection. '
          'They apply while OpenAir is connected.',
      children: [
        if (noAccount)
          Note(
            a.registering
                ? 'Getting a WARP account from Cloudflare…'
                : 'WARP needs an account before a rule can use it. Until then those sites and apps don\'t open.',
            warn: !a.registering,
            action: a.registering ? null : 'Set up WARP',
            onAction: () => Shell.go(context, Spot.warpAccount),
          ),
        Section(
          title: 'Sites',
          footer: 'A site covers everything under it: example.com also means www.example.com.',
          children: [
            for (final r in sites) line(r),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _site,
                      style: TextStyle(fontSize: phone ? 15 : 13),
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      decoration: InputDecoration(hintText: 'example.com', errorText: _wrong),
                      onChanged: (_) {
                        if (_wrong != null) setState(() => _wrong = null);
                      },
                      onSubmitted: (_) => _addSite(a),
                    ),
                  ),
                  const SizedBox(width: 10),
                  OutlinedButton(onPressed: () => _addSite(a), child: const Text('Add site')),
                ],
              ),
            ),
          ],
        ),
        Section(
          title: 'Apps',
          footer: switch (a.platform) {
            'android' =>
              'Android doesn\'t tell OpenAir which app a connection belongs to, so an app can only be left out. '
                  'To send one through WARP or Unblock, add its sites instead.',
            'macos' =>
              'Works for apps that follow the system proxy, which is most of them. For the rest, turn on '
                  '"Cover every program" under Split proxy.',
            _ => 'With an app here, every program\'s traffic passes through OpenAir so it can tell them apart.',
          },
          children: [
            for (final r in apps) line(r),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton(onPressed: () => _addApp(a), child: const Text('Add an app…')),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// A searchable list of apps. Returns what a rule matches on and what to call it.
Future<({String value, String name})?> pickApp(BuildContext context) => showDialog(
  context: context,
  builder: (_) => Dialog(
    clipBehavior: Clip.antiAlias,
    child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 440, maxHeight: 560), child: const _AppPicker()),
  ),
);

class _AppPicker extends StatefulWidget {
  const _AppPicker();

  @override
  State<_AppPicker> createState() => _AppPickerState();
}

class _AppPickerState extends State<_AppPicker> {
  List<PickApp>? _apps;
  String _search = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final all = await pickableApps();
    // on macOS an app and its helpers are one: the .app they live in
    final seen = <String>{};
    final apps = [
      for (final x in all)
        if (seen.add(x.forRule)) x.bundle == null ? x : PickApp(x.id, _bundleName(x.bundle!), bundle: x.bundle, running: x.running),
    ]..sort((x, y) => x.name.toLowerCase().compareTo(y.name.toLowerCase()));
    if (mounted) setState(() => _apps = apps);
  }

  static String _bundleName(String bundle) => bundle.split('/').last.replaceAll(RegExp(r'\.app$'), '');

  Future<void> _browse() async {
    final f = await openFile(
      initialDirectory: Platform.isMacOS ? '/Applications' : null,
      acceptedTypeGroups: [
        if (Platform.isMacOS)
          const XTypeGroup(label: 'Apps', extensions: ['app'], uniformTypeIdentifiers: ['com.apple.application-bundle'])
        else if (Platform.isWindows)
          const XTypeGroup(label: 'Programs', extensions: ['exe']),
      ],
    );
    if (f == null || !mounted) return;
    final path = f.path.endsWith('/') ? f.path.substring(0, f.path.length - 1) : f.path;
    Navigator.pop(
      context,
      path.endsWith('.app') ? (value: '$path/', name: _bundleName(path)) : (value: programOf(path), name: programOf(path)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final q = _search.toLowerCase();
    final apps = (_apps ?? const <PickApp>[]).where((e) => q.isEmpty || e.name.toLowerCase().contains(q)).toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
          child: TextField(
            autofocus: !phone,
            decoration: InputDecoration(
              hintText: Platform.isAndroid || Platform.isMacOS ? 'Search apps' : 'Search running programs',
              prefixIcon: const Icon(Icons.search, size: 20),
            ),
            onChanged: (v) => setState(() => _search = v),
          ),
        ),
        Expanded(
          child: _apps == null
              ? const Center(child: SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5)))
              : apps.isEmpty
              ? Center(
                  child: Text('Nothing by that name', style: TextStyle(color: p.muted)),
                )
              : ListView.builder(
                  itemCount: apps.length,
                  itemExtent: phone ? 60 : 42,
                  itemBuilder: (_, i) => InkWell(
                    onTap: () => Navigator.pop(context, (value: apps[i].forRule, name: apps[i].name)),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      child: Row(
                        children: [
                          AppIcon(apps[i].icon, apps[i].name, size: phone ? 36 : 26),
                          SizedBox(width: phone ? 16 : 12),
                          Expanded(
                            child: Text(apps[i].name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: phone ? 16 : 13.5)),
                          ),
                          if (Platform.isMacOS && apps[i].running)
                            Text('Running', style: TextStyle(fontSize: 12, color: p.muted)),
                        ],
                      ),
                    ),
                  ),
                ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          child: Row(
            children: [
              if (!Platform.isAndroid) TextButton(onPressed: _browse, child: const Text('Choose a file…')),
              const Spacer(),
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            ],
          ),
        ),
      ],
    );
  }
}
