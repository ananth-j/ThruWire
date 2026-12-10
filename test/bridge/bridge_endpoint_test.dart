import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/bridge/bridge_endpoint.dart';
import 'package:thruwire/bridge/bridge_manager.dart';
import 'package:thruwire/bridge/server/bridge_server.dart';
import 'package:thruwire/bridge/server/runners/process_runner.dart';

/// A real bridge on a free port, backed by a fake adb with no devices.
Future<LogcatBridgeServer> startFakeBridge({
  String? authToken,
  bool requireAuth = false,
}) async {
  final runner = FakeProcessRunner();
  runner.onStart('track-devices', (args) async => FakeProcess());
  runner.onRun('devices -l', (args) async {
    return ProcessResult(1, 0, 'List of devices attached\n', '');
  });
  final server = LogcatBridgeServer(
    port: 0,
    adbPath: 'adb',
    processRunner: runner,
    authToken: authToken,
    requireAuth: requireAuth,
  );
  expect(await server.start(), isTrue);
  return server;
}

/// A program that is not ThruWire but answers HTTP on a free port.
Future<HttpServer> startStranger(void Function(HttpRequest req) handler) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen(handler);
  return server;
}

void main() {
  group('bridge port configuration', () {
    test('parseBridgePort accepts only 1-65535', () {
      expect(parseBridgePort('8080'), 8080);
      expect(parseBridgePort(' 9000 '), 9000);
      expect(parseBridgePort('1'), 1);
      expect(parseBridgePort('65535'), 65535);
      for (final bad in ['0', '65536', '-1', 'abc', '', '80.5', null]) {
        expect(parseBridgePort(bad), isNull, reason: '"$bad"');
      }
    });

    test('configuredBridgePort reads THRUWIRE_PORT, else 8080', () {
      expect(configuredBridgePort(environment: {}), kDefaultBridgePort);
      expect(
        configuredBridgePort(environment: {kBridgePortEnvVar: '9123'}),
        9123,
      );
      expect(
        configuredBridgePort(environment: {kBridgePortEnvVar: 'junk'}),
        kDefaultBridgePort,
        reason: 'invalid value must not break startup',
      );
    });
  });

  group('GET /api/health and probeBridge', () {
    test('identifies a ThruWire bridge', () async {
      final server = await startFakeBridge();
      addTearDown(server.stop);

      expect(await probeBridge(server.boundPort), isTrue);

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.getUrl(
        Uri.parse('http://127.0.0.1:${server.boundPort}/api/health'),
      );
      final body = jsonDecode(
        await utf8.decoder.bind(await req.close()).join(),
      );
      expect(body['app'], kBridgeAppId);
      expect(body['serverVersion'], kServerVersion);
    });

    test(
      'rejects an unrelated HTTP service, even one returning JSON',
      () async {
        final plain = await startStranger((req) {
          req.response
            ..write('hello')
            ..close();
        });
        final jsonLookalike = await startStranger((req) {
          req.response
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'app': 'something-else'}))
            ..close();
        });
        addTearDown(() => plain.close(force: true));
        addTearDown(() => jsonLookalike.close(force: true));

        expect(await probeBridge(plain.port), isFalse);
        expect(await probeBridge(jsonLookalike.port), isFalse);
      },
    );

    test('rejects a closed port', () async {
      final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = s.port;
      await s.close(force: true);
      expect(await probeBridge(port), isFalse);
    });

    test('gives up on a program that accepts but never answers', () async {
      final black = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(black.close);
      final held = <Socket>[];
      black.listen(held.add);

      final sw = Stopwatch()..start();
      expect(
        await probeBridge(
          black.port,
          timeout: const Duration(milliseconds: 150),
        ),
        isFalse,
      );
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
      for (final s in held) {
        s.destroy();
      }
    });

    test('a token-protected bridge is not usable, so not a match', () async {
      final server = await startFakeBridge(requireAuth: true);
      addTearDown(server.stop);
      expect(await probeBridge(server.boundPort), isFalse);
    });
  });

  group('ensureBridgeRunning', () {
    // Never let the spawned bridge touch a real adb or a real phone.
    const noAdb = '/nonexistent/adb-for-tests';

    tearDown(() async {
      await stopBridge();
      // stopBridge force-kills the isolate after 250ms.
      await Future<void>.delayed(const Duration(milliseconds: 350));
    });

    test('free port: starts its own bridge on exactly that port', () async {
      final probe = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final free = probe.port;
      await probe.close(force: true);

      final r = await ensureBridgeRunning(port: free, adbPath: noAdb);

      expect(r.ok, isTrue);
      expect(r.port, free);
      expect(r.external, isFalse);
      expect(r.usedFallback, isFalse);
      expect(r.notice, isNull);
      expect(activeBridgePort, free);
      expect(await probeBridge(free), isTrue);
    });

    test(
      'port held by another program: falls back, never uses the stranger',
      () async {
        final stranger = await startStranger((req) {
          req.response
            ..write('not thruwire')
            ..close();
        });
        addTearDown(() => stranger.close(force: true));

        final r = await ensureBridgeRunning(
          port: stranger.port,
          adbPath: noAdb,
        );

        expect(r.ok, isTrue);
        expect(r.port, isNot(stranger.port));
        expect(r.requestedPort, stranger.port);
        expect(r.usedFallback, isTrue);
        expect(r.notice, contains('${stranger.port}'));
        expect(r.notice, contains('${r.port}'));
        expect(activeBridgePort, r.port, reason: 'the UI must follow the move');
        expect(await probeBridge(r.port), isTrue);
      },
    );

    test(
      'joins an already-running ThruWire bridge instead of starting one',
      () async {
        final external = await startFakeBridge();
        addTearDown(external.stop);

        final r = await ensureBridgeRunning(
          port: external.boundPort,
          adbPath: noAdb,
        );

        expect(r.external, isTrue);
        expect(r.port, external.boundPort);
        expect(r.usedFallback, isFalse);
        expect(activeBridgePort, external.boundPort);
      },
    );

    test('concurrent and repeated calls share one bridge', () async {
      final probe = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final free = probe.port;
      await probe.close(force: true);

      final results = await Future.wait([
        ensureBridgeRunning(port: free, adbPath: noAdb),
        ensureBridgeRunning(port: free, adbPath: noAdb),
        ensureBridgeRunning(port: free, adbPath: noAdb),
      ]);
      expect({for (final r in results) r.port}, {free});

      final again = await ensureBridgeRunning(port: free, adbPath: noAdb);
      expect(again.port, free);
    });

    test('stopBridge releases the port', () async {
      final probe = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final free = probe.port;
      await probe.close(force: true);

      await ensureBridgeRunning(port: free, adbPath: noAdb);
      expect(await probeBridge(free), isTrue);

      await stopBridge();
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (await probeBridge(free) && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(await probeBridge(free), isFalse);
    });
  });
}
