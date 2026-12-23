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
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_state.dart';
import '../motion.dart';
import '../shell.dart';
import '../theme.dart';
import '../widgets.dart';

/// What OpenAir says when the network itself is the trouble. Empty while all is well.
class HealthBanner extends StatelessWidget {
  final bool link;
  const HealthBanner({super.key, this.link = true});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final h = a.health;
    final state = '${h['state'] ?? 'ok'}', note = '${h['note'] ?? ''}';
    final show = a.online && state != 'ok' && note.isNotEmpty;
    return Grow(
      child: !show
          ? const SizedBox(width: double.infinity)
          : Appear(
              key: ValueKey(state),
              child: state == 'portal'
                  ? Note(
                      a.settings.connected ? '$note OpenAir pauses for 10 minutes so the page can open.' : note,
                      warn: true,
                      action: 'Open the sign-in page',
                      onAction: () => signIn(a),
                    )
                  : Note(
                      note,
                      warn: true,
                      action: link ? 'See outages' : null,
                      onAction: () => Shell.go(context, Spot.outages),
                    ),
            ),
    );
  }
}

Future<void> signIn(AppState a) async {
  final to = Uri.tryParse('${a.health['portal'] ?? ''}');
  if (a.settings.connected) await a.change((s) => s.pause(const Duration(minutes: 10)));
  // without an address of its own, any plain page gets the network's sign-in instead
  final page = to != null && (to.isScheme('http') || to.isScheme('https')) ? to : Uri.parse('http://neverssl.com/');
  await launchUrl(page, mode: LaunchMode.externalApplication);
}

class _Outage {
  final DateTime from;
  final DateTime? to;
  final String kind, network;
  _Outage(Map j)
    : from = DateTime.tryParse('${j['from']}') ?? DateTime(2000),
      to = DateTime.tryParse('${j['to']}'),
      kind = '${j['kind']}',
      network = '${j['network'] ?? ''}';

  DateTime get end => to ?? DateTime.now();
  Duration get length => end.difference(from);
  String get what => switch (kind) {
    'portal' => 'Wanted a sign-in',
    'dns' => 'DNS didn\'t answer',
    'router' => 'Network didn\'t answer',
    _ => 'No internet',
  };
}

String _long(Duration d) {
  if (d.inMinutes < 1) return 'under a minute';
  if (d.inHours < 1) return '${d.inMinutes} min';
  return d.inMinutes % 60 == 0 ? '${d.inHours} h' : '${d.inHours} h ${d.inMinutes % 60} min';
}

const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
DateTime _day(DateTime t) => DateTime(t.year, t.month, t.day);

class OutagesPage extends StatelessWidget {
  const OutagesPage({super.key});

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final h = a.health;
    final state = '${h['state'] ?? 'ok'}', note = '${h['note'] ?? ''}';
    final all = [for (final o in h['history'] as List? ?? const []) _Outage(o as Map)];
    final today = _day(DateTime.now());
    final start = DateTime(today.year, today.month, today.day - 6);
    final week = all.where((o) => o.end.isAfter(start)).toList();
    final total = week.fold(Duration.zero, (d, o) => d + o.end.difference(o.from.isBefore(start) ? start : o.from));
    String time(DateTime t) => TimeOfDay.fromDateTime(t).format(context);
    final checked = DateTime.tryParse('${h['checked']}');

    return PageBody(
      title: Spot.outages.label,
      back: Shell.back(context, Spot.outages),
      lead: 'When things stop opening, this tells whether the network is down or it is OpenAir.',
      children: [
        Section(
          children: [
            Row2(
              leading: Badge2(
                !a.online
                    ? Icons.wifi_off_rounded
                    : state == 'ok'
                    ? Icons.check_rounded
                    : Icons.warning_amber_rounded,
                color: !a.online ? p.muted : (state == 'ok' ? p.good : p.wait),
                size: phone ? 44 : 36,
              ),
              title: !a.online
                  ? 'No network'
                  : state == 'ok'
                  ? 'The network is fine'
                  : state == 'portal'
                  ? 'Sign-in needed'
                  : 'The network has a problem',
              subtitle: a.online && state != 'ok'
                  ? note
                  : checked == null
                  ? null
                  : 'Checked at ${time(checked)}',
              trailing: a.online && state == 'portal'
                  ? FilledButton(onPressed: () => signIn(a), child: const Text('Sign in'))
                  : null,
            ),
          ],
        ),
        Section(
          title: 'Last 7 days',
          footer: 'Only what happened while OpenAir was running. The history stays on this device.',
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    week.isEmpty ? 'No outages' : '${week.length} outage${week.length == 1 ? '' : 's'}, ${_long(total)} in all',
                    style: TextStyle(fontSize: phone ? 18 : 15, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 14),
                  for (var i = 0; i < 7; i++)
                    _DayLine(DateTime(today.year, today.month, today.day - i), week, today: i == 0, time: time),
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsets.only(left: 52),
                    child: Row(
                      children: [
                        for (final hour in const [0, 6, 12, 18])
                          Expanded(
                            child: Text(
                              TimeOfDay(hour: hour, minute: 0).format(context).replaceFirst(':00 ', ' '),
                              style: TextStyle(fontSize: 11, color: p.muted),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (all.isNotEmpty)
          Section(
            title: 'Every outage',
            children: [
              for (final o in all.take(60))
                Row2(
                  title: o.what,
                  subtitle:
                      '${o.from.day} ${_months[o.from.month - 1]}, ${time(o.from)} to ${o.to == null ? 'now' : time(o.to!)}'
                      '${o.network.isEmpty ? '' : ' · ${o.network}'}',
                  trailing: Text(_long(o.length), style: TextStyle(color: p.muted, fontSize: phone ? 14 : 13)),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(onPressed: () => a.run('/outages/clear'), child: const Text('Clear history')),
                ),
              ),
            ],
          ),
      ],
    );
  }
}

// One day from midnight to midnight, with the outages marked on it.
class _DayLine extends StatelessWidget {
  final DateTime day;
  final List<_Outage> outages;
  final bool today;
  final String Function(DateTime) time;
  const _DayLine(this.day, this.outages, {required this.today, required this.time});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final next = DateTime(day.year, day.month, day.day + 1);
    final minutes = next.difference(day).inMinutes;
    double at(DateTime t) => (t.difference(day).inMinutes / minutes).clamp(0.0, 1.0);
    final mine = outages.where((o) => o.from.isBefore(next) && o.end.isAfter(day)).toList();
    final gone = today ? at(DateTime.now()) : 1.0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: 52,
            child: Text(today ? 'Today' : _days[day.weekday - 1], style: TextStyle(fontSize: 12.5, color: p.muted)),
          ),
          Expanded(
            child: SizedBox(
              height: 14,
              child: LayoutBuilder(
                builder: (_, c) => Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      decoration: BoxDecoration(color: p.idle.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(3)),
                    ),
                    Container(
                      width: c.maxWidth * gone,
                      decoration: BoxDecoration(color: p.idle.withValues(alpha: 0.22), borderRadius: BorderRadius.circular(3)),
                    ),
                    for (final o in mine)
                      Positioned(
                        left: (c.maxWidth * at(o.from)).clamp(0, c.maxWidth - 4),
                        width: (c.maxWidth * (at(o.end) - at(o.from))).clamp(4, c.maxWidth),
                        top: 0,
                        bottom: 0,
                        child: Tooltip(
                          message: '${o.what}\n${time(o.from)} to ${o.to == null ? 'now' : time(o.to!)}, ${_long(o.length)}',
                          child: DecoratedBox(
                            decoration: BoxDecoration(color: p.bad, borderRadius: BorderRadius.circular(2)),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
