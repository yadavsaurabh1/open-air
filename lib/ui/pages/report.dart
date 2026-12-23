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

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_state.dart';
import '../../core/files.dart';
import '../../core/report.dart';
import '../motion.dart';
import '../shell.dart';
import '../theme.dart';
import '../widgets.dart';

/// Logs and settings in one text, shown before it goes anywhere.
class ReportPage extends StatefulWidget {
  const ReportPage({super.key});

  @override
  State<ReportPage> createState() => _ReportPageState();
}

class _ReportPageState extends State<ReportPage> {
  final _note = TextEditingController(), _contact = TextEditingController();
  bool _sites = false, _open = false, _busy = false;
  String? _text, _sent, _failed;

  @override
  void dispose() {
    _note.dispose();
    _contact.dispose();
    super.dispose();
  }

  Future<String?> _make(AppState a) async {
    if (_text != null) return _text;
    try {
      final text = await buildReport(a, sites: _sites);
      if (mounted) setState(() => _text = text);
      return text;
    } catch (_) {
      return null; // the app has said why
    }
  }

  // what goes in a file: the note belongs with the rest there
  String _whole(String text) => _note.text.trim().isEmpty ? text : 'What happened: ${_note.text.trim()}\n\n$text';

  Future<void> _save(AppState a) async {
    final text = await _make(a);
    if (text == null) return;
    try {
      final day = DateTime.now().toIso8601String().substring(0, 10);
      if (await saveText('openair-report-$day.txt', _whole(text))) a.say('Report saved');
    } catch (e) {
      a.say('Could not save: $e');
    }
  }

  Future<void> _send(AppState a) async {
    setState(() {
      _busy = true;
      _failed = null;
    });
    final text = await _make(a);
    String? id, wrong;
    if (text != null) {
      try {
        id = await sendReport(a, text, note: _note.text, contact: _contact.text);
      } catch (e) {
        wrong = '$e';
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _sent = id;
      _failed = wrong;
    });
  }

  @override
  Widget build(BuildContext context) {
    final a = AppScope.of(context);
    final p = Palette.of(context);
    final text = _text;

    if (_sent != null) {
      return PageBody(
        title: Spot.report.label,
        back: Shell.back(context, Spot.report),
        children: [
          Appear(
            child: Section(
              children: [
                Row2(
                  leading: Badge2(Icons.check_rounded, color: p.good, size: phone ? 44 : 36),
                  title: 'Sent, thank you',
                  subtitle: 'Report $_sent. It is deleted after 30 days.',
                  trailing: TextButton(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: _sent!));
                      showToast(context, 'Copied');
                    },
                    child: const Text('Copy number'),
                  ),
                ),
              ],
            ),
          ),
          OutlinedButton(
            onPressed: () => setState(() {
              _sent = null;
              _text = null;
              _note.clear();
            }),
            child: const Text('Write another'),
          ),
        ],
      );
    }

    return PageBody(
      title: Spot.report.label,
      back: Shell.back(context, Spot.report),
      lead:
          'Puts OpenAir\'s log and settings in one text for whoever is fixing the problem. Account keys, names, addresses '
          'and the sites you visit are taken out first. Nothing leaves this device until you send it.',
      children: [
        Section(
          title: 'What went wrong',
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: TextField(
                controller: _note,
                minLines: 3,
                maxLines: 8,
                maxLength: 2000,
                style: TextStyle(fontSize: phone ? 15 : 13),
                decoration: const InputDecoration(hintText: 'What you were doing, and what happened instead', counterText: ''),
              ),
            ),
            if (canSendReports)
              Padding(
                padding: const EdgeInsets.all(12),
                child: TextField(
                  controller: _contact,
                  maxLength: 200,
                  style: TextStyle(fontSize: phone ? 15 : 13),
                  decoration: const InputDecoration(hintText: 'How to reach you, if you want an answer (optional)', counterText: ''),
                ),
              ),
            SwitchRow(
              title: 'Include the names of sites',
              subtitle: 'Helps when one site is the problem. Off, they become site-1, site-2 and so on.',
              value: _sites,
              onChanged: (v) => setState(() {
                _sites = v;
                _text = null;
                _open = false;
              }),
            ),
          ],
        ),
        Section(
          children: [
            Row2(
              title: 'See what is in it',
              subtitle: text == null ? null : '${(text.length / 1024).ceil()} KB of text',
              trailing: AnimatedRotation(
                turns: _open ? 0.5 : 0,
                duration: motion(context, 200),
                child: Icon(Icons.expand_more_rounded, size: phone ? 24 : 20, color: p.muted),
              ),
              onTap: () async {
                if (await _make(a) != null && mounted) setState(() => _open = !_open);
              },
            ),
            if (_open && text != null)
              SizedBox(
                height: 300,
                child: ListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: '\n'.allMatches(text).length + 1,
                  itemBuilder: (_, i) => Text(_lines(text)[i], style: mono(context, size: 11, color: p.muted)),
                ),
              ),
          ],
        ),
        if (_failed != null) Appear(child: Note(_failed!, warn: true)),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            if (canSendReports)
              FilledButton(onPressed: _busy || !a.online ? null : () => _send(a), child: Text(_busy ? 'Sending…' : 'Send report')),
            canSendReports
                ? OutlinedButton(onPressed: () => _save(a), child: const Text('Save to a file…'))
                : FilledButton(onPressed: () => _save(a), child: const Text('Save to a file…')),
            OutlinedButton(
              onPressed: () async {
                final t = await _make(a);
                if (t == null || !context.mounted) return;
                await Clipboard.setData(ClipboardData(text: _whole(t)));
                if (context.mounted) showToast(context, 'Copied');
              },
              child: const Text('Copy'),
            ),
          ],
        ),
      ],
    );
  }

  String? _split;
  List<String> _cut = const [];
  List<String> _lines(String text) {
    if (!identical(text, _split)) {
      _split = text;
      _cut = text.split('\n');
    }
    return _cut;
  }
}
