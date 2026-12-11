import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../log.dart';

/// Keeps one helper program (ciadpi, xray) running: restarts it if it dies, stops it on request.
class Runner {
  final String name;
  final String exe;
  final List<String> args;
  Process? _p;
  bool _wanted = false;
  int _restarts = 0;
  String? lastError;

  Runner(this.name, this.exe, this.args);

  bool get running => _p != null;

  Future<void> start() async {
    _wanted = true;
    await _spawn();
  }

  Future<void> _spawn() async {
    if (!File(exe).existsSync()) {
      lastError = '$exe not found';
      Log.add(name, lastError!);
      return;
    }
    try {
      final p = await Process.start(exe, args);
      _p = p;
      lastError = null;
      Log.add(name, 'started: ${args.join(' ')}');
      for (final s in [p.stdout, p.stderr]) {
        s.transform(utf8.decoder).transform(const LineSplitter()).listen((l) {
          if (l.trim().isNotEmpty) Log.add(name, l);
        });
      }
      p.exitCode.then((code) async {
        if (_p != p) return;
        _p = null;
        if (!_wanted) return;
        lastError = 'exited with code $code';
        Log.add(name, lastError!);
        _restarts++;
        await Future.delayed(Duration(seconds: _restarts > 5 ? 10 : 1));
        if (_wanted && _p == null) await _spawn();
      });
    } catch (e) {
      lastError = '$e';
      Log.add(name, 'could not start: $e');
    }
  }

  Future<void> stop() async {
    _wanted = false;
    final p = _p;
    _p = null;
    if (p == null) return;
    p.kill();
    await p.exitCode.timeout(
      const Duration(seconds: 3),
      onTimeout: () {
        p.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
    Log.add(name, 'stopped');
  }
}

/// Wait until something listens on 127.0.0.1:[port].
Future<bool> waitForPort(int port, {Duration within = const Duration(seconds: 4)}) async {
  final end = DateTime.now().add(within);
  while (DateTime.now().isBefore(end)) {
    try {
      final s = await Socket.connect('127.0.0.1', port, timeout: const Duration(milliseconds: 300));
      s.destroy();
      return true;
    } catch (_) {
      await Future.delayed(const Duration(milliseconds: 150));
    }
  }
  return false;
}
