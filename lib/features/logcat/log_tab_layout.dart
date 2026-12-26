import 'dart:collection';

import 'models/log_tab_state.dart';

/// Split-pane layout orientation for viewing two log tabs simultaneously.
enum LogSplitAxis { none, horizontal, vertical }

/// Which log tabs are open and how one or two of them are shown.
///
/// Pure bookkeeping: it holds no log data and notifies nobody. There is always
/// at least one tab, every pane always shows an open tab, and [active] is
/// always the tab in the focused pane.
class LogTabLayout {
  final List<LogTabState> _tabs = [LogTabState(id: 'tab_1', title: 'Logcat 1')];
  String _pane0Id = 'tab_1';
  String? _pane1Id;
  int _focusedPane = 0;
  LogSplitAxis _splitAxis = LogSplitAxis.none;
  int _nextNumber = 2;

  /// Open tabs in display order.
  late final List<LogTabState> tabs = UnmodifiableListView(_tabs);

  LogSplitAxis get splitAxis => _splitAxis;
  int get focusedPane => _focusedPane;
  bool get isSplit => _pane1Id != null;

  LogTabState get primary => byId(_pane0Id)!;
  LogTabState? get secondary => _pane1Id == null ? null : byId(_pane1Id!);
  LogTabState get active => _focusedPane == 1 ? secondary! : primary;
  int get activeIndex => _tabs.indexOf(active);

  /// Tabs currently on screen.
  List<LogTabState> get shown => [primary, if (isSplit) secondary!];

  LogTabState? byId(String id) {
    for (final t in _tabs) {
      if (t.id == id) return t;
    }
    return null;
  }

  int indexOf(String id) => _tabs.indexWhere((t) => t.id == id);

  /// Number for the next new tab; never reused.
  int takeNumber() => _nextNumber++;

  void add(LogTabState tab) => _tabs.add(tab);

  /// The pane showing [id], or null if it is not on screen.
  int? paneOf(String id) {
    if (_pane0Id == id) return 0;
    return _pane1Id == id ? 1 : null;
  }

  void focus(int pane) {
    assert(pane == 0 || (pane == 1 && isSplit));
    _focusedPane = pane;
  }

  /// Shows an open tab in the focused pane.
  void show(String id) {
    assert(byId(id) != null && paneOf(id) == null);
    if (_focusedPane == 1) {
      _pane1Id = id;
    } else {
      _pane0Id = id;
    }
  }

  /// Shows [id] beside another tab and focuses it. [findSibling] supplies the
  /// other tab when [id] is the one already on screen.
  void split(
    String id,
    LogSplitAxis axis, {
    required bool putInPrimary,
    required String Function() findSibling,
  }) {
    assert(axis != LogSplitAxis.none);
    if (putInPrimary) {
      _pane1Id = _pane0Id != id ? _pane0Id : findSibling();
      _pane0Id = id;
      _focusedPane = 0;
    } else {
      _pane1Id = _pane0Id != id ? id : findSibling();
      _focusedPane = 1;
    }
    _splitAxis = axis;
  }

  /// Returns to one pane, keeping the active tab.
  void unsplit() => _collapseTo(active.id);

  void _collapseTo(String id) {
    _pane0Id = id;
    _pane1Id = null;
    _focusedPane = 0;
    _splitAxis = LogSplitAxis.none;
  }

  /// Closes every tab matching [test] and returns them. If a pane loses its
  /// tab, the split ends and the tab in the other pane stays.
  List<LogTabState> remove(bool Function(LogTabState tab) test) {
    final removed = _tabs.where(test).toList();
    assert(removed.length < _tabs.length, 'the last tab cannot be closed');
    _tabs.removeWhere(test);

    final pane0 = byId(_pane0Id);
    final pane1 = secondary;
    if (pane0 == null || (isSplit && pane1 == null)) {
      _collapseTo((pane0 ?? pane1 ?? _tabs.first).id);
    }
    return removed;
  }

  /// Moves a tab in front of the one at [newIndex]. Returns whether the order
  /// changed.
  bool reorder(String id, int newIndex) {
    final oldIndex = indexOf(id);
    if (oldIndex < 0) return false;
    var target = newIndex.clamp(0, _tabs.length);
    if (oldIndex < target) target -= 1;
    if (oldIndex == target) return false;
    _tabs.insert(target, _tabs.removeAt(oldIndex));
    return true;
  }
}
