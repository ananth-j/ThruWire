import 'dart:async';
import 'dart:convert';

import 'package:thruwire/bridge/server/runners/process_runner.dart';

/// A [FakeProcess] that behaves like `adb shell` fed commands over stdin.
///
/// Records every command line, and answers the bridge's
/// `echo "<token>:$?"` acknowledgement the way a real shell would, using
/// [exitStatusFor] as the status of the command that preceded it.
class FakeAdbShell {
  FakeAdbShell({
    this.exitStatusFor,
    this.answerAcks = true,
    this.commandDuration = Duration.zero,
  }) {
    process = FakeProcess(
      stdoutStream: _stdout.stream,
      onInput: _onInput,
      onKill: (_) => _stdout.close(),
    );
  }

  /// Exit status to report for a command; defaults to 0 (success).
  final int Function(String command)? exitStatusFor;

  /// When false the shell never answers, simulating a hung device.
  final bool answerAcks;

  /// How long each command takes before its ack is printed. A real device
  /// needs roughly a second per `input` call (it starts an `app_process`).
  final Duration commandDuration;

  late final FakeProcess process;

  /// Every non-ack command line received, in order, without trailing newline.
  final List<String> commands = [];

  final StreamController<List<int>> _stdout = StreamController<List<int>>();
  String? _lastCommand;
  DateTime _busyUntil = DateTime.fromMillisecondsSinceEpoch(0);

  static final RegExp _ackEcho = RegExp(r'^echo "(.+):\$\?"$');

  void _onInput(String text) {
    for (final raw in text.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) continue;

      final ack = _ackEcho.firstMatch(line);
      if (ack == null) {
        commands.add(line);
        _lastCommand = line;
        continue;
      }
      if (!answerAcks || _stdout.isClosed) continue;
      final status = exitStatusFor?.call(_lastCommand ?? '') ?? 0;
      final reply = utf8.encode('${ack.group(1)}:$status\n');

      // A real shell runs one command at a time: this command starts when the
      // previous one finished, and its ack is printed commandDuration later.
      final now = DateTime.now();
      final start = _busyUntil.isAfter(now) ? _busyUntil : now;
      _busyUntil = start.add(commandDuration);
      final wait = _busyUntil.difference(now);

      if (wait <= Duration.zero) {
        _stdout.add(reply);
      } else {
        Timer(wait, () {
          if (!_stdout.isClosed) _stdout.add(reply);
        });
      }
    }
  }

  /// Simulates the shell dying (device unplugged / adb server killed).
  void die() {
    process.completeExit(255);
    if (!_stdout.isClosed) _stdout.close();
  }
}
