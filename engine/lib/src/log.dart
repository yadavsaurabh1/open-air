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

/// What the engine did in the last 15 minutes (at most 600 lines), kept in memory for the app's log view.
/// Every line also goes to openair.log in the data folder, which keeps about the last 4 MB.
class Log {
  static const keep = Duration(minutes: 15);
  static const _fileLimit = 2 * 1024 * 1024;

  static final _lines = <Map<String, dynamic>>[];
  static int _seq = 0;
  static bool echo = false;

  static String? file;
  static IOSink? _out;
  static int _written = 0;

  /// Start saving to [dir]. When the file fills up it becomes openair.1.log and a new one starts.
  static void saveTo(String dir) {
    try {
      Directory(dir).createSync(recursive: true);
      final f = File('$dir${Platform.pathSeparator}openair.log');
      _written = f.existsSync() ? f.lengthSync() : 0;
      _out = f.openWrite(mode: FileMode.append);
      file = f.path;
    } catch (_) {
      file = null;
    }
  }

  static void _save(String line) {
    final path = file;
    if (path == null) return;
    try {
      if (_written > _fileLimit) {
        _out?.close();
        final old = File(path.replaceFirst(RegExp(r'\.log$'), '.1.log'));
        if (old.existsSync()) old.deleteSync();
        File(path).renameSync(old.path);
        _out = File(path).openWrite(mode: FileMode.append);
        _written = 0;
      }
      _out?.writeln(line);
      _written += line.length + 1;
    } catch (_) {}
  }

  static void add(String source, String message) {
    _seq++;
    final t = DateTime.now().toIso8601String();
    _lines.add({'n': _seq, 't': t, 'src': source, 'msg': message});
    if (_lines.length > 600) _lines.removeRange(0, _lines.length - 600);
    final old = DateTime.now().subtract(keep).toIso8601String();
    _lines.removeWhere((l) => (l['t'] as String).compareTo(old) < 0);
    _save('$t [$source] $message');
    if (echo) stdout.writeln('[$source] $message');
    // ignore: avoid_print
    if (Platform.isAndroid) print('[$source] $message');
  }

  static List<Map<String, dynamic>> since(int n) => _lines.where((l) => (l['n'] as int) > n).toList();
}
