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

import 'dart:convert';
import 'dart:io';

import 'package:openair_engine/openair_engine.dart';

import 'app_state.dart';
import 'updates.dart';

/// Where problem reports go: the address of the openair-reports Worker, such as
/// https://openair-reports.example.workers.dev. Empty, the app only saves and copies them.
const reportUrl = String.fromEnvironment('OPENAIR_REPORT_URL');

const _version = appVersion == '' ? 'dev' : appVersion;

bool get canSendReports => reportUrl.startsWith('https://');

/// The whole report as it would be sent. What names the user or the places they go is taken out by
/// the engine; the names only the app knows are handed to it.
Future<String> buildReport(AppState a, {required bool sites}) async {
  final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '';
  final more = [
    home.split(Platform.pathSeparator).last,
    Platform.environment['USER'] ?? Platform.environment['USERNAME'] ?? '',
    if (Platform.localHostname != 'localhost') Platform.localHostname,
  ].where((s) => s.length > 2).toSet().toList();
  final r = await a.run<Map>('/report', {'sites': sites, 'more': more});
  if (r == null) throw EngineReportError();
  final os = Redactor(secrets: more).clean('${Platform.operatingSystem} ${Platform.operatingSystemVersion}');
  return 'OpenAir $_version on $os\n\n${r['text']}';
}

class EngineReportError implements Exception {
  @override
  String toString() => 'The engine didn\'t answer';
}

/// Sends it, straight or by whichever way past the filter works, and returns its number.
Future<String> sendReport(AppState a, String text, {String note = '', String contact = ''}) async {
  final to = Uri.parse(reportUrl);
  var body = '';
  // the Worker takes a megabyte; the end of the log says the most
  for (var keep = text.length; ; keep = keep * 2 ~/ 3) {
    body = jsonEncode({
      'app': 'openair',
      'platform': a.platform,
      'version': _version,
      'text': keep == text.length ? text : '${text.substring(0, 20000)}\n[cut]\n${text.substring(text.length - keep)}',
      if (note.trim().isNotEmpty) 'note': note.trim(),
      if (contact.trim().isNotEmpty) 'contact': contact.trim(),
    });
    if (utf8.encode(body).length < 950000) break;
  }
  final s = a.settings;
  final ways = <int?>[
    null,
    if (s.unblock.enabled && a.proxy['state'] == 'on') s.unblock.proxy.port,
    if (a.warp['state'] == 'on') s.warp.port,
  ];
  Object? last;
  for (final port in ways) {
    Conn? c;
    try {
      c = await Conn.open(to.host, 443, socksPort: port, tlsSni: to.host, verify: true);
      final data = utf8.encode(body);
      await c.send([
        ...ascii.encode(
          'POST /report HTTP/1.1\r\nHost: ${to.host}\r\nContent-Type: application/json\r\n'
          'Content-Length: ${data.length}\r\nConnection: close\r\n\r\n',
        ),
        ...data,
      ]);
      final (status, _, answer) = await c.readHttp(const Duration(seconds: 30));
      final j = jsonDecode(utf8.decode(answer)) as Map;
      if (status == 200 || status == 201) return '${j['id']}';
      throw ReportRefused('${j['error'] ?? 'HTTP $status'}');
    } on ReportRefused {
      rethrow; // it got there; another way changes nothing
    } catch (e) {
      last = e;
    } finally {
      c?.close();
    }
  }
  throw ReportRefused('Could not reach the report server. Save the report to a file instead. ($last)');
}

class ReportRefused implements Exception {
  final String message;
  ReportRefused(this.message);
  @override
  String toString() => message;
}
