import 'dart:io';

/// The last few hundred lines of what the engine did, for the app's log view.
class Log {
  static final _lines = <Map<String, dynamic>>[];
  static int _seq = 0;
  static bool echo = false;

  static void add(String source, String message) {
    _seq++;
    _lines.add({'n': _seq, 't': DateTime.now().toIso8601String(), 'src': source, 'msg': message});
    if (_lines.length > 600) _lines.removeRange(0, _lines.length - 600);
    if (echo) stdout.writeln('[$source] $message');
  }

  static List<Map<String, dynamic>> since(int n) => _lines.where((l) => (l['n'] as int) > n).toList();
}
