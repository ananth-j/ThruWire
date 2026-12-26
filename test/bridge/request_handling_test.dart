import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/bridge/server/bridge_server.dart';
import 'package:thruwire/bridge/server/runners/process_runner.dart';
import 'package:thruwire/bridge/server/runners/scrcpy_resolver.dart';

import 'fake_adb_shell.dart';

/// Requests must be independent of each other: one that throws or takes long
/// may not affect the rest, and nothing with a side effect may be reachable by
/// a request a website can make.
void main() {
  late FakeProcessRunner runner;
  late LogcatBridgeServer server;

  setUp(() async {
    runner = FakeProcessRunner();
    runner.onStart('track-devices', (_) async => FakeProcess());
    runner.onStart('logcat', (_) async => FakeProcess());
    runner.onRun(
      'devices -l',
      (_) async => ProcessResult(
        1,
        0,
        'List of devices attached\ndev-1 device model:Pixel\n',
        '',
      ),
    );
    server = LogcatBridgeServer(port: 0, adbPath: 'adb', processRunner: runner);
    await server.start();
  });

  tearDown(() async {
    ScrcpyResolver.executableOverride = null;
    ScrcpyResolver.installerOverride = null;
    await server.stop();
  });

  Future<({int status, String body, HttpHeaders headers})> send(
    String method,
    String path, {
    Map<String, String> headers = const {},
  }) async {
    final client = HttpClient();
    try {
      final req = await client.openUrl(
        method,
        Uri.parse('http://127.0.0.1:${server.boundPort}$path'),
      );
      headers.forEach(req.headers.set);
      final res = await req.close();
      return (
        status: res.statusCode,
        body: await utf8.decoder.bind(res).join(),
        headers: res.headers,
      );
    } finally {
      client.close(force: true);
    }
  }

  group('a failing request', () {
    test('malformed query is a 400 and the bridge keeps serving', () async {
      final bad = await send('GET', '/api/screenshot?serial=%FF');
      expect(bad.status, HttpStatus.badRequest);

      expect((await send('GET', '/api/health')).status, HttpStatus.ok);
    });

    test('handler that throws is a 500 and the bridge keeps serving', () async {
      ScrcpyResolver.installerOverride =
          ({onStatus}) async => throw StateError('boom');
      final bad = await send('POST', '/api/scrcpy/install');
      expect(bad.status, HttpStatus.internalServerError);
      expect(bad.body, isNot(contains('boom')));

      expect((await send('GET', '/api/health')).status, HttpStatus.ok);
    });

    test('malformed WebSocket command is dropped', () async {
      final ws = await WebSocket.connect(
        'ws://127.0.0.1:${server.boundPort}/ws',
      );
      final statuses = StreamController<Map<String, dynamic>>();
      ws.listen((raw) {
        final msg = jsonDecode(raw as String) as Map<String, dynamic>;
        if (msg['type'] == 'status') statuses.add(msg);
      });
      final events = StreamIterator(statuses.stream);
      await events.moveNext(); // status sent on connect

      ws.add(jsonEncode({'cmd': 'filter', 'serial': 5}));
      ws.add(jsonEncode({'cmd': 'hello', 'protocolVersion': 1}));

      expect(
        await events.moveNext().timeout(const Duration(seconds: 2)),
        isTrue,
        reason: 'the command after the bad one must still be answered',
      );
      await ws.close();
    });
  });

  test('a slow request does not delay the others', () async {
    final release = Completer<void>();
    runner.onRun('screencap', (_) async {
      await release.future;
      return ProcessResult(1, 1, <int>[], '');
    });

    var slowDone = false;
    final slow = send(
      'GET',
      '/api/screenshot?serial=dev-1',
    ).whenComplete(() => slowDone = true);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final health = await send(
      'GET',
      '/api/health',
    ).timeout(const Duration(seconds: 2));
    expect(health.status, HttpStatus.ok);
    expect(slowDone, isFalse);

    release.complete();
    await slow;
  });

  test('devices may come and go while PIDs are being resolved', () async {
    // Resolving PIDs waits on adb; a session added meanwhile used to throw a
    // ConcurrentModificationError inside a timer, which is fatal in production.
    var devices = 'dev-1 device\n';
    runner.onRun(
      'devices -l',
      (_) async => ProcessResult(1, 0, 'List of devices\n$devices', ''),
    );
    final track = StreamController<List<int>>();
    runner.onStart(
      'track-devices',
      (_) async => FakeProcess(stdoutStream: track.stream),
    );
    runner.onRun('shell ps', (_) async {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      return ProcessResult(1, 0, '', '');
    });
    await server.stop();
    await server.start();

    // The PID timer fires every 2 s; unplug everything and plug in another
    // device while its first `ps` is still running.
    await Future<void>.delayed(const Duration(milliseconds: 2150));
    devices = 'dev-2 device\n';
    track.add(utf8.encode('changed\n'));
    await Future<void>.delayed(const Duration(milliseconds: 700));

    expect(server.sessions.keys, ['dev-2']);
    await track.close();
  });

  group('requests a website could send', () {
    const actions = [
      '/api/input?serial=dev-1&action=tap&x=1&y=2',
      '/api/record/start?serial=dev-1',
      '/api/record/stop?serial=dev-1',
      '/api/scrcpy/launch?serial=dev-1',
      '/api/scrcpy/stop?serial=dev-1',
      '/api/scrcpy/install',
    ];

    test('GET never triggers an action', () async {
      final shell = FakeAdbShell();
      runner.onStart('-s dev-1 shell', (_) async => shell.process);
      runner.calls.clear();

      for (final path in actions) {
        final res = await send('GET', path);
        expect(res.status, HttpStatus.methodNotAllowed, reason: path);
        expect(res.headers.value('allow'), 'POST', reason: path);
      }
      expect(shell.commands, isEmpty);
      expect(runner.calls.where((c) => '$c'.contains('screenrecord')), isEmpty);
    });

    test('POST from another origin is refused', () async {
      for (final path in actions) {
        for (final origin in ['https://evil.example', 'null']) {
          final res = await send('POST', path, headers: {'Origin': origin});
          expect(res.status, HttpStatus.forbidden, reason: '$origin $path');
        }
      }
    });

    test('a foreign Host (DNS rebinding) is refused', () async {
      for (final host in [
        'evil.example',
        'evil.example:8080',
        '127.0.0.1.nip.io',
      ]) {
        final res = await send('GET', '/api/health', headers: {'Host': host});
        expect(res.status, HttpStatus.forbidden, reason: host);
      }
    });

    test('loopback names are accepted', () async {
      for (final host in [
        'localhost',
        'LOCALHOST:8080',
        '127.0.0.1:1',
        '[::1]:8080',
      ]) {
        final res = await send('GET', '/api/health', headers: {'Host': host});
        expect(res.status, HttpStatus.ok, reason: host);
      }
    });
  });

  group('overlapping requests', () {
    test('two launches open one scrcpy window', () async {
      ScrcpyResolver.executableOverride = 'scrcpy';
      var launches = 0;
      runner.onStart('scrcpy -s', (_) async {
        launches++;
        await Future<void>.delayed(const Duration(milliseconds: 100));
        return FakeProcess(pid: 42);
      });

      final results = await Future.wait([
        send('POST', '/api/scrcpy/launch?serial=dev-1'),
        send('POST', '/api/scrcpy/launch?serial=dev-1'),
      ]);
      expect(results.map((r) => jsonDecode(r.body)['pid']), [42, 42]);
      expect(launches, 1);
    });

    test('a stop that overtakes its launch still closes the window', () async {
      ScrcpyResolver.executableOverride = 'scrcpy';
      final window = FakeProcess();
      runner.onStart('scrcpy -s', (_) async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        return window;
      });

      final launch = send('POST', '/api/scrcpy/launch?serial=dev-1');
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final stop = await send('POST', '/api/scrcpy/stop?serial=dev-1');
      await launch;

      expect(jsonDecode(stop.body)['status'], 'stopped');
      expect(window.isKilled, isTrue);
    });

    test('two installs share one download', () async {
      var installs = 0;
      ScrcpyResolver.installerOverride = ({onStatus}) async {
        installs++;
        await Future<void>.delayed(const Duration(milliseconds: 100));
        return {'status': 'ok'};
      };
      final results = await Future.wait([
        send('POST', '/api/scrcpy/install'),
        send('POST', '/api/scrcpy/install'),
      ]);
      expect(results.map((r) => r.status), [200, 200]);
      expect(installs, 1);
    });

    test('a second recording start is refused with 409', () async {
      var starts = 0;
      runner.onStart('screenrecord', (_) async {
        starts++;
        return FakeProcess();
      });
      final results = await Future.wait([
        send('POST', '/api/record/start?serial=dev-1'),
        send('POST', '/api/record/start?serial=dev-1'),
      ]);
      expect(results.map((r) => r.status).toSet(), {200, 409});
      expect(starts, 1);
    });
  });
}
