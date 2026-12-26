import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/core/theme/theme.dart';
import 'package:thruwire/features/devices/widgets/setup_panels.dart';
import 'package:thruwire/protocol/models/adb_status.dart';

void main() {
  var installs = 0;
  var terms = 0;
  setUp(() => installs = terms = 0);

  Future<void> show(WidgetTester tester, Widget panel, {Size? size}) async {
    if (size != null) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, kDarkModernPalette),
        home: Scaffold(body: panel),
      ),
    );
  }

  AdbSetupPanel panel(AdbStatus status) => AdbSetupPanel(
    status: status,
    onInstall: () => installs++,
    onOpenTerms: () => terms++,
  );

  testWidgets('offers the download together with the terms', (tester) async {
    await show(
      tester,
      panel(
        const AdbStatus(
          AdbState.missing,
          canInstall: true,
          downloadSize: 16597626,
        ),
      ),
    );

    expect(find.text('ADB is not installed'), findsOneWidget);
    expect(find.textContaining('17 MB'), findsOneWidget);
    expect(find.text(kAndroidSdkTermsUrl), findsOneWidget);

    await tester.tap(find.text('Read the terms'));
    expect((terms, installs), (1, 0));
    await tester.tap(find.text('Accept & Install'));
    expect((terms, installs), (1, 1));
  });

  testWidgets('shows how far the download is', (tester) async {
    await show(
      tester,
      panel(
        const AdbStatus(
          AdbState.installing,
          canInstall: true,
          downloadSize: 10000000,
          progress: 0.4,
        ),
      ),
    );
    expect(find.text('Downloading... 4 MB of 10 MB'), findsOneWidget);
    expect(find.text('Accept & Install'), findsNothing);

    await show(
      tester,
      panel(const AdbStatus(AdbState.installing, canInstall: true)),
    );
    expect(find.text('Checking and unpacking...'), findsOneWidget);
  });

  testWidgets('after an error it can be retried', (tester) async {
    await show(
      tester,
      panel(
        const AdbStatus(
          AdbState.missing,
          canInstall: true,
          message: 'Could not reach dl.google.com.',
        ),
      ),
    );
    expect(find.text('Could not reach dl.google.com.'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    expect(installs, 1);
  });

  testWidgets('without a download it only explains', (tester) async {
    await show(
      tester,
      panel(const AdbStatus(AdbState.missing, message: 'sudo apt install adb')),
    );
    expect(find.text('sudo apt install adb'), findsOneWidget);
    expect(find.byType(ElevatedButton), findsNothing);
  });

  testWidgets('Linux USB help copies the command that was clicked', (
    tester,
  ) async {
    final copied = <String>[];
    await show(
      tester,
      UsbPermissionPanel(onCopy: copied.add),
      size: const Size(900, 900),
    );
    await tester.tap(find.byTooltip('Copy').first);
    await tester.tap(find.byTooltip('Copy').last);
    expect(copied, [
      UsbPermissionPanel.debianCommand,
      UsbPermissionPanel.groupCommand,
    ]);
  });

  testWidgets('both fit a very small window', (tester) async {
    // An overflow is reported as a test failure by flutter_test.
    const small = Size(320, 240);
    await show(
      tester,
      panel(
        AdbStatus(AdbState.missing, canInstall: true, message: 'long ' * 60),
      ),
      size: small,
    );
    await show(tester, UsbPermissionPanel(onCopy: (_) {}), size: small);
    expect(tester.takeException(), isNull);
  });
}
