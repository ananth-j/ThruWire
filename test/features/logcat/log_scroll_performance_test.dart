import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/features/logcat/logcat_controller.dart';
import 'package:thruwire/features/logcat/widgets/log_row.dart';
import 'package:thruwire/features/logcat/widgets/log_table_view.dart';
import 'package:thruwire/main.dart';
import 'package:thruwire/protocol/messages.dart';

LogEntry _entry(int seq) => LogEntry(
  seq: seq,
  time: '12-24 10:00:00.000',
  pid: 100,
  tid: 101,
  level: 'I',
  tag: 'Tag${seq % 20}',
  // Mixed lengths so wrapped rows have different heights.
  msg: 'message $seq ${'lorem ipsum dolor ' * (seq % 12)}',
  pkg: 'com.example.app',
);

void main() {
  for (final wrap in [true, false]) {
    testWidgets('large log list only builds rows near viewport (wrap=$wrap)', (
      tester,
    ) async {
      final scroll = ScrollController();
      final notifier = ValueNotifier<List<LogEntry>>(
        List.generate(8000, _entry),
      );
      addTearDown(scroll.dispose);
      addTearDown(notifier.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LogTableView(
              entries: notifier.value,
              entriesNotifier: notifier,
              totalLinesCount: 8000,
              columns: const LogColumnConfig(),
              wrap: wrap,
              autoScroll: true,
              scrollController: scroll,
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

      var built = 0;
      debugOnRebuildDirtyWidget = (element, _) {
        if (element.widget is LogRow) built++;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = null);

      Future<int> measure(String label, void Function() action) async {
        built = 0;
        final sw = Stopwatch()..start();
        action();
        await tester.pump();
        debugPrint(
          'wrap=$wrap $label: $built rows, ${sw.elapsedMilliseconds}ms',
        );
        return built;
      }

      final jump = await measure(
        'jump to end',
        () => scroll.jumpTo(scroll.position.maxScrollExtent),
      );
      // Auto-scroll jumps once per batch, so a single jump must reach the end.
      expect(find.byKey(const ValueKey(7999)), findsOneWidget);
      expect(scroll.offset, closeTo(scroll.position.maxScrollExtent, 1));
      final trim = await measure('trim 50 + append 50', () {
        notifier.value = List.generate(8000, (i) => _entry(i + 50));
      });
      final up = await measure('jump to middle', () {
        scroll.jumpTo(scroll.position.maxScrollExtent / 2);
      });
      debugOnRebuildDirtyWidget = null;

      expect(jump, lessThan(300));
      expect(trim, lessThan(300));
      expect(up, lessThan(300));
    });
  }

  testWidgets('wrapped list stays pinned to the end while logs stream', (
    tester,
  ) async {
    final controller = LogcatController(maxLines: 500);
    addTearDown(controller.dispose);
    final tab = controller.activeTab;
    expect(tab.wrap, isTrue);
    controller.setNoiseMode(NoiseFilterMode.showAll);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: controller,
            builder:
                (context, _) => LogTableView(
                  entries: tab.visible,
                  entriesNotifier: tab.visibleNotifier,
                  totalLinesCount: tab.lines.length,
                  columns: const LogColumnConfig(),
                  wrap: tab.wrap,
                  autoScroll: tab.autoScroll,
                  scrollController: tab.scrollController,
                  appPid: null,
                  packageFilter: '',
                  onCopy: (_) {},
                  onFilterTag: (_) {},
                  onFilterPackage: (_) {},
                  onScrollToEnd: controller.scrollToEnd,
                  onUpdateColumns: (_) {},
                ),
          ),
        ),
      ),
    );

    // 30 batches of 50 passes the 500-line cap, so front trimming is covered.
    for (var b = 0; b < 30; b++) {
      final attached = tab.scrollController.hasClients;
      controller.handleMessage(
        LogBatchMessage(List.generate(50, (i) => _entry(b * 50 + i))),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      expect(tab.autoScroll, isTrue, reason: 'batch $b');
      // The first batch only creates the list; pinning starts with the next one.
      if (!attached) continue;
      expect(
        find.byKey(ValueKey(b * 50 + 49)),
        findsOneWidget,
        reason: 'batch $b',
      );
    }

    // Scrolling up must release the pin; "scroll to end" must restore it.
    await tester.drag(find.byType(LogTableView), const Offset(0, 600));
    await tester.pump();
    expect(tab.autoScroll, isFalse);
    controller.scrollToEnd();
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey(1499)), findsOneWidget);
    expect(tab.autoScroll, isTrue);
  });
}
