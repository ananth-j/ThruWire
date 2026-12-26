import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:super_sliver_list/super_sliver_list.dart';

import '../models/column_config.dart';
import '../../../core/theme/palette.dart';
import '../../../protocol/models/log_entry.dart';
import 'column_config_dialog.dart';
import 'log_row.dart';

/// Table view presenting logcat column headers and the scrollable list of log rows.
///
/// ## Performance design
///
/// The widget accepts the [entries] list directly for cases like filter changes
/// where the full list changes at once, **and** accepts an optional
/// [entriesNotifier] so that the log list can rebuild independently of the
/// parent widget tree when only new rows arrive (incremental batch updates).
/// When [entriesNotifier] is non-null it takes precedence over [entries].
///
/// Each [LogRow] is wrapped in a [RepaintBoundary] so that painting one row
/// does not propagate dirty regions to its neighbours.
class LogTableView extends StatefulWidget {
  const LogTableView({
    super.key,
    required this.entries,
    required this.totalLinesCount,
    required this.columns,
    required this.wrap,
    required this.autoScroll,
    required this.scrollController,
    required this.appPid,
    required this.packageFilter,
    required this.onCopy,
    required this.onFilterTag,
    required this.onFilterPackage,
    required this.onScrollToEnd,
    required this.onUpdateColumns,
    this.entriesNotifier,
    this.statsNotifier,
  });

  final List<LogEntry> entries;

  /// When supplied, the list view rebuilds from this notifier independently
  /// of the parent widget — entries arriving via the notifier do not cause the
  /// header, toolbar, or status bar to rebuild.
  final ValueNotifier<List<LogEntry>>? entriesNotifier;

  /// Optional line-count notifier used for the empty-state label so that
  /// transitioning from 0 to >0 total lines updates without rebuilding the page.
  final ValueListenable<LogStats>? statsNotifier;

  final int totalLinesCount;
  final LogColumnConfig columns;
  final bool wrap;
  final bool autoScroll;
  final ScrollController scrollController;
  final int? appPid;
  final String packageFilter;
  final ValueChanged<LogEntry> onCopy;
  final ValueChanged<String> onFilterTag;
  final ValueChanged<String> onFilterPackage;
  final VoidCallback onScrollToEnd;
  final ValueChanged<LogColumnConfig> onUpdateColumns;

  @override
  State<LogTableView> createState() => _LogTableViewState();
}

/// Widest the unwrapped table gets; longer messages end in an ellipsis.
const _maxUnwrappedWidth = 30000.0;

class _LogTableViewState extends State<LogTableView> {
  final _horizontal = ScrollController();

  /// Horizontal offset of the rows, followed by the column header.
  final _headerOffset = ValueNotifier<double>(0);

  // Last measured message, so that it is only laid out again when it changes.
  String? _measuredMessage;
  double _measuredWidth = 0;

  @override
  void dispose() {
    _horizontal.dispose();
    _headerOffset.dispose();
    super.dispose();
  }

  /// Width needed to show the longest message on one line.
  ///
  /// Only the message with the most characters is laid out, because measuring
  /// every row would slow down live logs. The margin covers a shorter message
  /// with wider glyphs.
  double _unwrappedWidth(
    BuildContext context,
    List<LogEntry> entries, {
    required bool compact,
  }) {
    var longest = '';
    for (final e in entries) {
      if (e.msg.length > longest.length) longest = e.msg;
    }
    if (longest != _measuredMessage) {
      final painter = TextPainter(
        text: TextSpan(
          text: longest,
          style: DefaultTextStyle.of(context).style.merge(kLogMessageStyle),
        ),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      _measuredMessage = longest;
      _measuredWidth = painter.width;
      painter.dispose();
    }
    final columns = widget.columns;
    final fixed =
        16.0 + // row padding
        (columns.showTime ? kTimeColumnWidth + 6 : 0) +
        (columns.showPidTid ? (compact ? 68 : 82) + 6 : 0) +
        (columns.showPackage ? (compact ? 88 : 140) + 8 : 0) +
        (columns.showLevel ? 26 + 8 : 0) +
        (columns.showTag ? (compact ? 88 : 140) + 8 : 0);
    return (fixed + _measuredWidth * 1.1 + 24).clamp(0.0, _maxUnwrappedWidth);
  }

  bool _syncHeader(ScrollMetrics metrics) {
    if (metrics.axis == Axis.horizontal) _headerOffset.value = metrics.pixels;
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 680;
        final minTableWidth = compact ? 520.0 : 0.0;
        final table = Column(
          children: [
            _columnHeader(context, palette, compact: compact),
            Expanded(
              child: Stack(
                children: [
                  _logListOuter(context, palette, compact: compact),
                  if (!widget.autoScroll)
                    Positioned(
                      right: 18,
                      bottom: 18,
                      child: Tooltip(
                        message: 'Scroll to end',
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: palette.accent,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(20),
                            ),
                          ),
                          onPressed: widget.onScrollToEnd,
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.arrow_downward, size: 14),
                              SizedBox(width: 4),
                              Text(
                                'Scroll to end',
                                style: TextStyle(fontSize: 11),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        );

        if (constraints.maxWidth < minTableWidth) {
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: minTableWidth,
              height: constraints.maxHeight,
              child: table,
            ),
          );
        }
        return table;
      },
    );
  }

  Widget _columnHeader(
    BuildContext context,
    AppPalette palette, {
    bool compact = false,
  }) {
    const headerStyle = TextStyle(
      fontSize: 10,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.5,
    );
    final columns = widget.columns;
    return Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: palette.panel,
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: ClipRect(
              child: ValueListenableBuilder<double>(
                valueListenable: _headerOffset,
                builder:
                    (context, offset, labels) => Transform.translate(
                      offset: Offset(widget.wrap ? 0 : -offset, 0),
                      child: labels,
                    ),
                child: OverflowBox(
                  alignment: Alignment.centerLeft,
                  maxWidth: double.infinity,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (columns.showTime) ...[
                        SizedBox(
                          width: kTimeColumnWidth,
                          child: Text(
                            'TIME',
                            style: headerStyle.copyWith(color: palette.dim),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      if (columns.showPidTid) ...[
                        SizedBox(
                          width: compact ? 68 : 82,
                          child: Text(
                            'PID-TID',
                            style: headerStyle.copyWith(color: palette.dim),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      if (columns.showPackage) ...[
                        SizedBox(
                          width: compact ? 88 : 140,
                          child: Text(
                            'PACKAGE',
                            style: headerStyle.copyWith(color: palette.dim),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      if (columns.showLevel) ...[
                        SizedBox(
                          width: 26,
                          child: Text(
                            'LVL',
                            style: headerStyle.copyWith(color: palette.dim),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      if (columns.showTag) ...[
                        SizedBox(
                          width: compact ? 88 : 140,
                          child: Text(
                            'TAG',
                            style: headerStyle.copyWith(color: palette.dim),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Text(
                        'MESSAGE',
                        style: headerStyle.copyWith(color: palette.dim),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          // Columns menu button
          PopupMenuButton<void>(
            tooltip: 'Columns',
            color: palette.panel,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(6),
              side: BorderSide(color: palette.border),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.view_column_outlined,
                    size: 14,
                    color: palette.dim,
                  ),
                  if (!compact) ...[
                    const SizedBox(width: 4),
                    Text(
                      'Columns',
                      style: TextStyle(fontSize: 11, color: palette.dim),
                    ),
                  ],
                ],
              ),
            ),
            itemBuilder:
                (context) => buildColumnMenuItems(
                  palette: palette,
                  columns: columns,
                  onUpdateColumns: widget.onUpdateColumns,
                ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // List area
  // ---------------------------------------------------------------------------

  /// Outer shell: decides whether to use [entriesNotifier] or [entries].
  Widget _logListOuter(
    BuildContext context,
    AppPalette palette, {
    bool compact = false,
  }) {
    final notifier = widget.entriesNotifier;
    if (notifier != null) {
      // Fast path: only the list rebuilds when new batches arrive.
      return ValueListenableBuilder<List<LogEntry>>(
        valueListenable: notifier,
        builder:
            (context, entries, _) =>
                _logListInner(context, palette, entries, compact: compact),
      );
    }
    return _logListInner(context, palette, widget.entries, compact: compact);
  }

  Widget _logListInner(
    BuildContext context,
    AppPalette palette,
    List<LogEntry> entries, {
    bool compact = false,
  }) {
    if (entries.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.phone_android,
              size: 36,
              color: palette.dim.withValues(alpha: 0.4),
            ),
            const SizedBox(height: 10),
            if (widget.statsNotifier != null)
              ValueListenableBuilder<LogStats>(
                valueListenable: widget.statsNotifier!,
                builder:
                    (context, stats, _) => Text(
                      stats.total == 0
                          ? 'Waiting for log output...'
                          : 'Nothing matches the current filter.',
                      style: TextStyle(color: palette.dim, fontSize: 13),
                    ),
              )
            else
              Text(
                widget.totalLinesCount == 0
                    ? 'Waiting for log output...'
                    : 'Nothing matches the current filter.',
                style: TextStyle(color: palette.dim, fontSize: 13),
              ),
          ],
        ),
      );
    }

    // ---------------------------------------------------------------------------
    // SelectionArea is intentionally placed around only the Scrollbar+ListView,
    // NOT around the full widget. Placing it higher in the tree (e.g. at page
    // level) causes it to intercept pointer events for every widget it wraps,
    // which adds measurable overhead on every scroll event.
    // ---------------------------------------------------------------------------
    final wrap = widget.wrap;
    return SelectionArea(
      // The vertical scrollbar sits outside the horizontal scroll view so that
      // it stays at the right edge of the window.
      child: Scrollbar(
        controller: widget.scrollController,
        thumbVisibility: true,
        interactive: true,
        notificationPredicate: (n) => n.metrics.axis == Axis.vertical,
        child: Scrollbar(
          controller: _horizontal,
          thumbVisibility: !wrap,
          interactive: true,
          notificationPredicate: (n) => n.metrics.axis == Axis.horizontal,
          child: Padding(
            // Keeps the last row clear of the horizontal scrollbar.
            padding: EdgeInsets.only(bottom: wrap ? 0 : 10),
            child: LayoutBuilder(
              builder: (context, constraints) {
                var width = constraints.maxWidth;
                if (!wrap) {
                  final needed = _unwrappedWidth(
                    context,
                    entries,
                    compact: compact,
                  );
                  if (needed > width) width = needed;
                }
                return NotificationListener<ScrollMetricsNotification>(
                  onNotification: (n) => _syncHeader(n.metrics),
                  child: NotificationListener<ScrollUpdateNotification>(
                    onNotification: (n) => _syncHeader(n.metrics),
                    child: SingleChildScrollView(
                      controller: _horizontal,
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(
                        width: width,
                        height: constraints.maxHeight,
                        // Without this, desktop adds a second vertical bar at
                        // the far end of the wide list.
                        child: ScrollConfiguration(
                          behavior: ScrollConfiguration.of(
                            context,
                          ).copyWith(scrollbars: false),
                          child: _LogList(
                            entries: entries,
                            scrollController: widget.scrollController,
                            wrap: wrap,
                            compact: compact,
                            columns: widget.columns,
                            appPid: widget.appPid,
                            packageFilter: widget.packageFilter,
                            onCopy: widget.onCopy,
                            onFilterTag: widget.onFilterTag,
                            onFilterPackage: widget.onFilterPackage,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
// ---------------------------------------------------------------------------
// Log list widget
// ---------------------------------------------------------------------------

/// Builds the lazy log list.
class _LogList extends StatelessWidget {
  const _LogList({
    required this.entries,
    required this.scrollController,
    required this.wrap,
    required this.compact,
    required this.columns,
    required this.appPid,
    required this.packageFilter,
    required this.onCopy,
    required this.onFilterTag,
    required this.onFilterPackage,
  });

  final List<LogEntry> entries;
  final ScrollController scrollController;
  final bool wrap;
  final bool compact;
  final LogColumnConfig columns;
  final int? appPid;
  final String packageFilter;
  final ValueChanged<LogEntry> onCopy;
  final ValueChanged<String> onFilterTag;
  final ValueChanged<String> onFilterPackage;

  @override
  Widget build(BuildContext context) {
    Widget itemBuilder(BuildContext context, int i) {
      final e = entries[i];
      return LogRow(
        key: ValueKey(e.seq),
        entry: e,
        columns: columns,
        wrap: wrap,
        compact: compact,
        appPid: appPid,
        packageFilter: packageFilter,
        onCopy: onCopy,
        onFilterTag: onFilterTag,
        onFilterPackage: onFilterPackage,
      );
    }

    if (wrap) {
      // Wrapped rows vary in height. A plain ListView lays out every row
      // between the old and new offsets on a long jump, freezing the UI once
      // thousands of lines pile up. SuperListView estimates off-screen heights
      // and only lays out rows near the viewport.
      return SuperListView.builder(
        controller: scrollController,
        addAutomaticKeepAlives: false,
        addSemanticIndexes: false,
        padding: EdgeInsets.zero,
        itemCount: entries.length,
        itemBuilder: itemBuilder,
      );
    }

    return ListView.builder(
      controller: scrollController,
      // Fixed row height lets Flutter skip layout entirely for off-screen
      // items. Must stay in sync with LogcatController._rowExtent.
      itemExtent: 23.0,
      addAutomaticKeepAlives: false,
      addRepaintBoundaries: true, // Flutter adds RepaintBoundary per item
      addSemanticIndexes: false,
      padding: EdgeInsets.zero,
      itemCount: entries.length,
      itemBuilder: itemBuilder,
    );
  }
}
