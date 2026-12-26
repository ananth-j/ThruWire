import '../../protocol/models/log_entry.dart';
import 'models/column_config.dart';

/// Turns log entries into text for copying and exporting, using the same
/// columns the table shows.
class LogFormatter {
  const LogFormatter({
    required this.columns,
    required this.package,
    required this.appPid,
  });

  final LogColumnConfig columns;

  /// Name used for entries of [appPid] that carry no package themselves.
  final String package;
  final int? appPid;

  String format(LogEntry e) {
    final parts = <String>[];
    if (columns.showTime) parts.add(e.time);
    if (columns.showPidTid) parts.add('${e.pid}-${e.tid}');
    if (columns.showPackage) {
      final pkg = e.pkg ?? (appPid != null && e.pid == appPid ? package : null);
      if (pkg != null && pkg.isNotEmpty) parts.add(pkg);
    }
    if (columns.showLevel && columns.showTag) {
      parts.add('${e.level}/${e.tag}:');
    } else {
      if (columns.showLevel) parts.add('[${e.level}]');
      if (columns.showTag) parts.add('${e.tag}:');
    }
    parts.add(e.msg);
    return parts.join(' ');
  }

  /// One line per entry, each ending in a newline.
  String formatAll(Iterable<LogEntry> entries) {
    final buf = StringBuffer();
    for (final e in entries) {
      buf.writeln(format(e));
    }
    return buf.toString();
  }
}
