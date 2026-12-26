import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/bridge/server/bridge_server.dart';
import 'package:thruwire/bridge/server/device_session.dart';
import 'package:thruwire/bridge/server/runners/process_runner.dart';
import 'package:thruwire/protocol/commands.dart';

/// Several tabs, clients and devices can each follow their own package.
void main() {
  late FakeProcessRunner runner;
  late LogcatBridgeServer server;
  late StreamController<List<int>> logcat;

  /// Process list per device, as `name -> pid`.
  late Map<String, Map<String, int>> processes;

  setUp(() async {
    logcat = StreamController<List<int>>();
    processes = {
      'dev-1': {'com.a': 111, 'com.b': 222},
      'dev-2': {'com.c': 333},
    };
    runner =
        FakeProcessRunner()
          ..onStart('track-devices', (_) async => FakeProcess())
          ..onStart(
            '-s dev-1 logcat',
            (_) async => FakeProcess(stdoutStream: logcat.stream),
          )
          ..onRun(
            'devices -l',
            (_) async => ProcessResult(
              1,
              0,
              'List of devices attached\ndev-1 device\ndev-2 device\n',
              '',
            ),
          );
    for (final serial in processes.keys) {
      runner.onRun('-s $serial shell ps', (_) async {
        final rows = processes[serial]!.entries.map(
          (e) => 'u0_a1 ${e.value} 1 0 0 0 0 S ${e.key}\n',
        );
        return ProcessResult(1, 0, rows.join(), '');
      });
    }
    server = LogcatBridgeServer(port: 0, adbPath: 'adb', processRunner: runner);
    await server.start();
  });

  tearDown(() async {
    await server.stop();
    await logcat.close();
  });

  Future<(WebSocket, Map<String, dynamic> Function())> connect() async {
    final ws = await WebSocket.connect('ws://127.0.0.1:${server.boundPort}/ws');
    var last = <String, dynamic>{};
    ws.listen((raw) {
      final msg = jsonDecode(raw as String) as Map<String, dynamic>;
      if (msg['type'] == 'status') last = msg;
    });
    return (ws, () => last);
  }

  void filter(WebSocket ws, String serial, List<String> packages) => ws.add(
    jsonEncode({'cmd': 'filter', 'serial': serial, 'packages': packages}),
  );
  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 150));

  test('reports every tracked package on every device', () async {
    final (ws, status) = await connect();
    filter(ws, 'dev-1', ['com.a', 'com.b', 'com.missing']);
    filter(ws, 'dev-2', ['com.c']);
    await settle();
    expect(status()['pids'], {
      'dev-1': {'com.a': 111, 'com.b': 222, 'com.missing': null},
      'dev-2': {'com.c': 333},
    });
    await ws.close();
  });

  test('a new set replaces the previous one', () async {
    final (ws, status) = await connect();
    filter(ws, 'dev-1', ['com.a']);
    await settle();
    filter(ws, 'dev-1', ['com.b']);
    await settle();
    expect(status()['pids'], {
      'dev-1': {'com.b': 222},
    });
    filter(ws, 'dev-1', []);
    await settle();
    expect(status()['pids'], isEmpty);
    await ws.close();
  });

  test(
    'clients do not overwrite each other, and leave nothing behind',
    () async {
      final (one, _) = await connect();
      final (two, status) = await connect();
      filter(one, 'dev-1', ['com.a']);
      // The single-package form older clients send.
      two.add(
        jsonEncode({'cmd': 'filter', 'serial': 'dev-1', 'package': 'com.b'}),
      );
      await settle();
      expect(status()['pids'], {
        'dev-1': {'com.a': 111, 'com.b': 222},
      });
      expect(status()['package'], 'com.b');
      expect(status()['pid'], 222);

      await one.close();
      await settle();
      expect(server.sessions['dev-1']!.packagePids, {'com.b': 222});
      await two.close();
      await settle();
      expect(server.sessions['dev-1']!.packagePids, isEmpty);
      expect(server.sessions['dev-1']!.packageFilter, isNull);
    },
  );

  test(
    'a restarted app gets its new PID, whichever tab was set last',
    () async {
      final session = DeviceSession(
        serial: 'dev-1',
        adbPath: 'adb',
        processRunner: runner,
      );
      session.watchPackages('tabs', ['com.a', 'com.b']);
      expect(await session.resolvePid(), isTrue);

      processes['dev-1']!['com.a'] = 999;
      // The process list is only re-read on every third call when all is known.
      final changes = [for (var i = 0; i < 3; i++) await session.resolvePid()];
      expect(changes.where((c) => c), hasLength(1));
      expect(session.packagePids, {'com.a': 999, 'com.b': 222});
      await session.dispose();
    },
  );

  test('an exact process name wins over one that ends with it', () async {
    processes['dev-1'] = {'org.com.a': 5, 'com.a': 6};
    final session = DeviceSession(
      serial: 'dev-1',
      adbPath: 'adb',
      processRunner: runner,
    );
    session.watchPackages('tabs', ['com.a']);
    await session.resolvePid();
    expect(session.packagePids, {'com.a': 6});
    await session.dispose();
  });

  test('a null device goes back to following the first one', () async {
    final (ws, status) = await connect();
    ws.add(jsonEncode({'cmd': 'device', 'serial': 'dev-2'}));
    await settle();
    expect(status()['device'], 'dev-2');
    ws.add(jsonEncode(const DeviceCommand(null).toJson()));
    await settle();
    expect(status()['device'], 'dev-1');
    await ws.close();
  });

  test('history stays bounded while no client is connected', () async {
    for (var i = 0; i < 3 * kHistorySize; i++) {
      logcat.add(utf8.encode('01-01 10:00:00.000  1  1 I Tag: line $i\n'));
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));

    final history = server.sessions['dev-1']!.history;
    expect(history, hasLength(kHistorySize));
    expect(history.last.msg, 'line ${3 * kHistorySize - 1}');
    expect(server.sessions['dev-1']!.flushPending(), isEmpty);
  });
}
