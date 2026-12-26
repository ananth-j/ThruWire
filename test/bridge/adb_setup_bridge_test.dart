import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/bridge/server/bridge_server.dart';
import 'package:thruwire/bridge/server/runners/adb_tracker.dart';
import 'package:thruwire/bridge/server/runners/host_platform.dart';
import 'package:thruwire/bridge/server/runners/process_runner.dart';
import 'package:thruwire/protocol/models/adb_status.dart';

import 'fake_adb_installer.dart';

/// A bridge on a computer without adb, and how it gets one.
void main() {
  late FakeProcessRunner runner;
  late FakeAdbInstaller installer;
  late LogcatBridgeServer server;
  String? found;
  var searches = 0;

  setUp(() {
    found = null;
    searches = 0;
    installer = FakeAdbInstaller();
    runner =
        FakeProcessRunner()
          ..onStart('track-devices', (_) async => FakeProcess())
          ..onStart('logcat', (_) async => FakeProcess())
          ..onRun(
            'devices -l',
            (_) async => ProcessResult(1, 0, 'List\ndev-1 device\n', ''),
          );
  });

  tearDown(() => server.stop());

  Future<void> start({
    String? adbPath,
    Duration search = const Duration(hours: 1),
  }) async {
    server = LogcatBridgeServer(
      port: 0,
      adbPath: adbPath,
      locateAdb: () {
        searches++;
        return found;
      },
      adbInstaller: installer,
      adbSearchInterval: search,
      processRunner: runner,
    );
    await server.start();
  }

  Future<(int, Map<String, dynamic>)> send(String method, String path) async {
    final client = HttpClient();
    try {
      final req = await client.openUrl(
        method,
        Uri.parse('http://127.0.0.1:${server.boundPort}$path'),
      );
      final res = await req.close();
      final body = await utf8.decoder.bind(res).join();
      return (
        res.statusCode,
        res.headers.contentType?.mimeType == 'application/json'
            ? jsonDecode(body) as Map<String, dynamic>
            : <String, dynamic>{'text': body},
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<(int, Map<String, dynamic>)> install() =>
      send('POST', '/api/adb/install?acceptLicense=true');

  Future<void> until(bool Function() condition) async {
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) fail('timed out');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  test('says that adb is missing and does not try to run it', () async {
    await start();

    final (code, body) = await send('GET', '/api/adb/status');
    expect(code, HttpStatus.ok);
    expect(body, {
      'state': 'missing',
      'canInstall': true,
      'downloadSize': installer.package!.size,
    });
    expect(runner.calls, isEmpty);
  });

  test('installing connects the phone without a restart', () async {
    await start();

    final (code, body) = await install();

    expect(code, HttpStatus.ok);
    expect(body, {'status': 'ok', 'path': FakeAdbInstaller.path});
    expect(server.adbStatus, AdbStatus.ready);
    await until(() => server.devices.isNotEmpty);
    expect(server.devices.single.serial, 'dev-1');
    expect(
      runner.calls.map((c) => c.executable).toSet(),
      {FakeAdbInstaller.path},
      reason: 'everything has to use the new adb',
    );
  });

  test('needs POST and the acceptance of the terms', () async {
    await start();

    final (get, _) = await send('GET', '/api/adb/install?acceptLicense=true');
    expect(get, HttpStatus.methodNotAllowed);

    final (code, body) = await send('POST', '/api/adb/install');
    expect(code, HttpStatus.badRequest);
    expect(body['message'], contains(kAndroidSdkTermsUrl));
    expect(installer.installs, 0);
  });

  test('two requests share one download, progress is broadcast', () async {
    await start();
    installer.gate = Completer<void>();
    final ws = await WebSocket.connect('ws://127.0.0.1:${server.boundPort}/ws');
    final states = <String>[];
    ws.listen((raw) {
      final msg = jsonDecode(raw as String) as Map<String, dynamic>;
      if (msg['type'] != 'status') return;
      final adb = msg['adb'] as Map<String, dynamic>;
      states.add('${adb['state']} ${adb['progress']}');
    });

    final both = [install(), install()];
    await until(() => states.contains('installing 0.5'));
    final (_, during) = await send('GET', '/api/adb/status');
    expect(during['state'], 'installing');

    installer.gate!.complete();
    for (final (code, _) in await Future.wait(both)) {
      expect(code, HttpStatus.ok);
    }
    expect(installer.installs, 1);
    await until(() => states.contains('ready null'));
    expect(states.first, 'missing null');
    expect(states, contains('installing null'));
    await ws.close();
  });

  test('a failure is reported and can be retried', () async {
    await start();
    installer.error = 'no network';

    final (code, body) = await install();
    expect(code, HttpStatus.internalServerError);
    expect(body, {'status': 'error', 'message': 'no network'});
    expect(server.adbStatus.state, AdbState.missing);
    expect(server.adbStatus.message, 'no network');
    expect(server.adbStatus.canInstall, isTrue);

    installer.error = null;
    expect((await install()).$1, HttpStatus.ok);
    expect(server.adbStatus, AdbStatus.ready);
  });

  test('an adb the user installs meanwhile is picked up', () async {
    await start(search: const Duration(milliseconds: 10));
    await until(() => searches > 2);
    expect(server.devices, isEmpty);

    found = '/usr/bin/adb';
    await until(() => server.devices.isNotEmpty);
    expect(server.adbPath, '/usr/bin/adb');

    final after = searches;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(searches, after, reason: 'no reason to keep looking');
  });

  test('where nothing can be downloaded, it says what to do', () async {
    installer = FakeAdbInstaller(
      host: const HostPlatform(os: HostOs.linux, arch: 'arm64'),
    );
    await start();
    expect(server.adbStatus.canInstall, isFalse);
    expect(server.adbStatus.message, contains('sudo apt install adb'));
  });

  test('a given adb path is used as it is', () async {
    await start(adbPath: 'my-adb');
    expect(searches, 0);
    expect(server.adbStatus, AdbStatus.ready);

    final (code, body) = await install();
    expect(code, HttpStatus.ok);
    expect(body['path'], 'my-adb');
    expect(installer.installs, 0);
  });

  group('phones Linux does not let adb open', () {
    const lines = {
      'R58M123456A   no permissions (missing udev rules? user is in the '
              'plugdev group); see [http://developer.android.com/tools/'
              'device.html] usb:1-2 transport_id:4':
          'R58M123456A',
      '????????????\tno permissions (user in plugdev group; are your udev '
              'rules wrong?); see [http://example.test]':
          '????????????',
      'no permissions; see [http://example.test]': 'unknown device',
    };
    lines.forEach((line, serial) {
      test('are listed: $serial', () {
        final device = AdbTracker.parseAdbDevicesOutput('List\n$line\n').single;
        expect(device.serial, serial);
        expect(device.isAuthorized, isFalse);
        expect(device.toDeviceInfo().lacksUsbPermission, isTrue);
        expect(device.toDeviceInfo().label, '$serial [No USB permission]');
      });
    });

    test('are reported, but no command is run on them', () async {
      runner.onRun(
        'devices -l',
        (_) async =>
            ProcessResult(1, 0, 'List\n${lines.keys.elementAt(1)}\n', ''),
      );
      await start(adbPath: 'adb');
      final ws = await WebSocket.connect(
        'ws://127.0.0.1:${server.boundPort}/ws',
      );
      final status = await ws
          .map((raw) => jsonDecode(raw as String) as Map<String, dynamic>)
          .firstWhere((m) => m['type'] == 'status');

      expect(status['status'], 'no USB permission');
      expect(
        (status['devices'] as List).single,
        containsPair('state', 'no permissions'),
      );
      expect(server.sessions, isEmpty);
      expect(runner.calls.where((c) => c.arguments.contains('-s')), isEmpty);
    });
  });
}
