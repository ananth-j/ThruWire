import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/core/theme/theme.dart';
import 'package:thruwire/features/mirroring/mirror_controller.dart';
import 'package:thruwire/features/mirroring/widgets/screen_mirror_view.dart';

void main() {
  const channel = MethodChannel('ThruWire/scrcpy_embed');
  MirrorController.defaultUseNativeRenderer = false;

  late MirrorController controller;
  late List<Map<dynamic, dynamic>> attachCalls;
  late bool Function(Map<dynamic, dynamic> args) onAttach;

  setUp(() {
    controller = MirrorController(useNativeRenderer: false);
    attachCalls = [];
    onAttach = (_) => true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'attach') {
            final args = Map<dynamic, dynamic>.from(call.arguments as Map);
            attachCalls.add(args);
            return onAttach(args);
          }
          return null;
        });
  });

  tearDown(() {
    controller.isScrcpyRunning.value = false;
    controller.isScrcpyEmbedded.value = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    controller.dispose();
  });

  Future<void> pumpMirror(WidgetTester tester, {double width = 340}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, kDarkModernPalette),
        home: Scaffold(
          body: SizedBox(
            width: width,
            height: 600,
            child: ScreenMirrorView(controller: controller),
          ),
        ),
      ),
    );
  }

  testWidgets('retries attach until the scrcpy window exists, then caches', (
    tester,
  ) async {
    controller.activeSerial = 'dev-1';
    controller.isScrcpyRunning.value = true;
    controller.isScrcpyEmbedded.value = true;

    // First two ticks simulate scrcpy still starting up (FindWindowW -> false).
    var attempts = 0;
    onAttach = (_) => ++attempts >= 3;

    await pumpMirror(tester);

    await tester.pump(const Duration(milliseconds: 250));
    expect(attachCalls, hasLength(1));
    expect(attachCalls.last['title'], 'ThruWire mirror - dev-1');

    await tester.pump(const Duration(milliseconds: 250));
    expect(attachCalls, hasLength(2));

    await tester.pump(const Duration(milliseconds: 250));
    expect(attachCalls, hasLength(3));

    // Once attached succeeds, identical bounds should not call attach again.
    await tester.pump(const Duration(milliseconds: 750));
    expect(attachCalls, hasLength(3));
  });

  testWidgets('re-attaches when pane size or active serial changes', (
    tester,
  ) async {
    controller.activeSerial = 'dev-1';
    controller.isScrcpyRunning.value = true;
    controller.isScrcpyEmbedded.value = true;

    // Height is 600; 9/19.5 aspect ratio wants ~277 logical px width, so
    // 200 and 260 are both width-constrained.
    await pumpMirror(tester, width: 200);
    await tester.pump(const Duration(milliseconds: 250));
    expect(attachCalls, hasLength(1));
    final firstWidth = attachCalls.last['width'] as int;

    await pumpMirror(tester, width: 260);
    await tester.pump(const Duration(milliseconds: 250));
    expect(attachCalls, hasLength(2));
    expect(attachCalls.last['width'] as int, greaterThan(firstWidth));

    controller.activeSerial = 'dev-2';
    await tester.pump(const Duration(milliseconds: 250));
    expect(attachCalls, hasLength(3));
    expect(attachCalls.last['title'], 'ThruWire mirror - dev-2');
  });

  testWidgets('retries after PlatformException and disables on MissingPlugin', (
    tester,
  ) async {
    controller.activeSerial = 'dev-1';
    controller.isScrcpyRunning.value = true;
    controller.isScrcpyEmbedded.value = true;

    var calls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'attach') {
            calls++;
            if (calls == 1) {
              throw PlatformException(
                code: 'set_parent_failed',
                message: 'Access denied',
              );
            }
            if (calls == 2) return true;
          }
          return null;
        });

    await pumpMirror(tester);
    await tester.pump(const Duration(milliseconds: 250));
    expect(calls, 1);
    expect(controller.errorMessage.value, contains('Access denied'));

    await tester.pump(const Duration(milliseconds: 250));
    expect(calls, 2);

    // Cached now that attach returned true.
    await tester.pump(const Duration(milliseconds: 500));
    expect(calls, 2);

    // MissingPluginException clears embedded mode and stops retrying.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          throw MissingPluginException();
        });
    controller.activeSerial = 'dev-2';
    await tester.pump(const Duration(milliseconds: 250));
    expect(controller.isScrcpyEmbedded.value, isFalse);
    expect(
      controller.errorMessage.value,
      'This app build cannot embed the scrcpy window.',
    );
  });

  testWidgets('clears cached attachment after embedding is turned off', (
    tester,
  ) async {
    controller.activeSerial = 'dev-1';
    controller.isScrcpyRunning.value = true;
    controller.isScrcpyEmbedded.value = true;

    await pumpMirror(tester);
    await tester.pump(const Duration(milliseconds: 250));
    expect(attachCalls, hasLength(1));

    controller.isScrcpyEmbedded.value = false;
    await tester.pump(const Duration(milliseconds: 250));
    expect(attachCalls, hasLength(1));

    controller.isScrcpyEmbedded.value = true;
    await tester.pump(const Duration(milliseconds: 250));
    expect(attachCalls, hasLength(2));
  });
}
