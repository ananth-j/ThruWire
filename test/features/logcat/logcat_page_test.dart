import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:thruwire/app.dart';
import 'package:thruwire/bridge/bridge_connection.dart';
import 'package:thruwire/bridge/bridge_manager.dart';
import 'package:thruwire/bridge/server/bridge_server.dart';
import 'package:thruwire/bridge/server/runners/process_runner.dart';
import 'package:thruwire/core/theme/theme.dart';
import 'package:thruwire/core/utils/export_io.dart';
import 'package:thruwire/features/devices/widgets/device_picker.dart';
import 'package:thruwire/features/logcat/pages/logcat_page.dart';
import 'package:thruwire/features/mirroring/mirror_controller.dart';

/// The page wired to a real bridge over real sockets; only adb is fake.
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    MirrorController.defaultUseNativeRenderer = false;
  });

  /// flutter_test replaces HttpClient with a stub that always answers 400.
  void useRealHttp() {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() condition,
    String what,
  ) async {
    final deadline = DateTime.now().add(const Duration(seconds: 6));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) fail('Timed out waiting for $what');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  bool shown(Finder finder) => finder.evaluate().isNotEmpty;

  /// Runs [body] with the page connected to a bridge for two fake phones.
  Future<void> withPage(
    WidgetTester tester,
    Future<void> Function(_Rig rig) body,
  ) async {
    useRealHttp();
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      final rig = _Rig();
      await rig.start();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark, kDarkModernPalette),
          home: LogcatPage(
            themeChoice: AppThemeChoice.androidStudio,
            onThemeChoice: (_) {},
            connection: BridgeConnection(
              ensureBridge: () async => rig.connectTo,
              reconnectDelayFor: (_) => const Duration(milliseconds: 50),
            ),
          ),
        ),
      );
      await pumpUntil(
        tester,
        () => shown(find.byTooltip(RegExp('Record Screen on One'))),
        'the device to show up',
      );
      await body(rig);
      await tester.pumpWidget(const SizedBox());
      await rig.stop();
    });
  }

  final idleButton = find.byIcon(Icons.fiber_manual_record);
  final stopButton = find.byIcon(Icons.stop_circle);
  Finder tip(String text) => find.byTooltip(RegExp(RegExp.escape(text)));

  Future<void> record(WidgetTester tester) async {
    await tester.tap(idleButton);
    await pumpUntil(tester, () => shown(stopButton), 'recording to start');
  }

  Future<void> pickDevice(WidgetTester tester, String label) async {
    await tester.tap(find.byType(DevicePicker));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500)); // the menu opens
    await tester.tap(find.text(label).last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  List<String> saved() => [
    for (final f in Directory(exportDirectoryOverride!).listSync())
      if (f.path.endsWith('.mp4')) f.uri.pathSegments.last,
  ];
  setUp(() {
    for (final f in Directory(exportDirectoryOverride!).listSync()) {
      f.deleteSync();
    }
  });

  testWidgets(
    'a recording ended by the device is saved, for the right device',
    (tester) async {
      await withPage(tester, (rig) async {
        await record(tester);

        // The user moves on to the other device; then Android's limit hits.
        await pickDevice(tester, 'Two (dev-2)');
        rig.recorders['dev-1']!.completeExit(0);

        await pumpUntil(tester, () => saved().isNotEmpty, 'the video file');
        expect(saved().single, startsWith('screenrecord_dev-1_'));
        await pumpUntil(
          tester,
          () => !shown(tip('Also recording')) && shown(idleButton),
          'the indicator to clear',
        );
      });
    },
  );

  testWidgets('starting and saving are shown, and clicks do nothing then', (
    tester,
  ) async {
    await withPage(tester, (rig) async {
      await tester.tap(idleButton);
      await tester.pump();
      expect(tip('Starting the recording on One (dev-1)'), findsOneWidget);
      await tester.tap(tip('Starting the recording'));
      await pumpUntil(tester, () => shown(stopButton), 'recording to start');
      expect(rig.started, ['dev-1']);
      expect(find.textContaining('Could not'), findsNothing);

      rig.pullGate = Completer();
      await tester.tap(stopButton);
      await tester.pump();
      expect(tip('Saving the recording on One (dev-1)'), findsOneWidget);
      expect(tip('REC'), findsNothing, reason: 'the time must not run on');
      await tester.tap(tip('Saving the recording'));
      await pumpUntil(tester, () => rig.pulls == 1, 'the pull');
      expect(tip('Saving the recording'), findsOneWidget);

      rig.pullGate!.complete();
      await pumpUntil(tester, () => shown(idleButton), 'saving to end');
      expect(saved(), hasLength(1));
      expect(rig.pulls, 1);
      expect(rig.started, ['dev-1'], reason: 'the clicks started nothing');
    });
  });

  // adb notices an unplugged phone in two places, in either order.
  for (final recorderNoticesFirst in [false, true]) {
    testWidgets('unplugging while recording reports the loss '
        '(${recorderNoticesFirst ? 'recorder' : 'device list'} first)', (
      tester,
    ) async {
      await withPage(tester, (rig) async {
        await record(tester);
        rig.unplug('dev-1', recorderFirst: recorderNoticesFirst);
        await pumpUntil(
          tester,
          () => shown(
            find.textContaining(
              recorderNoticesFirst
                  ? 'Could not save the recording on One (dev-1)'
                  : 'One (dev-1) was disconnected while recording',
            ),
          ),
          'the message',
        );
        await pumpUntil(tester, () => shown(idleButton), 'the button');
        expect(saved(), isEmpty);
      });
    });
  }

  testWidgets('a bridge crash does not leave the button recording', (
    tester,
  ) async {
    await withPage(tester, (rig) async {
      await record(tester);
      await rig.crash();
      await pumpUntil(tester, () => shown(idleButton), 'the button to clear');
      await pumpUntil(
        tester,
        () => shown(
          find.textContaining('The recording on One (dev-1) ended before'),
        ),
        'the message',
      );
    });
  });

  testWidgets('a lost connection alone does not end the recording', (
    tester,
  ) async {
    await withPage(tester, (rig) async {
      await record(tester);
      rig.cutConnections();
      await pumpUntil(tester, () => rig.connections == 2, 'the reconnect');
      // The page can only learn of this through the new connection.
      rig.unplug('dev-2', recorderFirst: false);
      await pumpUntil(
        tester,
        () => !shown(find.text('Two (dev-2)', skipOffstage: false)),
        'the page to catch up',
      );
      expect(stopButton, findsOneWidget);
      expect(find.textContaining('ended before'), findsNothing);
    });
  });

  testWidgets('with two phones the button follows the selected one', (
    tester,
  ) async {
    await withPage(tester, (rig) async {
      await record(tester);
      await pickDevice(tester, 'Two (dev-2)');
      await pumpUntil(
        tester,
        () => shown(tip('Record Screen on Two (dev-2)')),
        'the button to switch',
      );
      expect(tip('Also recording: One (dev-1)'), findsOneWidget);

      await record(tester);
      await tester.tap(stopButton);
      await pumpUntil(tester, () => saved().length == 1, 'the first video');
      expect(saved().single, startsWith('screenrecord_dev-2_'));

      await pickDevice(tester, 'One (dev-1)');
      await pumpUntil(
        tester,
        () => shown(tip('on One (dev-1)')),
        'dev-1 again',
      );
      expect(stopButton, findsOneWidget, reason: 'it is still recording');
      await tester.tap(stopButton);
      await pumpUntil(tester, () => saved().length == 2, 'the second video');
      await pumpUntil(tester, () => shown(idleButton), 'the button to clear');
    });
  });

  testWidgets('quitting the app stops its bridge', (tester) async {
    useRealHttp();
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = probe.port;
      await probe.close();
      // Already running when the app starts, so the app adopts it.
      final bridge = await ensureBridgeRunning(port: port);
      expect((bridge.ok, bridge.external), (true, false));

      await tester.pumpWidget(const LogcatApp());
      await tester.pump();

      expect(await tester.binding.handleRequestAppExit(), AppExitResponse.exit);
      await expectLater(
        Socket.connect('127.0.0.1', port),
        throwsA(isA<SocketException>()),
      );
      await tester.pumpWidget(const SizedBox());
    });
  });
}

/// A real bridge with two fake phones, reached through a proxy so that a test
/// can cut the connection.
class _Rig {
  final Map<String, FakeProcess> recorders = {};
  final List<String> started = [];

  /// Holds `adb pull` back until completed.
  Completer<void>? pullGate;
  int pulls = 0;

  /// Connections the page has made.
  int connections = 0;

  /// What `adb devices -l` prints, by serial.
  final Map<String, String> _plugged = {
    'dev-1': 'dev-1 device model:One',
    'dev-2': 'dev-2 device model:Two',
  };
  final StreamController<List<int>> _track = StreamController.broadcast();
  final List<Socket> _sockets = [];
  final List<LogcatBridgeServer> _servers = [];
  late final ServerSocket _proxy;

  BridgeStartResult get connectTo =>
      BridgeStartResult(port: _proxy.port, requestedPort: _proxy.port);

  Future<void> start() async {
    await _startServer();
    // Found through the bridge manager so that HTTP calls use it too. Done
    // before the first frame: building that can outlast the probe's timeout.
    final port = _servers.single.boundPort;
    final bridge = await ensureBridgeRunning(port: port);
    expect(bridge.external, isTrue);

    _proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _proxy.listen((page) async {
      connections++;
      final bridge = await Socket.connect('127.0.0.1', _servers.last.boundPort);
      _sockets.addAll([page, bridge]);
      for (final s in [page, bridge]) {
        unawaited(s.done.catchError((_) {}));
      }
      page.listen(
        bridge.add,
        onDone: bridge.destroy,
        onError: (_) => bridge.destroy(),
      );
      bridge.listen(
        page.add,
        onDone: page.destroy,
        onError: (_) => page.destroy(),
      );
    });
  }

  Future<void> _startServer() async {
    final runner =
        FakeProcessRunner()
          ..onStart(
            'track-devices',
            (_) async => FakeProcess(stdoutStream: _track.stream),
          )
          ..onStart('logcat', (_) async => FakeProcess())
          ..onStart('screenrecord', (args) async {
            started.add(args[1]);
            return recorders[args[1]] = FakeProcess();
          })
          ..onRun('pkill', (args) async {
            recorders.remove(args[1])?.completeExit(0);
            return ProcessResult(1, 0, '', '');
          })
          ..onRun(
            'devices -l',
            (_) async => ProcessResult(
              1,
              0,
              ['List of devices', ..._plugged.values].join('\n'),
              '',
            ),
          )
          ..onRun('pull', (args) async {
            pulls++;
            await pullGate?.future;
            if (!_plugged.containsKey(args[1])) {
              return ProcessResult(1, 1, '', 'device not found');
            }
            await File(args.last).writeAsBytes([1, 2, 3, 4]);
            return ProcessResult(1, 0, '', '');
          });
    final server = LogcatBridgeServer(
      port: 0,
      adbPath: 'adb',
      processRunner: runner,
    );
    await server.start();
    _servers.add(server);
  }

  void unplug(String serial, {required bool recorderFirst}) {
    _plugged.remove(serial);
    if (recorderFirst) {
      recorders[serial]!.completeExit(255);
    } else {
      _track.add(utf8.encode('0000\n'));
    }
  }

  void cutConnections() {
    for (final s in _sockets) {
      s.destroy();
    }
    _sockets.clear();
  }

  /// The page finds a new bridge that knows nothing of the old one.
  Future<void> crash() async {
    await _startServer();
    cutConnections();
  }

  Future<void> stop() async {
    cutConnections();
    await _proxy.close();
    for (final s in _servers) {
      await s.stop();
    }
    await _track.close();
  }
}
