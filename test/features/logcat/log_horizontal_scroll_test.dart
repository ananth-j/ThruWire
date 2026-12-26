import 'package:thruwire/core/theme/palette.dart';
import 'package:thruwire/features/logcat/models/column_config.dart';
import 'package:thruwire/features/logcat/widgets/log_table_view.dart';
import 'package:thruwire/protocol/models/log_entry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late ScrollController vertical;

  Future<void> pump(WidgetTester tester, {required bool wrap}) {
    final entries = [
      for (var i = 0; i < 100; i++)
        LogEntry(
          seq: i,
          time: '10-18 10:00:00.000',
          pid: 1,
          tid: 1,
          level: 'I',
          tag: 'Tag',
          msg: i == 0 ? 'word ' * 200 : 'short $i',
        ),
    ];
    return tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark, kDarkModernPalette),
        home: Scaffold(
          body: LogTableView(
            entries: entries,
            totalLinesCount: entries.length,
            columns: LogColumnConfig.standard,
            wrap: wrap,
            autoScroll: true,
            scrollController: vertical,
            appPid: null,
            packageFilter: '',
            onCopy: (_) {},
            onFilterTag: (_) {},
            onFilterPackage: (_) {},
            onScrollToEnd: () {},
            onUpdateColumns: (_) {},
          ),
        ),
      ),
    );
  }

  ScrollPosition horizontal(WidgetTester tester) =>
      tester
          .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
          .controller!
          .position;

  setUp(() => vertical = ScrollController());
  tearDown(() => vertical.dispose());

  testWidgets('unwrapped rows scroll sideways with the header', (tester) async {
    await pump(tester, wrap: false);
    await tester.pumpAndSettle();
    expect(horizontal(tester).maxScrollExtent, greaterThan(0));
    final before = tester.getTopLeft(find.text('TIME')).dx;
    final button = tester.getTopLeft(find.byIcon(Icons.view_column_outlined));

    horizontal(tester).jumpTo(100);
    await tester.pumpAndSettle();

    expect(tester.getTopLeft(find.text('TIME')).dx, before - 100);
    expect(tester.getTopLeft(find.byIcon(Icons.view_column_outlined)), button);
    expect(vertical.offset, 0);
  });

  testWidgets('turning wrap on removes the sideways scroll', (tester) async {
    await pump(tester, wrap: false);
    await tester.pumpAndSettle();
    final start = tester.getTopLeft(find.text('TIME')).dx;
    horizontal(tester).jumpTo(100);
    await tester.pumpAndSettle();

    await pump(tester, wrap: true);
    await tester.pumpAndSettle();

    expect(horizontal(tester).maxScrollExtent, 0);
    expect(tester.getTopLeft(find.text('TIME')).dx, start);
  });
}
