import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/core/theme/theme.dart';
import 'package:thruwire/features/mirroring/capture_service.dart';
import 'package:thruwire/features/mirroring/widgets/record_button.dart';

void main() {
  var clicks = 0;
  setUp(() => clicks = 0);

  Future<String> pump(
    WidgetTester tester,
    RecordingStatus status, {
    List<String> alsoRecording = const [],
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, kDarkModernPalette),
        home: Center(
          child: RecordButton(
            status: status,
            deviceName: 'Pixel (dev-1)',
            alsoRecording: alsoRecording,
            onPressed: () => clicks++,
          ),
        ),
      ),
    );
    await tester.tap(find.byType(RecordButton));
    await tester.pump();
    return tester.widget<Tooltip>(find.byType(Tooltip)).message!;
  }

  RecordingStatus recordingFor(int seconds, {Duration? limit}) =>
      RecordingStatus(
        RecordingPhase.recording,
        elapsed: Duration(seconds: seconds),
        limit: limit,
      );

  testWidgets('idle and recording react to clicks', (tester) async {
    expect(
      await pump(tester, RecordingStatus.idle),
      'Record Screen on Pixel (dev-1) (Ctrl+Shift+R)',
    );
    expect(find.byIcon(Icons.fiber_manual_record), findsOneWidget);
    expect(clicks, 1);

    expect(
      await pump(tester, recordingFor(65)),
      '● REC 01:05 on Pixel (dev-1) — Click to Stop (Ctrl+Shift+R)',
    );
    expect(find.byIcon(Icons.stop_circle), findsOneWidget);
    expect(clicks, 2);
  });

  testWidgets('starting and saving show a spinner and ignore clicks', (
    tester,
  ) async {
    for (final (phase, text) in [
      (RecordingPhase.starting, 'Starting the recording on Pixel (dev-1)...'),
      (RecordingPhase.saving, 'Saving the recording on Pixel (dev-1)...'),
    ]) {
      expect(await pump(tester, RecordingStatus(phase)), text);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byType(Icon), findsNothing);
    }
    expect(clicks, 0);
  });

  testWidgets('the limit is only mentioned when there is one', (tester) async {
    const limit = Duration(minutes: 3);
    expect(
      await pump(tester, recordingFor(159, limit: limit)),
      contains('(Max 3m)'),
    );
    expect(
      await pump(tester, recordingFor(170, limit: limit)),
      contains('(ends by itself in 10s)'),
    );
    expect(
      await pump(tester, recordingFor(181, limit: limit)),
      contains('(ends by itself in 0s)'),
    );

    final unlimited = await pump(tester, recordingFor(300));
    expect(unlimited, contains('05:00'));
    expect(unlimited, isNot(contains('Max')));
    expect(unlimited, isNot(contains('by itself')));
  });

  testWidgets('other devices being recorded are listed', (tester) async {
    expect(
      await pump(tester, RecordingStatus.idle, alsoRecording: ['dev-2']),
      endsWith('\nAlso recording: dev-2'),
    );
  });
}
