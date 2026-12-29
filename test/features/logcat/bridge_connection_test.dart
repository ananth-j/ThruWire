import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:thruwire/bridge/bridge_connection.dart';
import 'package:thruwire/bridge/bridge_manager.dart';
import 'package:thruwire/bridge/server/bridge_server.dart';
import 'package:thruwire/bridge/server/runners/process_runner.dart';
import 'package:thruwire/features/logcat/logcat_controller.dart';

/// A real ThruWire bridge on a free port, backed by a fake adb.
Future<LogcatBridgeServer> startBridge() async {
  final runner = FakeProcessRunner();
  runner.onStart('track-devices', (args) async => FakeProcess());
  runner.onRun('devices -l', (args) async {
    return ProcessResult(1, 0, 'List of devices attached\n', '');
  });
  final server = LogcatBridgeServer(
    port: 0,
    adbPath: 'adb',
    processRunner: runner,
  );
  expect(await server.start(), isTrue);
  return server;
}

/// A WebSocket server that is NOT a ThruWire bridge.
/// [onConnect] decides what the impostor does with each socket.
Future<HttpServer> startImpostor(void Function(WebSocket ws) onConnect) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    if (WebSocketTransformer.isUpgradeRequest(req)) {
      onConnect(await WebSocketTransformer.upgrade(req));
    } else {
      req.response
        ..statusCode = 404
        ..close();
    }
  });
  return server;
}

Future<int> freePort() async {
  final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final p = s.port;
  await s.close(force: true);
  return p;
}

Future<void> waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for: ${reason ?? 'condition'}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  late List<LogcatController> controllers;
  setUp(() => controllers = []);
  tearDown(() {
    for (final c in controllers) {
      c.dispose();
    }
  });

  /// Builds a controller wired to [bridge] and records every delay request.
  LogcatController build({
    required Future<BridgeStartResult> Function() bridge,
    List<int>? attempts,
    Duration handshakeTimeout = const Duration(milliseconds: 300),
  }) {
    final c = LogcatController(
      connection: BridgeConnection(
        ensureBridge: bridge,
        reconnectDelayFor: (attempt) {
          attempts?.add(attempt);
          return const Duration(milliseconds: 15);
        },
        handshakeTimeout: handshakeTimeout,
      ),
    );
    controllers.add(c);
    return c;
  }

  BridgeStartResult at(int port, {int? requested}) =>
      BridgeStartResult(port: port, requestedPort: requested ?? port);

  testWidgets('connects to the port the bridge manager reports, not 8080', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final server = await startBridge();
      addTearDown(server.stop);
      expect(server.boundPort, isNot(8080));

      final c = build(bridge: () async => at(server.boundPort))..init();

      await waitFor(() => c.connection == 'live', reason: 'live connection');
      expect(c.bridgeNote, isNull);
    });
  });

  testWidgets('backs off while the bridge is down, resets after it connects', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final port = await freePort(); // nothing listens here yet
      final attempts = <int>[];
      final c = build(bridge: () async => at(port), attempts: attempts)..init();

      await waitFor(() => attempts.length >= 4, reason: 'four failed retries');
      expect(attempts.take(4), [
        0,
        1,
        2,
        3,
      ], reason: 'each consecutive failure asks for a longer delay');
      expect(c.connection, isNot('live'));

      // Bring a real bridge up on that very port: the next retry must connect.
      final server = LogcatBridgeServer(
        port: port,
        adbPath: 'adb',
        processRunner:
            FakeProcessRunner()
              ..onStart('track-devices', (a) async => FakeProcess())
              ..onRun('devices -l', (a) async {
                return ProcessResult(1, 0, 'List of devices attached\n', '');
              }),
      );
      expect(await server.start(), isTrue);
      addTearDown(server.stop);

      await waitFor(() => c.connection == 'live', reason: 'reconnect');

      // Drop it: the schedule must start over at 0, not continue from 4+.
      attempts.clear();
      await server.stop();
      await waitFor(() => attempts.isNotEmpty, reason: 'retry after outage');
      expect(attempts.first, 0);
    });
  });

  testWidgets('never goes live on a program that is not a ThruWire bridge', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final chatty = await startImpostor((ws) {
        ws.add('{"type":"echo","hello":"world"}');
      });
      final garbage = await startImpostor(
        (ws) => ws.add('definitely not json'),
      );
      addTearDown(() => chatty.close(force: true));
      addTearDown(() => garbage.close(force: true));

      for (final impostor in [chatty, garbage]) {
        // Read once: the closure below runs on every retry, and the server is
        // closed when the test ends (its `port` getter throws after that).
        final port = impostor.port;
        final attempts = <int>[];
        final c = build(bridge: () async => at(port), attempts: attempts)
          ..init();
        final seenLive = <String>[];
        c.addListener(() => seenLive.add(c.connection));

        await waitFor(() => c.bridgeNote != null, reason: 'impostor rejected');
        expect(c.bridgeNote, contains('$port'));
        expect(c.bridgeNote, contains('not answering as a ThruWire bridge'));

        await waitFor(() => attempts.isNotEmpty, reason: 'retry scheduled');
        expect(seenLive, isNot(contains('live')));
        expect(c.connection, isNot('live'));
      }
    });
  });

  testWidgets('a peer that accepts but stays silent is dropped', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final mute = await startImpostor((ws) {});
      final mutePort = mute.port; // see note in the impostor test
      addTearDown(() => mute.close(force: true));
      final attempts = <int>[];
      final c = build(
        bridge: () async => at(mutePort),
        attempts: attempts,
        handshakeTimeout: const Duration(milliseconds: 80),
      )..init();

      await waitFor(() => c.bridgeNote != null, reason: 'handshake timeout');
      expect(c.connection, 'offline');
      expect(attempts, isNotEmpty);
    });
  });

  testWidgets('a bridge that failed to start is reported and retried', (
    tester,
  ) async {
    await tester.runAsync(() async {
      var calls = 0;
      final attempts = <int>[];
      final c = build(
        attempts: attempts,
        bridge: () async {
          calls++;
          return const BridgeStartResult(
            port: 8080,
            requestedPort: 8080,
            error: 'Could not start the ThruWire bridge: boom',
          );
        },
      )..init();

      // Wait on `attempts` (recorded once a failure is handled), not `calls`
      // (bumped on entry): the third call can be in flight but not yet failed.
      await waitFor(() => attempts.length >= 3, reason: 'repeated retries');
      expect(calls, greaterThanOrEqualTo(3));
      expect(c.connection, 'offline');
      expect(c.bridgeNote, contains('boom'));
      expect(attempts.take(3), [0, 1, 2]);
    });
  });

  testWidgets('a launcher that throws does not end the retry loop', (
    tester,
  ) async {
    await tester.runAsync(() async {
      var calls = 0;
      final attempts = <int>[];
      final c = build(
        attempts: attempts,
        bridge: () async {
          calls++;
          throw StateError('spawn exploded');
        },
      )..init();

      await waitFor(() => attempts.length >= 3, reason: 'retries continue');
      expect(c.connection, 'offline');
      expect(c.bridgeNote, contains('spawn exploded'));
      expect(calls, greaterThanOrEqualTo(3));
    });
  });

  testWidgets('a fallback port is explained to the user and still works', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final server = await startBridge();
      addTearDown(server.stop);

      final result = at(server.boundPort, requested: 8080);
      expect(result.usedFallback, isTrue);

      final c = build(bridge: () async => result)..init();

      await waitFor(() => c.connection == 'live', reason: 'live on fallback');
      expect(c.bridgeNote, contains('8080'));
      expect(c.bridgeNote, contains('${server.boundPort}'));
    });
  });

  testWidgets('a bridge with another protocol version is refused', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final newer = await startImpostor(
        (ws) => ws.add('{"type":"handshake","protocolVersion":99}'),
      );
      final port = newer.port;
      addTearDown(() => newer.close(force: true));

      final c = build(bridge: () async => at(port))..init();
      final seen = <String>[];
      c.addListener(() => seen.add(c.connection));

      await waitFor(() => c.bridgeNote != null, reason: 'mismatch reported');
      expect(c.bridgeNote, allOf(contains('99'), contains('$port')));
      expect(seen, isNot(contains('live')));
    });
  });

  testWidgets('each tab keeps the PID of its own package', (tester) async {
    await tester.runAsync(() async {
      final pids = {'com.a': 111, 'com.b': 222};
      final runner =
          FakeProcessRunner()
            ..onStart('track-devices', (_) async => FakeProcess())
            ..onStart('logcat', (_) async => FakeProcess())
            ..onRun(
              'devices -l',
              (_) async =>
                  ProcessResult(1, 0, 'List of devices\ndev-1 device\n', ''),
            )
            ..onRun(
              'shell ps',
              (_) async => ProcessResult(
                1,
                0,
                pids.entries
                    .map((e) => 'u0 ${e.value} 1 0 0 0 0 S ${e.key}\n')
                    .join(),
                '',
              ),
            );
      var server = LogcatBridgeServer(
        port: 0,
        adbPath: 'adb',
        processRunner: runner,
      );
      await server.start();
      final port = server.boundPort;

      final c = build(bridge: () async => at(port))..init();
      await waitFor(() => c.activeDevice == 'dev-1', reason: 'device listed');

      final tabA = c.activeTab;
      tabA.pkgController.text = 'com.a';
      c.applyPackage();
      c.addTab();
      final tabB = c.activeTab;
      tabB.pkgController.text = 'com.b';
      c.applyPackage();
      c.addTab();
      final plain = c.activeTab;

      await waitFor(
        () => c.appPidForTab(tabA) == 111 && c.appPidForTab(tabB) == 222,
        reason: 'both PIDs',
      );
      expect(c.appPidForTab(plain), isNull);

      // A new bridge knows nothing about the tabs: they must be sent again.
      await server.stop();
      pids['com.a'] = 999;
      server = LogcatBridgeServer(
        port: port,
        adbPath: 'adb',
        processRunner: runner,
      );
      expect(await server.start(), isTrue);
      addTearDown(() => server.stop());
      await waitFor(
        () => c.appPidForTab(tabA) == 999 && c.appPidForTab(tabB) == 222,
        reason: 'PIDs from the new bridge',
      );

      // Closing a tab stops tracking its package.
      c.closeTab(tabA.id);
      await waitFor(
        () => server.sessions['dev-1']!.packagePids.keys.join() == 'com.b',
        reason: 'com.a released',
      );
    });
  });

  testWidgets('dispose stops all retrying', (tester) async {
    await tester.runAsync(() async {
      final port = await freePort();
      var calls = 0;
      final c = build(
        bridge: () async {
          calls++;
          return at(port);
        },
      )..init();

      await waitFor(() => calls >= 2, reason: 'a retry happened');
      controllers.remove(c); // disposed here; skip the shared teardown
      c.dispose();
      final after = calls;
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(calls, after, reason: 'no reconnect timers survive dispose');
    });
  });
}
