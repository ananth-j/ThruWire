import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/bridge/server/bridge_server.dart';
import 'package:thruwire/bridge/server/runners/process_runner.dart';

/// Android ends `screenrecord` by itself after 3 minutes. The video must
/// survive that, and clients must be told.
void main() {
  const mp4 = [0x00, 0x00, 0x00, 0x20, 0x66, 0x74, 0x79, 0x70];
  late FakeProcessRunner runner;
  late LogcatBridgeServer server;
  late FakeProcess recorder;
  late HttpClient client;
  late WebSocket ws;
  late List<Map<String, dynamic>> reported;
  var starts = 0;

  /// Collects what every status says about the recording, without repeats.
  Future<WebSocket> connect(List<Map<String, dynamic>> into) async {
    final socket = await WebSocket.connect(
      'ws://127.0.0.1:${server.boundPort}/ws',
    );
    socket.listen((raw) {
      final msg = jsonDecode(raw as String) as Map<String, dynamic>;
      if (msg['type'] != 'status') return;
      final recordings = msg['recordings'] as List;
      final now =
          recordings.isEmpty
              ? {'state': 'idle'}
              : recordings.single as Map<String, dynamic>;
      if (into.isEmpty || into.last['state'] != now['state']) into.add(now);
    });
    return socket;
  }

  setUp(() async {
    starts = 0;
    recorder = FakeProcess();
    runner =
        FakeProcessRunner()
          ..onStart('track-devices', (_) async => FakeProcess())
          ..onStart('screenrecord', (_) async {
            starts++;
            return recorder;
          })
          ..onStart('logcat', (_) async => FakeProcess())
          ..onRun(
            'devices -l',
            (_) async => ProcessResult(
              1,
              0,
              'List of devices attached\ndev-1 device model:Pixel\n',
              '',
            ),
          )
          ..onRun('pull', (args) async {
            await File(args.last).writeAsBytes(mp4);
            return ProcessResult(2, 0, '', '');
          });
    server = LogcatBridgeServer(port: 0, adbPath: 'adb', processRunner: runner);
    await server.start();
    client = HttpClient();
    reported = [];
    ws = await connect(reported);
  });

  tearDown(() async {
    await ws.close();
    client.close(force: true);
    await server.stop();
  });

  Future<({int status, List<int> body})> post(String path) async {
    final req = await client.postUrl(
      Uri.parse('http://127.0.0.1:${server.boundPort}$path?serial=dev-1'),
    );
    final res = await req.close();
    final body = <int>[];
    await for (final chunk in res) {
      body.addAll(chunk);
    }
    return (status: res.statusCode, body: body);
  }

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 100));
  List<Object?> states() => [for (final m in reported) m['state']];
  bool ran(String text) => runner.calls.any((c) => '$c'.contains(text));

  test('a recording the device ended can still be collected', () async {
    expect((await post('/api/record/start')).status, HttpStatus.ok);
    recorder.completeExit(0);
    await settle();
    expect(states(), ['idle', 'starting', 'recording', 'finished']);

    runner.calls.clear();
    final stop = await post('/api/record/stop');
    expect(stop.status, HttpStatus.ok);
    expect(stop.body, mp4);
    expect(ran('pkill'), isFalse, reason: 'nothing is left to stop');

    await settle();
    expect(states().skip(3), ['finished', 'stopping', 'idle']);
  });

  test('an uncollected recording is not overwritten by a new one', () async {
    await post('/api/record/start');
    recorder.completeExit(0);
    await settle();

    runner.calls.clear();
    final second = await post('/api/record/start');
    expect(second.status, HttpStatus.conflict);
    expect(utf8.decode(second.body), contains('not been saved'));
    expect(starts, 1);
    expect(ran('rm -f'), isFalse, reason: 'the video must stay on the device');

    // Once collected, recording works again.
    expect((await post('/api/record/stop')).status, HttpStatus.ok);
    recorder = FakeProcess();
    expect((await post('/api/record/start')).status, HttpStatus.ok);
  });

  test('a normal stop never reports "finished"', () async {
    runner.onRun('pkill -2 screenrecord', (_) async {
      if (starts > 0) recorder.completeExit(0);
      return ProcessResult(1, 0, '', '');
    });
    await post('/api/record/start');
    expect((await post('/api/record/stop')).body, mp4);
    await settle();
    expect(states(), ['idle', 'starting', 'recording', 'stopping', 'idle']);
  });

  test('a client connecting mid-recording is told about it', () async {
    await post('/api/record/start');
    final late = <Map<String, dynamic>>[];
    final socket = await connect(late);
    await settle();
    expect(late.single['state'], 'recording');
    expect(late.single['serial'], 'dev-1');
    expect(late.single['limitSeconds'], 180);
    expect(DateTime.tryParse(late.single['startedAt'] as String), isNotNull);
    await socket.close();
  });

  test('two stops at once both receive the video', () async {
    await post('/api/record/start');
    recorder.completeExit(0);
    await settle();
    runner.calls.clear();
    final stops = await Future.wait([
      post('/api/record/stop'),
      post('/api/record/stop'),
    ]);
    expect(stops.map((s) => s.body), [mp4, mp4]);
    expect(runner.calls.where((c) => '$c'.contains(' pull ')), hasLength(1));
  });

  test('a stop that fails does not block the next recording', () async {
    runner.onRun('pull', (_) async => throw const ProcessException('adb', []));
    await post('/api/record/start');
    recorder.completeExit(0);
    await settle();
    expect(
      (await post('/api/record/stop')).status,
      HttpStatus.internalServerError,
    );
    recorder = FakeProcess();
    expect((await post('/api/record/start')).status, HttpStatus.ok);
  });
}
