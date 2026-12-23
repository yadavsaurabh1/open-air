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
import '../theme.dart';
import '../widgets.dart';

class CheckPage extends StatefulWidget {
  const CheckPage({super.key});

  static final history = <Map<String, dynamic>>[];

  @override
  State<CheckPage> createState() => _CheckPageState();
}

class _CheckPageState extends State<CheckPage> {
  final _c = TextEditingController();
  String? _checking;

  Future<void> _go(AppState a) async {
    final host = _c.text.trim();
    if (host.isEmpty || _checking != null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _checking = host);
    final r = await a.check(host);
    if (!mounted) return;
    setState(() {
      _checking = null;
      if (r != null) CheckPage.history.insert(0, r);
    });
  }

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final history = CheckPage.history;
    final can = _checking == null && a.online;
    return PageBody(
      title: 'Site check',
      lead: 'See whether a site opens on this network, and what it takes to open it.',
      children: [
        _Card(
          child: Padding(
            padding: EdgeInsets.fromLTRB(phone ? 16 : 12, phone ? 6 : 5, phone ? 6 : 5, phone ? 6 : 5),
            child: Row(
              children: [
                Icon(Icons.search_rounded, size: phone ? 22 : 18, color: p.muted),
                Expanded(
                  child: TextField(
                    controller: _c,
                    autofocus: !phone,
                    autocorrect: false,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.search,
                    decoration: const InputDecoration(
                      hintText: 'A site, like discord.com',
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                    onSubmitted: (_) => can ? _go(a) : null,
                  ),
                ),
                FilledButton(onPressed: can ? () => _go(a) : null, child: const Text('Check')),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final h in const ['discord.com', 'x.com', 'reddit.com', 'telegram.org', 'store.steampowered.com'])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: _Suggest(
                    h,
                    onTap: can
                        ? () {
                            _c.text = h;
                            _go(a);
                          }
                        : null,
                  ),
                ),
            ],
          ),
        ),
        SizedBox(height: phone ? 26 : 24),
        if (_checking == null && history.isEmpty) const _Empty(),
        if (_checking != null || history.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(left: phone ? 16 : 2, bottom: phone ? 4 : 5),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Results',
                    style: phone
                        ? Theme.of(context).textTheme.titleSmall?.copyWith(color: p.accent, fontWeight: FontWeight.w600)
                        : TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: p.muted),
                  ),
                ),
                if (history.isNotEmpty)
                  TextButton(onPressed: () => setState(history.clear), child: const Text('Clear all'))
                else
                  const SizedBox(height: 40),
              ],
            ),
          ),
        if (_checking != null) _Result({'host': _checking}, busy: true),
        for (final r in history) _Result(r, onRemove: () => setState(() => history.remove(r))),
      ],
    );
  }
}

class _Card extends StatelessWidget {
  final Widget child;
  const _Card({required this.child});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Material(
      color: p.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(phone ? 20 : 10),
        side: phone ? BorderSide.none : BorderSide(color: p.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

class _Suggest extends StatelessWidget {
  final String host;
  final VoidCallback? onTap;
  const _Suggest(this.host, {this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final shape = StadiumBorder(side: BorderSide(color: p.line));
    return Material(
      color: Colors.transparent,
      shape: shape,
      child: InkWell(
        customBorder: shape,
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: phone ? 14 : 11, vertical: phone ? 8 : 5),
          child: Text(host, style: TextStyle(fontSize: phone ? 14 : 12.5, color: onTap == null ? p.muted : p.text)),
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 24, vertical: phone ? 44 : 56),
      child: Column(
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(color: p.accent.withValues(alpha: 0.13), shape: BoxShape.circle),
            child: Icon(Icons.travel_explore_rounded, size: 28, color: p.accent),
          ),
          const SizedBox(height: 16),
          Text(
            'Nothing checked yet',
            style: TextStyle(fontSize: phone ? 17 : 15, fontWeight: FontWeight.w600, color: p.text),
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Text(
              'Type a site or tap one above. Each one is tried three ways: directly, through Unblock and through WARP.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: phone ? 14 : 13, height: 1.45, color: p.muted),
            ),
          ),
        ],
      ),
    );
  }
}

bool _opens(Object? v) => v == 'ok' || v == 'alert';

String _word(Object? v) => switch (v) {
  'ok' || 'alert' => 'Opens',
  'reset' => 'Blocked',
  'timeout' => 'No answer',
  'refused' => 'Refused',
  'off' || null => 'Not running',
  _ => '$v',
};

String _state(Object? v) => switch (v) {
  'ok' || 'alert' => 'on',
  'off' || null => 'off',
  'timeout' => 'starting',
  _ => 'failed',
};

(String, String) _verdict(Map<String, dynamic> r) {
  if (_opens(r['direct'])) return ('Not blocked', 'on');
  if (_opens(r['proxy'])) return ('Unblock opens it', 'on');
  if (_opens(r['warp'])) return ('Needs WARP', 'starting');
  if (_state(r['proxy']) == 'off' || _state(r['warp']) == 'off') return ('Blocked here', 'failed');
  return ('Nothing opens it', 'failed');
}

class _Result extends StatelessWidget {
  final Map<String, dynamic> r;
  final bool busy;
  final VoidCallback? onRemove;
  const _Result(this.r, {this.busy = false, this.onRemove});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final error = r['error'];
    final fixed = r['fixedIp'] != null && r['fixedIp'] != r['ip'];
    final (verdict, state) = busy || error != null ? ('Failed', 'failed') : _verdict(r);
    final line = Divider(height: 1, thickness: 1, color: phone ? p.surface : p.line);
    final small = TextStyle(fontSize: phone ? 13 : 12, height: 1.4, color: p.muted);
    return Padding(
      padding: EdgeInsets.only(bottom: phone ? 12 : 14),
      child: _Card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(16, phone ? 12 : 9, 6, phone ? 12 : 9),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${r['host'] ?? ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: phone ? 16 : 14, fontWeight: FontWeight.w600, color: p.text),
                        ),
                        if (r['ip'] != null) Text('${r['ip']}', style: small),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  if (busy)
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: p.accent)),
                    )
                  else ...[
                    Pill(verdict, p.forState(state)),
                    IconButton(
                      onPressed: onRemove,
                      tooltip: 'Remove',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.close_rounded, size: phone ? 20 : 16, color: p.muted),
                    ),
                  ],
                ],
              ),
            ),
            line,
            if (error != null)
              Padding(padding: const EdgeInsets.all(16), child: Text('$error', style: small.copyWith(color: p.text)))
            else
              for (final (icon, label, about, key) in const [
                (Icons.wifi_rounded, 'Directly', 'With OpenAir out of the way', 'direct'),
                (Icons.call_split_rounded, 'Unblock', 'Through the split proxy', 'proxy'),
                (Icons.cloud_rounded, 'WARP', 'Through Cloudflare', 'warp'),
              ])
                _Way(
                  icon: icon,
                  label: label,
                  about: switch (r[key]) {
                    'reset' => 'The network cut the connection',
                    'alert' => 'The server answered',
                    _ => about,
                  },
                  word: busy ? 'Checking…' : _word(r[key]),
                  color: busy || _state(r[key]) == 'off' ? p.muted : p.forState(_state(r[key])),
                ),
            if (fixed) ...[
              line,
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                child: Text('The DNS fix answers ${r['fixedIp']} instead of ${r['ip']}.', style: small),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Way extends StatelessWidget {
  final IconData icon;
  final String label, about, word;
  final Color color;
  const _Way({required this.icon, required this.label, required this.about, required this.word, required this.color});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 16, vertical: phone ? 11 : 9),
      child: Row(
        children: [
          Badge2(icon, color: color, size: phone ? 36 : 30),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: TextStyle(fontSize: phone ? 15 : 13.5, color: p.text)),
                Text(about, style: TextStyle(fontSize: phone ? 13 : 12, color: p.muted)),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Text(
            word,
            style: TextStyle(fontSize: phone ? 14 : 13, fontWeight: FontWeight.w600, color: color),
          ),
        ],
      ),
    );
  }
}
