import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/features/logcat/widgets/status_bar.dart';
import 'package:thruwire/core/theme/palette.dart';

Widget _host(Widget child, {double width = 1280}) => MaterialApp(
  theme: buildAppTheme(Brightness.dark, kDarkModernPalette),
  home: Scaffold(body: SizedBox(width: width, child: child)),
);

LogcatStatusBar _bar({String? note}) => LogcatStatusBar(
  connection: 'live',
  serverStatus: 'streaming logcat',
  activeDevice: null,
  devices: const [],
  appPid: null,
  paused: false,
  autoScroll: true,
  visibleCount: 1,
  totalCount: 2,
  connectionNote: note,
);

void main() {
  const note =
      'Port 8080 is in use by another program; bridge is on port 51234';

  testWidgets('shows the bridge note when there is one', (tester) async {
    await tester.pumpWidget(_host(_bar(note: note)));

    expect(find.text(note), findsOneWidget);
    expect(find.text('streaming logcat'), findsOneWidget);
  });

  testWidgets('shows nothing extra without a note', (tester) async {
    await tester.pumpWidget(_host(_bar()));

    expect(find.textContaining('Port 8080'), findsNothing);
  });

  testWidgets(
    'a long note on a narrow window truncates instead of overflowing',
    (tester) async {
      // A RenderFlex overflow is reported as a test failure by flutter_test.
      await tester.pumpWidget(_host(_bar(note: note * 3), width: 420));

      expect(tester.takeException(), isNull);
      expect(find.byType(Tooltip), findsOneWidget);
    },
  );
}
