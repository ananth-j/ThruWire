import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/features/mirroring/widgets/screenshot_dialog.dart';
import 'package:thruwire/core/theme/palette.dart';

// Valid 1x1 transparent PNG
final Uint8List _samplePngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

Widget _wrapDialog(Widget dialog) {
  return MaterialApp(
    theme: buildAppTheme(Brightness.dark, kDarkModernPalette),
    home: Scaffold(body: dialog),
  );
}

void main() {
  group('ScreenshotDialog', () {
    testWidgets('renders Copy to Clipboard button and triggers onCopy', (
      tester,
    ) async {
      Uint8List? copiedBytes;
      bool saved = false;

      await tester.pumpWidget(
        _wrapDialog(
          ScreenshotDialog(
            bytes: _samplePngBytes,
            serial: 'pixel-8',
            onSave: (_) async {
              saved = true;
            },
            onCopy: (bytes) async {
              copiedBytes = bytes;
            },
          ),
        ),
      );

      expect(find.text('Screenshot'), findsOneWidget);
      expect(find.text('pixel-8'), findsOneWidget);
      expect(find.text('Copy to Clipboard'), findsOneWidget);
      expect(find.text('Save to Downloads'), findsOneWidget);
      expect(find.text('Close'), findsOneWidget);

      await tester.tap(find.text('Copy to Clipboard'));
      await tester.pump();

      expect(copiedBytes, equals(_samplePngBytes));
      expect(saved, isFalse);
      expect(find.text('Copied!'), findsOneWidget);
      expect(find.byIcon(Icons.check), findsOneWidget);

      // Resets back to "Copy to Clipboard" after 2 seconds
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Copy to Clipboard'), findsOneWidget);
      expect(find.byIcon(Icons.copy), findsOneWidget);
    });

    testWidgets('Ctrl+C triggers copy to clipboard', (tester) async {
      Uint8List? copiedBytes;

      await tester.pumpWidget(
        _wrapDialog(
          ScreenshotDialog(
            bytes: _samplePngBytes,
            serial: 'pixel-8',
            onSave: (_) async {},
            onCopy: (bytes) async {
              copiedBytes = bytes;
            },
          ),
        ),
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      expect(copiedBytes, equals(_samplePngBytes));
      expect(find.text('Copied!'), findsOneWidget);

      // Clean up reset timer before widget disposal
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('displays inline error when onCopy fails', (tester) async {
      await tester.pumpWidget(
        _wrapDialog(
          ScreenshotDialog(
            bytes: _samplePngBytes,
            serial: 'pixel-8',
            onSave: (_) async {},
            onCopy: (_) async {
              throw Exception('xclip not installed');
            },
          ),
        ),
      );

      await tester.tap(find.text('Copy to Clipboard'));
      await tester.pump();

      expect(find.text('xclip not installed'), findsOneWidget);
      expect(find.text('Copy to Clipboard'), findsOneWidget);
    });

    testWidgets('omits Copy to Clipboard button when onCopy is null', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapDialog(
          ScreenshotDialog(
            bytes: _samplePngBytes,
            serial: 'pixel-8',
            onSave: (_) async {},
          ),
        ),
      );

      expect(find.text('Copy to Clipboard'), findsNothing);
      expect(find.text('Save to Downloads'), findsOneWidget);
    });
  });
}
