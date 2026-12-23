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

import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openair_engine/openair_engine.dart';

import '../../core/app_state.dart';
import '../../core/speed.dart';
import '../speed_graphs.dart';
import '../status.dart';
import '../theme.dart';
import '../widgets.dart';

class SpeedPage extends StatefulWidget {
  const SpeedPage({super.key});

  @override
  State<SpeedPage> createState() => _SpeedPageState();
}

class _SpeedPageState extends State<SpeedPage> {
  bool _details = false;

  @override
  void initState() {
    super.initState();
    SpeedStore.it.load();
  }

  void _start(AppState a) {
    final no = SpeedStore.it.start(a);
    if (no != null) showToast(context, '$no, so there is nothing to test through it.');
  }

  void _copy(String text, String said) {
    Clipboard.setData(ClipboardData(text: text));
    showToast(context, said);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: SpeedStore.it,
    builder: (context, _) {
      final a = AppScope.of(context);
      final s = SpeedStore.it, r = s.shown;
      final playing = (a.raw['gaming'] as Map?)?['playing'];
      return PageBody(
        title: 'Speed test',
        lead: 'How fast this connection is, and how well it holds up while busy.',
        children: [
          if (playing != null) Note('$playing is running. A test fills the line, so its ping will jump.', warn: true),
          if (!s.running && r?.error != null) Note(speedProblem(r!), warn: true),
          _Main(result: r, onStart: a.online ? () => _start(a) : null),
          const SizedBox(height: 14),
          _Small(r),
          SizedBox(height: phone ? 20 : 22),
          if (r != null && r.grades.isNotEmpty) _Quality(r.grades),
          if (r != null && (r.downs.isNotEmpty || r.ups.isNotEmpty)) ...[
            Section(
              title: s.running ? 'This test' : _when(r.at),
              children: [
                Row2(
                  title: 'Server',
                  trailing: _Value(
                    [r.server, if (r.place != null && r.place != r.server) r.place].join(', '),
                  ),
                ),
                Row2(title: 'Through', trailing: _Value(_capital(viaNames[r.via] ?? r.via))),
                if (r.ip != null)
                  Row2(
                    title: 'Your address',
                    subtitle: [r.city, r.network].whereType<String>().join(', '),
                    trailing: _Value(r.ip!),
                  ),
                Row2(title: 'Data used', trailing: _Value(dataSize(r.used))),
                Row2(
                  title: 'Every measurement',
                  subtitle: 'Each dot is one, the box holds the middle half and the line is the median.',
                  trailing: Icon(
                    _details ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                    color: Palette.of(context).muted,
                  ),
                  onTap: () => setState(() => _details = !_details),
                ),
                if (_details) ..._measurements(context, r, s),
                if (!s.running)
                  Row2(
                    title: 'Share it',
                    trailing: OutlinedButton(
                      onPressed: () => _copy(speedSummary(r, s), 'Result copied'),
                      child: const Text('Copy result'),
                    ),
                  ),
              ],
            ),
          ],
          _Compare(a),
          _Options(a),
          if (s.history.isNotEmpty) _History(onCopy: () => _copy(speedTable(s.history), 'Copied as a table (CSV)')),
        ],
      );
    },
  );

  List<Widget> _measurements(BuildContext context, SpeedResult r, SpeedStore s) {
    Widget row(String name, List<double> v, double top, Color c, String Function(double) say) => Padding(
      padding: EdgeInsets.symmetric(horizontal: phone ? 16 : 14, vertical: 9),
      child: Tooltip(
        message: 'From ${say(v.reduce(min))} to ${say(v.reduce(max))}',
        child: Row(
          children: [
            SizedBox(width: phone ? 92 : 150, child: Text('$name (${v.length})', style: const TextStyle(fontSize: 13))),
            Expanded(
              child: Spread(values: v, top: top, color: c),
            ),
            SizedBox(
              width: phone ? 88 : 100,
              child: Text(
                say(SpeedResult.percentile(v, 0.5)!),
                textAlign: TextAlign.end,
                style: const TextStyle(fontSize: 13, fontFeatures: [FontFeature.tabularFigures()]),
              ),
            ),
          ],
        ),
      ),
    );

    final idle = Palette.of(context).muted;
    final pings = [...r.idle, ...r.downPings, ...r.upPings];
    String ms(double v) => '${milliseconds(v)} ms';
    String bps(double v) => '${s.speed(v)} ${s.unit}';
    List<Widget> moves(String word, List<Transfer> l, Color c) {
      final top = l.isEmpty ? 1.0 : l.map((t) => t.bps).reduce(max);
      return [
        for (final size in {for (final t in l) t.bytes})
          row('$word ${sizeName(size)}', [for (final t in l) if (t.bytes == size) t.bps], top, c, bps),
      ];
    }

    return [
      if (r.idle.isNotEmpty) row('Latency', r.idle, pings.reduce(max), idle, ms),
      if (r.downPings.isNotEmpty) row('Latency, down', r.downPings, pings.reduce(max), downInk(context), ms),
      if (r.upPings.isNotEmpty) row('Latency, up', r.upPings, pings.reduce(max), upInk(context), ms),
      ...moves('Down', r.downs, downInk(context)),
      ...moves('Up', r.ups, upInk(context)),
    ];
  }
}

String _capital(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

String _when(DateTime t) {
  final now = DateTime.now(), day = DateTime(t.year, t.month, t.day);
  final days = DateTime(now.year, now.month, now.day).difference(day).inDays;
  final clock = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  return switch (days) {
    0 => 'Today, $clock',
    1 => 'Yesterday, $clock',
    _ => '${t.day}/${t.month}/${t.year}, $clock',
  };
}

class _Value extends StatelessWidget {
  final String text;
  const _Value(this.text);

  @override
  Widget build(BuildContext context) => Text(
    text,
    textAlign: TextAlign.end,
    style: TextStyle(fontSize: phone ? 14 : 13, color: Palette.of(context).muted),
  );
}

class _Card extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  const _Card({required this.child, this.padding = const EdgeInsets.all(16)});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Material(
      color: p.card,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(phone ? 20 : 10),
        side: phone ? BorderSide.none : BorderSide(color: p.line),
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}

class _Main extends StatelessWidget {
  final SpeedResult? result;
  final VoidCallback? onStart;
  const _Main({required this.result, required this.onStart});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final s = SpeedStore.it, r = result;

    Widget side(String name, IconData icon, double? bps, List<Transfer> points, Color c, bool live) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 16, color: c),
            const SizedBox(width: 6),
            Text(
              name,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: live ? p.text : p.muted),
            ),
          ],
        ),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                s.speed(bps),
                style: TextStyle(
                  fontSize: phone ? 38 : 44,
                  height: 1.1,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -1,
                  color: bps == null ? p.idle : p.text,
                ),
              ),
              const SizedBox(width: 6),
              Text(s.unit, style: TextStyle(fontSize: 14, color: p.muted)),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SpeedGraph(points: points, color: c, height: phone ? 64 : 92, label: (v) => '${s.speed(v)} ${s.unit}'),
      ],
    );

    final stage = r?.stage ?? '';
    return _Card(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: side(
                  'Download',
                  Icons.south_rounded,
                  r?.down,
                  r?.downs ?? const [],
                  downInk(context),
                  s.running && stage == 'download',
                ),
              ),
              SizedBox(width: phone ? 18 : 32),
              Expanded(
                child: side(
                  'Upload',
                  Icons.north_rounded,
                  r?.up,
                  r?.ups ?? const [],
                  upInk(context),
                  s.running && stage == 'upload',
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: s.running
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${switch (stage) {
                              'download' => 'Downloading',
                              'upload' => 'Uploading',
                              'loss' => 'Looking for lost packets',
                              _ => 'Measuring latency',
                            }} through ${viaNames[r?.via]}…',
                            style: TextStyle(fontSize: 13, color: p.muted),
                          ),
                          const SizedBox(height: 8),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(3),
                            child: LinearProgressIndicator(
                              value: r?.progress ?? 0,
                              minHeight: 4,
                              color: p.accent,
                              backgroundColor: p.line,
                            ),
                          ),
                        ],
                      )
                    : Text(
                        'Test server: ${s.server.name}. ${switch (s.size) {
                          'quick' => 'About 15 seconds and up to 60 MB.',
                          'long' => 'Up to 90 seconds and 1 GB.',
                          _ => 'About 30 seconds and up to 350 MB.',
                        }}',
                        style: TextStyle(fontSize: 13, height: 1.4, color: p.muted),
                      ),
              ),
              const SizedBox(width: 16),
              s.running
                  ? OutlinedButton(onPressed: s.stop, child: const Text('Stop'))
                  : FilledButton(onPressed: onStart, child: Text(r == null ? 'Start' : 'Test again')),
            ],
          ),
        ],
      ),
    );
  }
}

/// Latency, jitter and loss.
class _Small extends StatelessWidget {
  final SpeedResult? r;
  const _Small(this.r);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget tile(String name, String value, String unit, Widget note) => Expanded(
      child: _Card(
        padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(name, style: TextStyle(fontSize: 12.5, color: p.muted)),
            const SizedBox(height: 4),
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: value,
                    style: TextStyle(fontSize: 21, fontWeight: FontWeight.w600, color: value == '–' ? p.idle : p.text),
                  ),
                  if (value != '–') TextSpan(text: ' $unit', style: TextStyle(fontSize: 12.5, color: p.muted)),
                ],
              ),
            ),
            const SizedBox(height: 6),
            note,
          ],
        ),
      ),
    );

    Widget busy(double? down, double? up) => Tooltip(
      message: 'While downloading, and while uploading',
      child: Wrap(
        spacing: 9,
        children: [
          for (final (icon, ink, v) in [
            (Icons.south_rounded, downInk(context), down),
            (Icons.north_rounded, upInk(context), up),
          ])
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 12, color: ink),
                const SizedBox(width: 2),
                Text(milliseconds(v), style: TextStyle(fontSize: 12.5, color: p.muted)),
              ],
            ),
        ],
      ),
    );

    final lost = r == null || r!.lossSent == 0
        ? ''
        : r!.loss == null
        ? 'UDP gets no answer'
        : phone
        ? '${r!.lossSent - r!.lossBack} of ${r!.lossSent}'
        : '${r!.lossSent - r!.lossBack} of ${r!.lossSent} lost';
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          tile('Latency', milliseconds(r?.latency), 'ms', busy(r?.downLatency, r?.upLatency)),
          SizedBox(width: phone ? 8 : 12),
          tile(
            'Jitter',
            milliseconds(r?.jitter),
            'ms',
            busy(SpeedResult.jitterOf(r?.downPings ?? const []), SpeedResult.jitterOf(r?.upPings ?? const [])),
          ),
          SizedBox(width: phone ? 8 : 12),
          tile(
            'Packet loss',
            lossText(r?.loss).replaceAll('%', ''),
            '%',
            Text(lost, style: TextStyle(fontSize: 12.5, color: p.muted)),
          ),
        ],
      ),
    );
  }
}

class _Quality extends StatelessWidget {
  final Map<String, int> grades;
  const _Quality(this.grades);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Section(
      title: 'What it is good for',
      footer: 'Scored from latency, jitter, loss and speed, with the points Cloudflare\'s own test uses.',
      children: [
        for (final (key, icon, name) in const [
          ('streaming', Icons.live_tv_rounded, 'Video streaming'),
          ('gaming', Icons.sports_esports_rounded, 'Online games'),
          ('calls', Icons.videocam_rounded, 'Video calls'),
        ])
          if (grades[key] case final g?)
            Row2(
              leading: Icon(icon, size: phone ? 24 : 18, color: p.muted),
              title: name,
              trailing: Pill(
                const ['Bad', 'Poor', 'Average', 'Good', 'Great'][g],
                g >= 3
                    ? p.good
                    : g == 2
                    ? p.wait
                    : p.bad,
              ),
            ),
      ],
    );
  }
}

class _Compare extends StatelessWidget {
  final AppState a;
  const _Compare(this.a);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final s = SpeedStore.it;
    final rows = s.compared.entries.toList();
    final top = [for (final e in rows) max(e.value?.down ?? 0.0, e.value?.up ?? 0.0)].fold(1.0, max);

    Widget bar(double? v, Color c, IconData icon) => Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Row(
        children: [
          Icon(icon, size: 12, color: c),
          const SizedBox(width: 6),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: ((v ?? 0) / top).clamp(0.004, 1),
                child: Container(
                  height: 8,
                  decoration: BoxDecoration(
                    color: v == null ? p.line : c,
                    borderRadius: const BorderRadius.horizontal(right: Radius.circular(4)),
                  ),
                ),
              ),
            ),
          ),
          SizedBox(
            width: 96,
            child: Text(
              v == null ? '–' : '${s.speed(v)} ${s.unit}',
              textAlign: TextAlign.end,
              style: TextStyle(fontSize: 12.5, color: p.text, fontFeatures: const [FontFeature.tabularFigures()]),
            ),
          ),
        ],
      ),
    );

    return Section(
      title: 'Compare',
      children: [
        Row2(
          title: 'With and without OpenAir',
          subtitle: 'A quick test through each thing that is on right now, one after the other.',
          trailing: OutlinedButton(
            onPressed: s.running || !a.online ? null : () => s.compare(a),
            child: Text(s.comparing ? 'Comparing…' : 'Compare'),
          ),
        ),
        for (final MapEntry(key: via, value: r) in rows)
          Row2(
            title: _capital(viaNames[via] ?? via),
            subtitle: r == null
                ? (s.comparing ? (s.shown?.via == via && s.running ? 'Testing…' : 'Waiting') : 'Not tested')
                : r.error != null
                ? speedProblem(r, short: true)
                : '${milliseconds(r.latency)} ms latency, ${lossText(r.loss)} loss',
            below: r == null || r.error != null
                ? null
                : Column(
                    children: [
                      bar(r.down, downInk(context), Icons.south_rounded),
                      bar(r.up, upInk(context), Icons.north_rounded),
                    ],
                  ),
          ),
      ],
    );
  }
}

class _Options extends StatelessWidget {
  final AppState a;
  const _Options(this.a);

  @override
  Widget build(BuildContext context) {
    final s = SpeedStore.it;
    final way = speedWay(a, s.route);
    return Section(
      title: 'Options',
      footer: s.running ? 'Changes count from the next test.' : null,
      children: [
        Row2(
          title: 'Server',
          subtitle: s.server.by.isEmpty ? null : s.server.by,
          trailing: Text(s.server.name, style: TextStyle(fontSize: phone ? 14 : 13)),
          opens: true,
          onTap: () => _pickServer(context, a),
        ),
        ChoiceRow<String>(
          title: 'Test through',
          subtitle: way is String
              ? '$way right now.'
              : s.route == 'auto'
              ? 'Right now that is ${viaNames[(way as (int?, String)).$2]}.'
              : null,
          value: s.route,
          options: speedRoutes,
          onChanged: (v) => s.change((s) => s.route = v),
        ),
        ChoiceRow<String>(
          title: 'Length',
          subtitle: 'A longer test is steadier and uses more data.',
          value: s.size,
          options: const {'quick': 'Quick', 'standard': 'Standard', 'long': 'Long'},
          onChanged: (v) => s.change((s) => s.size = v),
        ),
        ChoiceRow<int>(
          title: 'Connections at once',
          subtitle: 'One is how Cloudflare tests. More shows what a far server or a download manager can reach.',
          value: s.connections,
          options: const {1: '1', 2: '2', 4: '4', 8: '8'},
          onChanged: (v) => s.change((s) => s.connections = v),
        ),
        SwitchRow(
          title: 'Look for lost packets',
          subtitle: 'Sends small UDP packets to Cloudflare, whichever server is picked.',
          value: s.loss,
          onChanged: (v) => s.change((s) => s.loss = v),
        ),
        ChoiceRow<bool>(
          title: 'Show speeds in',
          value: s.megabytes,
          options: const {false: 'Mbps', true: 'MB/s'},
          onChanged: (v) => s.change((s) => s.megabytes = v),
        ),
      ],
    );
  }
}

class _History extends StatefulWidget {
  final VoidCallback onCopy;
  const _History({required this.onCopy});

  @override
  State<_History> createState() => _HistoryState();
}

class _HistoryState extends State<_History> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final s = SpeedStore.it;
    final list = _all ? s.history : s.history.take(5).toList();
    return Section(
      title: 'Earlier tests',
      children: [
        for (final r in list)
          Row2(
            title: '${_when(r.at)} · ${_capital(viaNames[r.via] ?? r.via)}',
            subtitle: '${r.server}, ${milliseconds(r.latency)} ms',
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (final (icon, ink, v) in [
                      (Icons.south_rounded, downInk(context), r.down),
                      (Icons.north_rounded, upInk(context), r.up),
                    ])
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '${s.speed(v)} ${s.unit}',
                            style: const TextStyle(fontSize: 12.5, fontFeatures: [FontFeature.tabularFigures()]),
                          ),
                          const SizedBox(width: 4),
                          Icon(icon, size: 12, color: ink),
                        ],
                      ),
                  ],
                ),
                IconButton(
                  tooltip: 'Remove',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => s.remove(r),
                  icon: Icon(Icons.close_rounded, size: phone ? 20 : 16, color: p.muted),
                ),
              ],
            ),
            onTap: s.running ? null : () => s.change((s) => s.shown = r),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Wrap(
            children: [
              if (s.history.length > 5)
                TextButton(
                  onPressed: () => setState(() => _all = !_all),
                  child: Text(_all ? 'Show fewer' : 'Show all ${s.history.length}'),
                ),
              TextButton(onPressed: widget.onCopy, child: const Text('Copy as a table')),
              TextButton(onPressed: s.clear, child: const Text('Clear all')),
            ],
          ),
        ),
      ],
    );
  }
}

Future<void> _pickServer(BuildContext context, AppState a) => phone
    ? showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        useSafeArea: true,
        builder: (_) => FractionallySizedBox(heightFactor: 0.85, child: ServerPicker(a)),
      )
    : showDialog<void>(
        context: context,
        builder: (_) => Dialog(
          backgroundColor: Palette.of(context).surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          child: SizedBox(width: 480, height: 560, child: ServerPicker(a)),
        ),
      );

class ServerPicker extends StatefulWidget {
  final AppState a;
  const ServerPicker(this.a, {super.key});

  @override
  State<ServerPicker> createState() => _ServerPickerState();
}

class _ServerPickerState extends State<ServerPicker> {
  static List<SpeedServer>? _known;
  final _away = <String, double?>{};
  final _address = TextEditingController();
  String? _problem, _wrong;
  bool _finding = false;

  int? get _port {
    final way = speedWay(widget.a, SpeedStore.it.route);
    return way is (int?, String) ? way.$1 : null;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final port = _port;
    try {
      _known ??= await SpeedServer.all(socksPort: port);
    } catch (e) {
      if (mounted) setState(() => _problem = 'Could not get the list of servers.');
    }
    if (!mounted) return;
    setState(() {});
    // a few at a time, or they would slow each other down
    final waiting = [SpeedServer.cloudflare, ...?_known];
    await Future.wait([
      for (var i = 0; i < 6; i++)
        () async {
          while (waiting.isNotEmpty && mounted) {
            final s = waiting.removeAt(0);
            final ms = await s.distance(socksPort: port);
            if (mounted) setState(() => _away[s.id] = ms);
          }
        }(),
    ]);
  }

  Future<void> _find() async {
    if (_finding || _address.text.trim().isEmpty) return;
    setState(() {
      _finding = true;
      _wrong = null;
    });
    try {
      final found = await SpeedServer.find(_address.text, socksPort: _port);
      if (mounted) _use(found);
    } catch (e) {
      if (mounted) setState(() => _wrong = 'No LibreSpeed server answered at that address.');
    } finally {
      if (mounted) setState(() => _finding = false);
    }
  }

  void _use(SpeedServer s) {
    SpeedStore.it.change((x) => x.server = s);
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final picked = SpeedStore.it.server;
    final known = [...?_known]
      ..sort((x, y) => (_away[x.id] ?? double.infinity).compareTo(_away[y.id] ?? double.infinity));
    final mine = picked.isCloudflare || known.any((s) => s.id == picked.id) ? null : picked;

    Widget row(SpeedServer s) => Row2(
      leading: Icon(
        s.id == picked.id ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
        size: phone ? 22 : 18,
        color: s.id == picked.id ? p.accent : p.idle,
      ),
      title: s.name,
      subtitle: s.by,
      trailing: Text(
        !_away.containsKey(s.id)
            ? '…'
            : _away[s.id] == null
            ? 'No answer'
            : '${milliseconds(_away[s.id])} ms',
        style: TextStyle(fontSize: 13, color: p.muted, fontFeatures: const [FontFeature.tabularFigures()]),
      ),
      onTap: () => _use(s),
    );

    return ListView(
      padding: EdgeInsets.fromLTRB(phone ? 16 : 20, phone ? 0 : 20, phone ? 16 : 20, 16),
      children: [
        Text('Test server', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 14),
        Section(children: [row(SpeedServer.cloudflare), if (mine != null) row(mine)]),
        Section(
          title: 'LibreSpeed servers, nearest first',
          footer: 'Run by volunteers and hosting companies. Far ones are slower with a single connection.',
          children: [
            if (_problem != null)
              Row2(title: _problem!)
            else if (_known == null)
              const Row2(title: 'Getting the list…'),
            for (final s in known) row(s),
          ],
        ),
        Section(
          title: 'Your own',
          footer: _wrong,
          children: [
            Row2(
              title: 'LibreSpeed address',
              subtitle: 'A server you run, on this network or anywhere.',
              below: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _address,
                      autocorrect: false,
                      keyboardType: TextInputType.url,
                      style: const TextStyle(fontSize: 13),
                      decoration: const InputDecoration(hintText: 'speed.example.com'),
                      onSubmitted: (_) => _find(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: _finding ? null : _find,
                    child: Text(_finding ? 'Looking…' : 'Use'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}
