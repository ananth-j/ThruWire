import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/features/logcat/log_tab_layout.dart';
import 'package:thruwire/features/logcat/models/log_tab_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  LogTabLayout layoutWith(int tabs) {
    final layout = LogTabLayout();
    for (var i = 1; i < tabs; i++) {
      final n = layout.takeNumber();
      layout.add(LogTabState(id: 'tab_$n', title: 'Logcat $n'));
    }
    return layout;
  }

  List<String> ids(Iterable<LogTabState> tabs) => [for (final t in tabs) t.id];

  test('splitting puts the tab in the chosen pane and focuses it', () {
    final layout = layoutWith(2);
    layout.split(
      'tab_2',
      LogSplitAxis.vertical,
      putInPrimary: false,
      findSibling: () => fail('tab_1 is the sibling'),
    );
    expect(ids(layout.shown), ['tab_1', 'tab_2']);
    expect(layout.active.id, 'tab_2');

    layout.unsplit();
    expect(ids(layout.shown), ['tab_2'], reason: 'the active tab stays');
    expect(layout.splitAxis, LogSplitAxis.none);
  });

  test('closing one pane leaves the other', () {
    for (final (closed, left) in [('tab_1', 'tab_2'), ('tab_2', 'tab_1')]) {
      final layout = layoutWith(3);
      layout.split(
        'tab_2',
        LogSplitAxis.horizontal,
        putInPrimary: false,
        findSibling: () => fail('not needed'),
      );
      layout.remove((t) => t.id == closed);
      expect(layout.isSplit, isFalse);
      expect(layout.active.id, left);
    }
  });

  test('closing a tab that is not shown keeps the split', () {
    final layout = layoutWith(3);
    layout.split(
      'tab_2',
      LogSplitAxis.horizontal,
      putInPrimary: false,
      findSibling: () => fail('not needed'),
    );
    layout.remove((t) => t.id == 'tab_3');
    expect(ids(layout.shown), ['tab_1', 'tab_2']);
  });

  test('reorder reports whether anything moved', () {
    final layout = layoutWith(3);
    expect(layout.reorder('tab_1', 0), isFalse);
    expect(layout.reorder('tab_1', 1), isFalse, reason: 'already before tab_2');
    expect(layout.reorder('tab_1', 3), isTrue);
    expect(ids(layout.tabs), ['tab_2', 'tab_3', 'tab_1']);
    expect(layout.reorder('nope', 0), isFalse);
  });

  test('any sequence of operations keeps panes and tabs consistent', () {
    final random = Random(7);
    for (var run = 0; run < 200; run++) {
      final layout = layoutWith(1 + random.nextInt(4));
      LogTabState newTab() {
        final n = layout.takeNumber();
        final tab = LogTabState(id: 'tab_$n', title: 'Logcat $n');
        layout.add(tab);
        return tab;
      }

      for (var step = 0; step < 60; step++) {
        final tab = layout.tabs[random.nextInt(layout.tabs.length)];
        switch (random.nextInt(7)) {
          case 0:
            newTab();
          case 1:
            if (layout.paneOf(tab.id) == null) layout.show(tab.id);
          case 2:
            layout.split(
              tab.id,
              LogSplitAxis.vertical,
              putInPrimary: random.nextBool(),
              findSibling:
                  () =>
                      layout.tabs
                          .where((t) => t.id != tab.id)
                          .followedBy([newTab()])
                          .first
                          .id,
            );
          case 3:
            layout.unsplit();
          case 4:
            if (layout.isSplit) layout.focus(random.nextInt(2));
          case 5:
            if (layout.tabs.length > 1) layout.remove((t) => t.id == tab.id);
          case 6:
            layout.reorder(tab.id, random.nextInt(layout.tabs.length + 1));
        }

        final open = ids(layout.tabs);
        expect(open.toSet(), hasLength(open.length));
        expect(open, containsAll(ids(layout.shown)));
        expect(ids(layout.shown).toSet(), hasLength(layout.isSplit ? 2 : 1));
        expect(ids(layout.shown)[layout.focusedPane], layout.active.id);
        expect(layout.splitAxis != LogSplitAxis.none, layout.isSplit);
      }
    }
  });
}
