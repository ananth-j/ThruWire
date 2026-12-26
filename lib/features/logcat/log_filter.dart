import '../../core/constants.dart';
import '../../core/utils/string_match.dart';
import '../../protocol/models/log_entry.dart';
import 'models/log_query.dart';
import 'models/log_tab_state.dart';
import 'models/noise_filter.dart';
import 'regex_filter_worker.dart';

enum LogVerdict {
  show,
  hide,

  /// Hidden, and counted as noise in the status bar.
  hideAsNoise,
}

/// Decides which entries a tab shows.
///
/// A snapshot of the tab's settings, so everything that is the same for every
/// entry is worked out once per batch. Create a new one for each batch.
class LogFilter {
  LogFilter(this._tab, {required int? appPid, required RegexFilterWorker regex})
    : _appPid = appPid,
      _regex = regex,
      _package = _tab.packageFilter.trim(),
      _isReduced = _tab.noiseMode == NoiseFilterMode.reduce,
      _needsNoiseCheck =
          _tab.noiseMode != NoiseFilterMode.showAll ||
          _tab.cachedQuery.hasNoiseTerm {
    _lowerPackage = _package.toLowerCase();
    _lowerPackageIsAscii = isAsciiString(_lowerPackage);
  }

  final LogTabState _tab;
  final int? _appPid;
  final RegexFilterWorker _regex;
  final String _package;
  final bool _isReduced;
  final bool _needsNoiseCheck;
  late final String _lowerPackage;
  late final bool _lowerPackageIsAscii;

  /// Compiles the tab's level and search settings. Call after changing them;
  /// until then the tab keeps filtering by the previous ones.
  static void compile(LogTabState tab) {
    tab.cachedMinRank =
        _rankOf(tab.minLevel) ??
        kLevels.indexOf(tab.minLevel).clamp(0, kLevels.length - 1);
    tab.cachedSearch = tab.search;
    tab.cachedQuery = LogQuery(tab.search, useRegex: tab.useRegex);
  }

  LogVerdict evaluate(LogEntry entry) {
    final clearedAfter = _tab.clearedAfterSeq;
    if (clearedAfter != null && entry.seq <= clearedAfter) {
      return LogVerdict.hide;
    }
    final isNoise =
        _needsNoiseCheck &&
        NoiseFilter.isNoise(entry, appPid: _appPid, packageFilter: _package);
    if (_matches(entry, isNoise)) return LogVerdict.show;
    return _isReduced && isNoise ? LogVerdict.hideAsNoise : LogVerdict.hide;
  }

  bool _matches(LogEntry e, bool isNoise) {
    if (e.rank < _tab.cachedMinRank) return false;

    if (_lowerPackage.isNotEmpty) {
      final entryPkg = e.pkg;
      final matchesPkg =
          entryPkg != null &&
          containsIgnoreCase(
            entryPkg,
            _lowerPackage,
            needleIsAscii: _lowerPackageIsAscii,
          );
      final matchesPid = _appPid != null && e.pid == _appPid;
      if (!matchesPkg && !matchesPid) return false;
    }

    final query = _tab.cachedQuery;
    if (!query.hasNoiseTerm) {
      if (_isReduced && isNoise) return false;
      if (_tab.noiseMode == NoiseFilterMode.onlyNoise && !isNoise) return false;
    }

    for (final term in query.terms) {
      if (term.runsUserRegex) continue;
      final matched = switch (term.field) {
        'tag' => term.matches(e.tag),
        'message' => term.matches(e.msg),
        'package' => term.matches(e.pkg ?? (_appPid == e.pid ? _package : '')),
        'process' => term.matches(
          e.pkg ?? (_appPid == e.pid ? _package : '${e.pid}'),
        ),
        'level' => _matchesLevelTerm(e, term.value, term.negated),
        'is' => term.matches(isNoise ? 'noise' : 'clean'),
        _ => term.matchesTagAndMessage(e.tag, e.msg),
      };
      if (!matched) return false;
    }

    // Last, so that only lines passing everything else are sent to the worker.
    // Until it answers, the line stays hidden.
    if (!query.hasRegexTerm) return true;
    return _regex.resultFor((
          source: _tab.cachedSearch,
          useRegex: query.useRegex,
          appPid: _appPid,
          package: _package,
        ), e) ??
        false;
  }

  static bool _matchesLevelTerm(LogEntry entry, String value, bool negated) {
    final rank = _rankOf(value.toUpperCase());
    final matched = rank != null && entry.rank >= rank;
    return negated ? !matched : matched;
  }

  static int? _rankOf(String level) => switch (level) {
    'V' || 'VERBOSE' => 0,
    'D' || 'DEBUG' => 1,
    'I' || 'INFO' => 2,
    'W' || 'WARN' || 'WARNING' => 3,
    'E' || 'ERROR' => 4,
    'F' || 'S' || 'ASSERT' || 'FATAL' => 5,
    _ => null,
  };
}
