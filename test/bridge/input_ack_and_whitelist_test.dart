import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/bridge/server/bridge_server.dart';
import 'package:thruwire/bridge/server/device_session.dart';
import 'package:thruwire/bridge/server/runners/process_runner.dart';

import 'fake_adb_shell.dart';

void main() {
  group('DeviceSession input reports what the device actually did', () {
    late FakeProcessRunner runner;
    late List<FakeAdbShell> shells;

    /// Hands out one fresh fake shell per `adb shell` the session starts.
    void serveShells(FakeAdbShell Function() make) {
      shells = [];
      runner.onStart('shell', (args) async {
        final shell = make();
        shells.add(shell);
        return shell.process;
      });
    }

    DeviceSession newSession({Duration timeout = const Duration(seconds: 2)}) =>
        DeviceSession(
          serial: 'dev-1',
          adbPath: 'adb',
          processRunner: runner,
          inputAckTimeout: timeout,
        );

    setUp(() => runner = FakeProcessRunner());

    test('is true only when the command exits 0 on the device', () async {
      serveShells(
        () => FakeAdbShell(
          exitStatusFor: (cmd) => cmd.contains('keyevent') ? 1 : 0,
        ),
      );
      final session = newSession();

      expect(await session.sendInputTap(10, 20), isTrue);
      expect(await session.sendInputKey(4), isFalse, reason: 'exit status 1');
      expect(shells.single.commands, ['input tap 10 20', 'input keyevent 4']);
    });

    test('is false, not a hang, when the shell dies mid-command', () async {
      serveShells(() => FakeAdbShell(answerAcks: false));
      final session = newSession();

      final pending = session.sendInputTap(1, 2);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      shells.single.die();

      expect(await pending, isFalse);
    });

    test('recovers on the next call after the shell died', () async {
      var n = 0;
      serveShells(() => FakeAdbShell(answerAcks: ++n > 1));
      final session = newSession();

      final first = session.sendInputTap(1, 2);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      shells.first.die();
      expect(await first, isFalse);

      expect(await session.sendInputTap(3, 4), isTrue);
      expect(shells, hasLength(2), reason: 'a fresh shell was started');
    });

    test(
      'times out when the device never answers and resets the shell',
      () async {
        var n = 0;
        serveShells(() => FakeAdbShell(answerAcks: ++n > 1));
        final session = newSession(timeout: const Duration(milliseconds: 60));

        expect(await session.sendInputTap(1, 2), isFalse);
        expect(shells.first.process.isKilled, isTrue, reason: 'wedged shell');

        expect(await session.sendInputTap(5, 6), isTrue);
        expect(shells, hasLength(2));
      },
    );

    test('concurrent commands get their own result from one shell', () async {
      serveShells(
        () => FakeAdbShell(
          exitStatusFor: (cmd) => cmd.contains('keyevent') ? 1 : 0,
        ),
      );
      final session = newSession();

      final results = await Future.wait([
        session.sendInputTap(1, 1),
        session.sendInputKey(3),
        session.sendInputSwipe(0, 0, 5, 5, 10),
      ]);

      expect(results, [true, false, true]);
      expect(shells, hasLength(1), reason: 'start was shared, no leaked shell');
    });

    test('a burst of slow commands all succeed: the timeout covers the command '
        'in flight, not time spent waiting in line', () async {
      // 8 commands x 60 ms = ~480 ms of total work against a 200 ms timeout.
      // Timing from enqueue would fail every command after the third.
      serveShells(
        () => FakeAdbShell(commandDuration: const Duration(milliseconds: 60)),
      );
      final session = newSession(timeout: const Duration(milliseconds: 200));

      final results = await Future.wait([
        for (var i = 0; i < 8; i++) session.sendInputTap(i, i),
      ]);

      expect(results, everyElement(isTrue));
      expect(shells, hasLength(1), reason: 'the shell was never reset');
      expect(
        shells.single.commands,
        [for (var i = 0; i < 8; i++) 'input tap $i $i'],
        reason: 'executed in the order they were requested',
      );
    });

    test('a hung command fails alone; commands behind it still run', () async {
      var n = 0;
      // First shell never answers; the replacement shell works.
      serveShells(() => FakeAdbShell(answerAcks: ++n > 1));
      final session = newSession(timeout: const Duration(milliseconds: 80));

      final results = await Future.wait([
        session.sendInputTap(1, 1), // hangs, times out, shell is reset
        session.sendInputTap(2, 2), // was queued behind it
        session.sendInputTap(3, 3),
      ]);

      expect(results, [false, true, true]);
      expect(shells, hasLength(2));
      expect(shells.last.commands, ['input tap 2 2', 'input tap 3 3']);
    });

    test(
      'empty text after sanitising is rejected without touching adb',
      () async {
        serveShells(FakeAdbShell.new);
        final session = newSession();

        expect(await session.sendInputText('\n\r\x00'), isFalse);
        expect(shells, isEmpty);
      },
    );

    test('is false after dispose', () async {
      serveShells(FakeAdbShell.new);
      final session = newSession();
      expect(await session.sendInputTap(1, 2), isTrue);

      await session.dispose();

      expect(await session.sendInputTap(1, 2), isFalse);
      expect(shells.single.process.isKilled, isTrue);
    });
  });

  group('LogcatBridgeServer only acts on devices adb lists', () {
    const port = 9898;
    late FakeProcessRunner runner;
    late LogcatBridgeServer server;
    late HttpClient client;
    late FakeAdbShell shell;

    setUp(() async {
      runner = FakeProcessRunner();
      client = HttpClient();
      shell = FakeAdbShell(
        exitStatusFor: (cmd) => cmd.contains('keyevent 999') ? 1 : 0,
      );

      runner.onStart('track-devices', (args) async => FakeProcess());
      runner.onStart('logcat', (args) async => FakeProcess());
      runner.onStart('shell', (args) async => shell.process);
      runner.onRun('devices -l', (args) async {
        return ProcessResult(
          1,
          0,
          'List of devices attached\n'
              'good-dev device model:Pixel\n'
              'locked-dev unauthorized\n',
          '',
        );
      });
      runner.onRun('screencap', (args) async {
        return ProcessResult(2, 0, [0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0, 0], '');
      });

      server = LogcatBridgeServer(
        port: port,
        adbPath: 'adb',
        processRunner: runner,
      );
      expect(await server.start(), isTrue);
    });

    tearDown(() async {
      client.close(force: true);
      await server.stop();
    });

    Future<({int status, String body})> send(
      String method,
      String path, {
      Map<String, Object?>? json,
    }) async {
      final req = await client.openUrl(
        method,
        Uri.parse('http://127.0.0.1:$port$path'),
      );
      if (json != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(json));
      }
      final res = await req.close();
      return (
        status: res.statusCode,
        body: await utf8.decoder.bind(res).join(),
      );
    }

    bool touchedAdbFor(String serial) =>
        runner.calls.any((c) => c.arguments.contains(serial));

    test('an oversized input body is refused and nothing is run', () async {
      final res = await send(
        'POST',
        '/api/input',
        json: {'action': 'text', 'text': 'a' * (kMaxInputBodyBytes + 1)},
      );
      expect(res.status, HttpStatus.requestEntityTooLarge);
      expect(shell.commands, isEmpty);
    });

    test('unknown serial is 404 and spawns nothing (input)', () async {
      final res = await send(
        'POST',
        '/api/input',
        json: {'serial': 'emu-1', 'action': 'key', 'keyCode': 3},
      );

      expect(res.status, HttpStatus.notFound);
      expect(res.body, contains('emu-1'));
      expect(shell.commands, isEmpty);
      expect(server.sessions.containsKey('emu-1'), isFalse);
      expect(touchedAdbFor('emu-1'), isFalse);
    });

    test('unknown serial is 404 for every device endpoint', () async {
      for (final (method, path) in [
        ('GET', '/api/screenshot?serial=emu-1'),
        ('POST', '/api/record/start?serial=emu-1'),
        ('POST', '/api/scrcpy/launch?serial=emu-1'),
        ('POST', '/api/input?serial=emu-1&action=key&keyCode=3'),
      ]) {
        final res = await send(method, path);
        expect(res.status, HttpStatus.notFound, reason: '$method $path');
      }
      expect(server.sessions.containsKey('emu-1'), isFalse);
      expect(touchedAdbFor('emu-1'), isFalse);
    });

    test('unauthorized device is 409, not served', () async {
      final res = await send(
        'POST',
        '/api/input',
        json: {'serial': 'locked-dev', 'action': 'key', 'keyCode': 3},
      );

      expect(res.status, HttpStatus.conflict);
      expect(res.body, contains('unauthorized'));
      expect(touchedAdbFor('locked-dev'), isFalse);
    });

    test('malformed serial is still 400', () async {
      final res = await send('GET', '/api/screenshot?serial=-s');
      expect(res.status, HttpStatus.badRequest);
    });

    test('known device: ok only when the command succeeded', () async {
      final ok = await send(
        'POST',
        '/api/input',
        json: {'serial': 'good-dev', 'action': 'key', 'keyCode': 4},
      );
      expect(ok.status, HttpStatus.ok);
      expect(jsonDecode(ok.body)['status'], 'ok');

      // The device reports a non-zero exit: must not be dressed up as success.
      final failed = await send(
        'POST',
        '/api/input',
        json: {'serial': 'good-dev', 'action': 'key', 'keyCode': 999},
      );
      expect(failed.status, HttpStatus.internalServerError);
      expect(jsonDecode(failed.body)['status'], 'error');
    });

    test('known device: missing parameters are 400, nothing is sent', () async {
      final res = await send(
        'POST',
        '/api/input',
        json: {'serial': 'good-dev', 'action': 'tap', 'x': 5},
      );

      expect(res.status, HttpStatus.badRequest);
      expect(jsonDecode(res.body)['status'], 'error');
      expect(shell.commands, isEmpty);
    });

    test('stop endpoints still answer for a device that is gone', () async {
      final scrcpy = await send('POST', '/api/scrcpy/stop?serial=gone-dev');
      expect(scrcpy.status, HttpStatus.ok);
      expect(jsonDecode(scrcpy.body)['status'], 'not_running');

      final record = await send('POST', '/api/record/stop?serial=gone-dev');
      expect(record.status, HttpStatus.badRequest);
      expect(record.body, contains('No active recording'));
    });

    test(
      'websocket commands for an unknown serial create no session',
      () async {
        final ws = await WebSocket.connect('ws://127.0.0.1:$port/ws');
        addTearDown(ws.close);
        final statuses = StreamController<void>();
        ws.listen((raw) {
          if ((jsonDecode(raw as String) as Map)['type'] == 'status') {
            statuses.add(null);
          }
        });
        final statusIter = StreamIterator(statuses.stream);
        expect(await statusIter.moveNext(), isTrue); // status sent on connect

        for (final cmd in ['filter', 'clear', 'restart', 'scrcpy', 'input']) {
          ws.add(
            jsonEncode({
              'cmd': cmd,
              'serial': 'ghost-1',
              'package': 'x',
              'action': 'key',
              'keyCode': 3,
            }),
          );
        }
        // `hello` makes the server answer with a status once everything queued
        // before it has been handled.
        ws.add(jsonEncode({'cmd': 'hello'}));
        expect(await statusIter.moveNext(), isTrue);

        expect(server.sessions.containsKey('ghost-1'), isFalse);
        expect(touchedAdbFor('ghost-1'), isFalse);
        expect(shell.commands, isEmpty);
      },
    );

    test('a slow input call does not stall other requests', () async {
      // Each input takes ~700 ms on the "device". While one is in flight the
      // bridge must keep answering everything else promptly.
      shell = FakeAdbShell(commandDuration: const Duration(milliseconds: 700));
      runner.onStart('shell', (args) async => shell.process);

      final input = send(
        'POST',
        '/api/input',
        json: {'serial': 'good-dev', 'action': 'key', 'keyCode': 4},
      );
      // Let the request reach the server and start waiting on the device.
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (shell.commands.isEmpty && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(shell.commands, isNotEmpty, reason: 'input is now in flight');

      final sw = Stopwatch()..start();
      final health = await send('GET', '/api/health');
      sw.stop();

      expect(health.status, HttpStatus.ok);
      expect(
        sw.elapsedMilliseconds,
        lessThan(350),
        reason: 'health must not wait for the 700 ms input call',
      );
      expect((await input).status, HttpStatus.ok);
    });

    test('websocket input for a known device is delivered', () async {
      final ws = await WebSocket.connect('ws://127.0.0.1:$port/ws');
      addTearDown(ws.close);

      ws.add(
        jsonEncode({
          'cmd': 'input',
          'serial': 'good-dev',
          'action': 'tap',
          'x': 7,
          'y': 8,
        }),
      );

      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (shell.commands.isEmpty && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(shell.commands, ['input tap 7 8']);
    });
  });
}
