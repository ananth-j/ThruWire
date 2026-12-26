import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:thruwire/bridge/bridge_connection.dart';
import 'package:thruwire/bridge/bridge_manager.dart';
import 'package:thruwire/bridge/server/bridge_server.dart';
import 'package:thruwire/bridge/server/runners/process_runner.dart';
import 'package:thruwire/core/theme/theme.dart';
import 'package:thruwire/features/logcat/pages/logcat_page.dart';
import 'package:thruwire/features/logcat/widgets/log_table_view.dart';
import 'package:thruwire/features/mirroring/mirror_controller.dart';

import '../../bridge/fake_adb_installer.dart';

/// The real page and a real bridge on a computer without adb.
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    MirrorController.defaultUseNativeRenderer = false;
  });

  Future<void> withPage(
    WidgetTester tester, {
    String? adbPath,
    FakeAdbInstaller? installer,
    required String devices,
    required Future<void> Function(Future<void> Function(Finder) waitFor) body,
  }) async {
    // flutter_test replaces HttpClient with a stub that always answers 400.
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    Future<void> waitFor(Finder finder) async {
      final deadline = DateTime.now().add(const Duration(seconds: 6));
      while (finder.evaluate().isEmpty) {
        if (DateTime.now().isAfter(deadline)) fail('Timed out: $finder');
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    await tester.runAsync(() async {
      final runner =
          FakeProcessRunner()
            ..onStart('track-devices', (_) async => FakeProcess())
            ..onStart('logcat', (_) async => FakeProcess())
            ..onRun(
              'devices -l',
              (_) async => ProcessResult(1, 0, 'List\n$devices\n', ''),
            );
      final server = LogcatBridgeServer(
        port: 0,
        adbPath: adbPath,
        locateAdb: () => null,
        adbInstaller: installer,
        processRunner: runner,
      );
      await server.start();
      // So that HTTP calls of the page reach this bridge, too.
      final bridge = await ensureBridgeRunning(port: server.boundPort);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark, kDarkModernPalette),
          home: LogcatPage(
            themeChoice: AppThemeChoice.androidStudio,
            onThemeChoice: (_) {},
            connection: BridgeConnection(ensureBridge: () async => bridge),
          ),
        ),
      );
      await body(waitFor);
      await tester.pumpWidget(const SizedBox());
      await stopBridge();
      await server.stop();
    });
  }

  testWidgets('from "not installed" over an error to a connected phone', (
    tester,
  ) async {
    final installer = FakeAdbInstaller()..error = 'no network';
    await withPage(
      tester,
      installer: installer,
      devices: 'dev-1 device model:Pixel',
      body: (waitFor) async {
        await waitFor(find.text('ADB is not installed'));
        expect(find.text('adb not installed'), findsOneWidget); // status bar
        expect(find.byType(LogTableView), findsNothing);
        expect(installer.installs, 0, reason: 'nothing without a click');

        await tester.tap(find.text('Accept & Install'));
        await waitFor(find.text('no network'));

        installer.error = null;
        await tester.tap(find.text('Retry'));
        await waitFor(find.byType(LogTableView));
        await waitFor(find.text('Pixel (dev-1)'));
        expect(find.text('ADB is not installed'), findsNothing);
      },
    );
  });

  testWidgets('a phone without USB permission shows what to do', (
    tester,
  ) async {
    await withPage(
      tester,
      adbPath: 'adb',
      devices: '???????? no permissions (missing udev rules?); see [http://x]',
      body: (waitFor) async {
        await waitFor(find.text('Linux is blocking access to your phone'));
      },
    );
  });
}
