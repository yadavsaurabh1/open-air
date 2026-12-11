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
