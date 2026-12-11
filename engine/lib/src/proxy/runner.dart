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

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../log.dart';

/// Keeps one helper program (ciadpi, xray) running: restarts it if it dies, stops it on request.
class Runner {
  final String name;
  final String exe;
  final List<String> args;

  /// Off for a helper started through a password prompt: if it ends, asking again every second
  /// would only repeat the prompt.
  final bool restart;
  Process? _p;
  bool _wanted = false;
  int _restarts = 0;
  String? lastError;
  final _lines = StreamController<String>.broadcast();

  Runner(this.name, this.exe, this.args, {this.restart = true});

  /// What the helper prints, line by line.
  Stream<String> get lines => _lines.stream;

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
          if (l.trim().isEmpty) return;
          Log.add(name, l);
          _lines.add(l);
        });
      }
      p.exitCode.then((code) async {
        if (_p != p) return;
        _p = null;
        if (!_wanted) return;
        lastError = 'exited with code $code';
        Log.add(name, lastError!);
        if (!restart) {
          _wanted = false;
          return;
        }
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
    // a helper running as root can't be signalled from here; it stops when its input closes
    await p.stdin.close().catchError((_) {});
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
