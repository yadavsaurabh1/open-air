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

/// What the engine did in the last 15 minutes (at most 600 lines), kept in memory for the app's log view.
class Log {
  static const keep = Duration(minutes: 15);

  static final _lines = <Map<String, dynamic>>[];
  static int _seq = 0;
  static bool echo = false;

  static void add(String source, String message) {
    _seq++;
    _lines.add({'n': _seq, 't': DateTime.now().toIso8601String(), 'src': source, 'msg': message});
    if (_lines.length > 600) _lines.removeRange(0, _lines.length - 600);
    final old = DateTime.now().subtract(keep).toIso8601String();
    _lines.removeWhere((l) => (l['t'] as String).compareTo(old) < 0);
    if (echo) stdout.writeln('[$source] $message');
  }

  static List<Map<String, dynamic>> since(int n) => _lines.where((l) => (l['n'] as int) > n).toList();
}
