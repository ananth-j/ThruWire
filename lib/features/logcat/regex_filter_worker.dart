import 'dart:async';
import 'dart:collection';
import 'dart:isolate';

import '../../protocol/models/log_entry.dart';
import 'models/log_query.dart';

/// How long one chunk of lines may take before the pattern is given up on.
const Duration kRegexTimeout = Duration(seconds: 1);

const int _chunkSize = 200;

/// Most lines waiting for one search. Only reached when matching cannot keep up
/// with the log; the oldest are dropped, as they are trimmed from view anyway.
const int _maxPending = 20000;

/// Most searches whose results are remembered.
const int _maxSearches = 16;

/// Everything besides the line itself that decides whether it matches.
typedef RegexSearch =
    ({String source, bool useRegex, int? appPid, String package});

class _SearchState {
  final Expando<bool> results = Expando<bool>();
  final Set<LogEntry> pending = LinkedHashSet<LogEntry>.identity();
  final Set<LogEntry> inFlight = Set<LogEntry>.identity();
}

/// Runs the user's regular expressions on a background isolate.
///
/// A pattern can backtrack for minutes on a single line, and a running [RegExp]
/// cannot be interrupted from its own isolate. Here the isolate is killed after
/// [timeout] and the search is reported as [isTooSlow].
class RegexFilterWorker {
  RegexFilterWorker({required this.onResults, this.timeout = kRegexTimeout});

  /// Called when more results are known, or a search turned out too slow.
  final void Function() onResults;
  final Duration timeout;

  /// Least recently used first.
  final Map<RegexSearch, _SearchState> _searches = {};
  final Set<(String, bool)> _tooSlow = {};

  Isolate? _isolate;
  ReceivePort? _port;
  SendPort? _send;
  Timer? _watchdog;
  RegexSearch? _running;
  List<LogEntry> _chunk = const [];
  Completer<void>? _idle;
  final Stopwatch _sinceNotify = Stopwatch()..start();
  bool _scheduled = false;
  bool _disposed = false;

  bool isTooSlow(String source, bool useRegex) =>
      _tooSlow.contains((source, useRegex));

  /// Completes once no lines are waiting to be matched.
  Future<void> get idle =>
      _hasWork ? (_idle ??= Completer<void>()).future : Future<void>.value();

  bool get _hasWork =>
      _running != null || _searches.values.any((s) => s.pending.isNotEmpty);

  /// Whether [entry] matches, or null if that is not known yet. In that case it
  /// is queued, and [onResults] is called later.
  bool? resultFor(RegexSearch search, LogEntry entry) {
    if (isTooSlow(search.source, search.useRegex)) return false;
    var state = _searches.remove(search);
    if (state == null) {
      state = _SearchState();
      if (_searches.length >= _maxSearches) {
        _searches.remove(_searches.keys.first);
      }
    }
    _searches[search] = state;

    final known = state.results[entry];
    if (known != null) return known;
    if (!state.inFlight.contains(entry) && state.pending.add(entry)) {
      // Many at once: finding the first element of a set that is repeatedly
      // trimmed from the front gets slower each time.
      if (state.pending.length > _maxPending) {
        state.pending.removeAll(
          state.pending.take(_maxPending ~/ 4).toList(growable: false),
        );
      }
      _schedule();
    }
    return null;
  }

  /// Sends after the current filter pass, so that lines go in whole chunks.
  void _schedule() {
    if (_scheduled) return;
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      _next();
    });
  }

  Future<void> _next() async {
    if (_disposed || _running != null) return;
    RegexSearch? search;
    // Newest search first: it is the one the user is waiting for.
    for (final e in _searches.entries.toList().reversed) {
      if (e.value.pending.isNotEmpty) {
        search = e.key;
        break;
      }
    }
    if (search == null) {
      _idle?.complete();
      _idle = null;
      return;
    }
    _running = search;

    if (_send == null) {
      try {
        await _spawn();
      } catch (_) {
        _giveUp(search);
        return;
      }
      if (_disposed) return;
    }

    final state = _searches[search];
    if (state == null) {
      _running = null;
      _schedule();
      return;
    }
    _chunk = state.pending.take(_chunkSize).toList();
    state.pending.removeAll(_chunk);
    state.inFlight.addAll(_chunk);
    _watchdog = Timer(timeout, () => _giveUp(search!));
    _send!.send((
      search,
      [for (final e in _chunk) (e.tag, e.msg, e.pkg, e.pid)],
    ));
  }

  Future<void> _spawn() async {
    final port = _port = ReceivePort();
    final ready = Completer<SendPort>();
    port.listen((message) {
      if (message is SendPort) {
        ready.complete(message);
      } else {
        _onMatched(message as List<bool>);
      }
    });
    _isolate = await Isolate.spawn(_matchInBackground, port.sendPort);
    _send = await ready.future;
    if (_disposed) _kill();
  }

  void _onMatched(List<bool> matched) {
    _watchdog?.cancel();
    final state = _searches[_running];
    if (state != null) {
      for (var i = 0; i < _chunk.length; i++) {
        state.results[_chunk[i]] = matched[i];
      }
      state.inFlight.clear();
    }
    _running = null;
    _chunk = const [];
    // Not after every chunk: each call re-filters the visible tabs.
    final drained = !_hasWork;
    if (drained || _sinceNotify.elapsedMilliseconds >= 100) {
      _sinceNotify.reset();
      onResults();
    }
    _next();
  }

  void _giveUp(RegexSearch search) {
    _watchdog?.cancel();
    _kill();
    _tooSlow.add((search.source, search.useRegex));
    _searches.removeWhere(
      (k, _) => k.source == search.source && k.useRegex == search.useRegex,
    );
    _running = null;
    _chunk = const [];
    onResults();
    _next();
  }

  void _kill() {
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _send = null;
    _port?.close();
    _port = null;
  }

  void dispose() {
    _disposed = true;
    _watchdog?.cancel();
    _kill();
    _searches.clear();
    _idle?.complete();
    _idle = null;
  }
}

void _matchInBackground(SendPort out) {
  final input = ReceivePort();
  final queries = <(String, bool), LogQuery>{};
  input.listen((message) {
    final (search, lines) =
        message as (RegexSearch, List<(String, String, String?, int)>);
    if (queries.length > _maxSearches) queries.clear();
    final query =
        queries[(search.source, search.useRegex)] ??= LogQuery(
          search.source,
          useRegex: search.useRegex,
        );
    out.send(<bool>[
      for (final (tag, msg, pkg, pid) in lines)
        query.regexTermsMatch(
          tag: tag,
          msg: msg,
          pkg: pkg,
          pid: pid,
          appPid: search.appPid,
          package: search.package,
        ),
    ]);
  });
  out.send(input.sendPort);
}
