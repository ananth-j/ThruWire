import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../core/utils/ring_buffer_list.dart';
import '../../protocol/commands.dart';
import '../../protocol/models/log_entry.dart';
import '../../protocol/models/recording_info.dart';
import 'runners/process_runner.dart';
import 'runners/scrcpy_resolver.dart';

const int kHistorySize = 3000;

/// Android's `screenrecord` ends by itself after this long. Recordings made
/// with scrcpy have no such limit.
const Duration kScreenrecordLimit = Duration(minutes: 3);

/// How long an input command may take before it is reported as failed.
const Duration kInputAckTimeout = Duration(seconds: 5);

/// Prefix of the marker line the input shell echoes after each command.
const String kInputAckPrefix = '__thruwire_ack_';

// The prefix is plain [A-Za-z0-9_], so it is safe to splice in unescaped.
final RegExp _inputAckRe = RegExp('^$kInputAckPrefix(\\d+):(\\d+)\$');

/// Manages all processes, streams, and log history isolated to a single device.
class DeviceSession {
  DeviceSession({
    required this.serial,
    required this.adbPath,
    this.processRunner = const RealProcessRunner(),
    this.filterOnBridge = false,
    this.inputAckTimeout = kInputAckTimeout,
    this.onStatusChange,
    this.onSystemMessage,
    this.onNewEntry,
    this.onRecordingStateChange,
    bool? isWindows,
  }) : _isWindows = isWindows ?? Platform.isWindows {
    if (!isValidSerial(serial)) {
      throw ArgumentError('Invalid device serial format: $serial');
    }
  }

  static final RegExp serialRegex = RegExp(r'^[a-zA-Z0-9._:-]{1,64}$');
  static final RegExp _wsRe = RegExp(r'\s+');

  /// Validates that a device serial matches safe alphanumeric / identifier patterns
  /// and does not start with flags like '-'.
  static bool isValidSerial(String serial) =>
      serialRegex.hasMatch(serial) && !serial.startsWith('-');

  final String serial;
  final String adbPath;
  final ProcessRunner processRunner;

  /// Whether the host is Windows. Injectable so tests can cover the Windows
  /// stop path on any OS.
  final bool _isWindows;

  /// When false (default), all device log lines are streamed and enriched with
  /// resolved package names so multiple client tabs can filter independently.
  final bool filterOnBridge;

  /// How long an input command may take before it is reported as failed.
  final Duration inputAckTimeout;

  final void Function(String status)? onStatusChange;
  final void Function(String text)? onSystemMessage;
  final void Function(LogEntry entry)? onNewEntry;

  /// Called whenever [recordingState] changes, including when the device ends
  /// a recording by itself.
  final void Function()? onRecordingStateChange;

  Process? _logcatProcess;
  StreamSubscription<String>? _logcatStdoutSub;
  StreamSubscription<String>? _logcatStderrSub;
  Future<void>? _logcatStarting;
  int _logcatGeneration = 0;
  Process? _scrcpyProcess;
  Process? _recordProcess;
  Process? _inputShellProcess;
  IOSink? _inputStdin;
  Future<void>? _inputShellStarting;
  Future<void> _inputQueueTail = Future<void>.value();
  StreamSubscription<String>? _inputStdoutSub;
  int _inputAckSeq = 0;
  final Map<int, Completer<bool>> _pendingInputAcks = {};

  String? _packageFilter;

  /// Packages whose PIDs are tracked, by the client that asked for them.
  /// Several clients, and several tabs in one client, can each follow their
  /// own package on the same device.
  final Map<Object, Set<String>> _watchedBy = {};

  /// Last known PID of every watched package; null while it is not running.
  final Map<String, int?> _packagePids = {};
  int _seq = 0;
  String _statusText = 'starting';
  bool _isDisposed = false;

  final List<LogEntry> _history = RingBufferList<LogEntry>(kHistorySize);
  List<LogEntry> _pending = [];
  final Map<int, String> _pidToProcess = {};
  int _psTicks = 0;
  bool _resolvingPid = false;

  final RegExp _logRe = RegExp(
    r'^(\d\d-\d\d \d\d:\d\d:\d\d\.\d+)\s+(\d+)\s+(\d+)\s+([VDIWEFS])\s+(.*?)\s*: ?(.*)$',
  );

  // Getters
  String get status => _statusText;
  String? get packageFilter => _packageFilter;
  int? get appPid => _packagePids[_packageFilter];

  /// PIDs of all watched packages; null for one that is not running.
  Map<String, int?> get packagePids => Map.unmodifiable(_packagePids);
  List<LogEntry> get history => List.unmodifiable(_history);
  bool get isRecording => _recordProcess != null;

  /// True whenever [startRecording] would be refused.
  bool get isRecordingBusy => recordingState != RecordingState.idle;

  /// Where the current recording stands.
  ///
  /// The recorder can stop without being asked (Android ends `screenrecord`
  /// after 3 minutes). The video then still exists and is
  /// [RecordingState.finished] until [stopRecording] collects it.
  RecordingState get recordingState {
    if (_recordStopping != null) return RecordingState.stopping;
    if (_recordStarting != null) return RecordingState.starting;
    if (_recordProcess != null) return RecordingState.recording;
    final hasFile =
        _currentRecordingDevicePath != null || _scrcpyLocalRecordPath != null;
    return hasFile ? RecordingState.finished : RecordingState.idle;
  }

  /// [recordingState] with what clients need to display it.
  RecordingInfo get recordingInfo {
    final state = recordingState;
    return RecordingInfo(
      serial: serial,
      state: state,
      startedAt: _recordingStartedAt,
      limit:
          state == RecordingState.recording && !_usingScrcpyRecord
              ? kScreenrecordLimit
              : null,
    );
  }

  bool get isDisposed => _isDisposed;

  /// Follows a single package on behalf of [owner], or none if [pkg] is null.
  /// It is also what [packageFilter] and [appPid] report.
  void setPackageFilter(String? pkg, {Object owner = 'default'}) {
    _packageFilter = (pkg == null || pkg.trim().isEmpty) ? null : pkg.trim();
    watchPackages(owner, [if (_packageFilter != null) _packageFilter!]);
  }

  /// Replaces the set of packages [owner] is following on this device.
  void watchPackages(Object owner, Iterable<String> packages) {
    final wanted = {
      for (final p in packages)
        if (p.trim().isNotEmpty) p.trim(),
    };
    if (wanted.isEmpty) {
      _watchedBy.remove(owner);
    } else {
      _watchedBy[owner] = wanted;
    }

    final all = _watchedBy.values.expand((p) => p).toSet();
    _packagePids.removeWhere((p, _) => !all.contains(p));
    for (final p in all) {
      _packagePids.putIfAbsent(p, () => null);
    }
    if (!all.contains(_packageFilter)) _packageFilter = null;
  }

  /// Flushes pending log entries, appending to history and returning the batch.
  List<LogEntry> flushPending() {
    if (_pending.isEmpty) return const [];
    final batch = _pending;
    _pending = [];
    _history.addAll(batch);
    if (_history.length > kHistorySize) {
      _history.removeRange(0, _history.length - kHistorySize);
    }
    return batch;
  }

  /// Clears log history and resets pending queue.
  Future<void> clear() async {
    _history.clear();
    _pending.clear();
    try {
      await processRunner.run(adbPath, ['-s', serial, 'logcat', '-c']);
    } catch (_) {}
  }

  /// Starts the logcat streaming process for this device.
  Future<void> startLogcat() {
    if (_isDisposed) return Future<void>.value();
    final starting = _logcatStarting;
    if (starting != null) return starting;
    final generation = ++_logcatGeneration;
    return _logcatStarting = _startLogcat(generation).whenComplete(() {
      if (_logcatGeneration == generation) _logcatStarting = null;
    });
  }

  Future<void> _startLogcat(int generation) async {
    _stopLogcatProcess();

    try {
      await processRunner.run(adbPath, ['-s', serial, 'logcat', '-c']);
    } catch (_) {}

    if (_isDisposed || generation != _logcatGeneration) return;

    try {
      final p = await processRunner.start(adbPath, [
        '-s',
        serial,
        'logcat',
        '-v',
        'threadtime',
      ]);
      if (_isDisposed || generation != _logcatGeneration) {
        p.kill();
        return;
      }
      _logcatProcess = p;
      _setStatus('connected');
      _system('logcat started on $serial');

      _logcatStdoutSub = p.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(
            (l) {
              if (_logcatProcess != p) return;
              _onLine(l);
            },
            onError: (Object e) {
              if (_logcatProcess != p) return;
              _system('stdout error: $e');
            },
          );

      _logcatStderrSub = p.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen((l) {
            if (_logcatProcess != p) return;
            _system('adb: $l');
          });

      unawaited(
        p.exitCode.then((code) {
          if (_logcatProcess != p) return;
          _logcatProcess = null;
          if (!_isDisposed) {
            _setStatus('disconnected');
            _system('logcat exited ($code)');
          }
        }),
      );
    } catch (e) {
      if (_isDisposed || generation != _logcatGeneration) return;
      _setStatus('adb error');
      _system('Could not start logcat on $serial: $e');
    }
  }

  /// Stops the logcat process.
  Future<void> stopLogcat() async {
    ++_logcatGeneration;
    _logcatStarting = null;
    _stopLogcatProcess();
  }

  void _stopLogcatProcess() {
    final p = _logcatProcess;
    _logcatProcess = null;
    final stdoutSub = _logcatStdoutSub;
    _logcatStdoutSub = null;
    final stderrSub = _logcatStderrSub;
    _logcatStderrSub = null;
    stdoutSub?.cancel();
    stderrSub?.cancel();
    if (p != null) {
      try {
        p.kill();
      } catch (_) {}
    }
  }

  /// Resolves the PID of every watched package using `ps -A` and `pidof`.
  ///
  /// Returns whether any of them changed.
  Future<bool> resolvePid() async {
    if (_isDisposed || _resolvingPid) return false;
    _resolvingPid = true;
    var changed = false;
    try {
      _psTicks++;
      if (_pidToProcess.isEmpty ||
          _psTicks % 3 == 0 ||
          _packagePids.containsValue(null)) {
        await _refreshProcessList();
      }

      for (final pkg in _packagePids.keys.toList()) {
        final pid = _findPidInProcessList(pkg) ?? await _pidof(pkg);
        // Unwatched while pidof was running.
        if (!_packagePids.containsKey(pkg)) continue;
        if (pid == _packagePids[pkg]) continue;

        _packagePids[pkg] = pid;
        changed = true;
        _system(pid == null ? '$pkg is not running' : '$pkg → pid $pid');
      }
    } finally {
      _resolvingPid = false;
    }
    return changed;
  }

  Future<void> _refreshProcessList() async {
    try {
      final r = await processRunner.run(adbPath, [
        '-s',
        serial,
        'shell',
        'ps',
        '-A',
      ]);
      if (r.exitCode != 0) return;
      final freshPids = <int, String>{};
      for (final l in (r.stdout as String).split('\n')) {
        final cols = l.trim().split(_wsRe);
        if (cols.length >= 9) {
          final p = int.tryParse(cols[1]);
          final name = cols.last;
          if (p != null && name.isNotEmpty) {
            freshPids[p] = name;
          }
        }
      }
      _pidToProcess
        ..clear()
        ..addAll(freshPids);
    } catch (_) {}
  }

  /// PID of [pkg], preferring an exact name over one that only ends with it.
  int? _findPidInProcessList(String pkg) {
    int? suffixMatch;
    for (final entry in _pidToProcess.entries) {
      if (entry.value == pkg) return entry.key;
      if (entry.value.endsWith(pkg)) suffixMatch ??= entry.key;
    }
    return suffixMatch;
  }

  Future<int?> _pidof(String pkg) async {
    try {
      final r = await processRunner.run(adbPath, [
        '-s',
        serial,
        'shell',
        'pidof',
        '-s',
        pkg,
      ]);
      return int.tryParse((r.stdout as String).trim().split(_wsRe).first);
    } catch (_) {
      return null;
    }
  }

  /// Kills any orphaned `screenrecord` process running on device and deletes temp files.
  Future<void> killOrphans() async {
    try {
      // Send SIGINT / kill to any lingering screenrecord process on the Android device
      await processRunner.run(adbPath, [
        '-s',
        serial,
        'shell',
        'pkill',
        '-2',
        'screenrecord',
      ]);
    } catch (_) {}

    try {
      // Remove any leftover temp recordings in /sdcard/
      await processRunner.run(adbPath, [
        '-s',
        serial,
        'shell',
        'rm',
        '-f',
        '/sdcard/thruwire_*.mp4',
      ]);
    } catch (_) {}
  }

  void _onLine(String line) {
    if (line.trim().isEmpty) return;

    final m = _logRe.firstMatch(line);
    if (m == null) {
      final entry = _createEntry('', 0, 0, 'V', '--', line);
      _pending.add(entry);
      onNewEntry?.call(entry);
      return;
    }

    final pid = int.parse(m.group(2)!);
    if (filterOnBridge &&
        _packagePids.isNotEmpty &&
        !_packagePids.containsValue(pid)) {
      return;
    }

    final entry = _createEntry(
      m.group(1)!,
      pid,
      int.parse(m.group(3)!),
      m.group(4)!,
      m.group(5)!,
      m.group(6)!,
    );
    _pending.add(entry);
    onNewEntry?.call(entry);
  }

  LogEntry _createEntry(
    String time,
    int pid,
    int tid,
    String level,
    String tag,
    String msg,
  ) {
    return LogEntry(
      seq: _seq++,
      time: time,
      pid: pid,
      tid: tid,
      level: level,
      tag: tag,
      msg: msg,
      pkg: _pidToProcess[pid] ?? _watchedPackageOf(pid),
    );
  }

  String? _watchedPackageOf(int pid) {
    for (final entry in _packagePids.entries) {
      if (entry.value == pid) return entry.key;
    }
    return null;
  }

  void _system(String text) {
    onSystemMessage?.call('[device:$serial] $text');
    final entry = _createEntry('', 0, 0, 'I', 'bridge', text);
    _pending.add(entry);
    onNewEntry?.call(entry);
  }

  void _setStatus(String s) {
    _statusText = s;
    onStatusChange?.call(s);
  }

  String? _currentRecordingDevicePath;
  DateTime? _recordingStartedAt;
  Timer? _recordLimitTimer;

  /// True when the recording is being done via scrcpy instead of screenrecord.
  bool _usingScrcpyRecord = false;

  /// Local MP4 path when scrcpy --record is used (output goes directly to host).
  String? _scrcpyLocalRecordPath;

  /// PIDs of the scrcpy server processes on the device that belong to the
  /// current scrcpy recording (and not to a mirror the user may have open).
  Set<String> _scrcpyRecordServerPids = {};
  String? _recordingStartError;

  // Requests are handled concurrently, so overlapping calls are possible.
  Future<bool>? _recordStarting;
  Future<List<int>?>? _recordStopping;
  Future<Map<String, dynamic>>? _scrcpyLaunching;
  int _tempFileSeq = 0;
  RecordingState _reportedRecordingState = RecordingState.idle;

  void _reportRecordingState() {
    final state = recordingState;
    if (state == _reportedRecordingState) return;
    _reportedRecordingState = state;
    onRecordingStateChange?.call();
  }

  void _onRecordProcessExit(Process p) {
    if (_recordProcess != p) return;
    _recordProcess = null;
    _recordLimitTimer?.cancel();
    if (_recordStopping == null && !_isDisposed) {
      _system('Recording ended on the device; stop recording to collect it');
    }
    _reportRecordingState();
  }

  String get _sanitizedSerial =>
      serial.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');

  /// Name for a temporary file that no other session or concurrent call uses.
  String _tempFileName(String prefix, String extension) =>
      '${prefix}_${_sanitizedSerial}_'
      '${DateTime.now().millisecondsSinceEpoch}_${_tempFileSeq++}.$extension';

  DateTime? get recordingStartedAt => _recordingStartedAt;
  String? get recordingStartError => _recordingStartError;

  /// Starts screen recording. First tries the native Android [screenrecord] command.
  /// If the process crashes within 2 seconds (common on Realme/OPPO Android 14 devices
  /// where the screenrecord binary segfaults), automatically retries using
  /// [scrcpy -N --record], which uses a different capture path.
  ///
  /// Returns false without doing anything while [isRecordingBusy].
  Future<bool> startRecording({int bitRate = 6000000}) {
    if (_isDisposed || isRecordingBusy) return Future.value(false);
    final starting =
        _recordStarting = _startRecording(bitRate).whenComplete(() {
          _recordStarting = null;
          _reportRecordingState();
        });
    _reportRecordingState();
    return starting;
  }

  Future<bool> _startRecording(int bitRate) async {
    _recordingStartError = null;

    await killOrphans();

    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final sanitizedSerial = _sanitizedSerial;

    // --- Attempt 1: native screenrecord on device ---
    final remotePath = '/sdcard/thruwire_${sanitizedSerial}_$timestamp.mp4';
    _currentRecordingDevicePath = remotePath;
    _usingScrcpyRecord = false;
    _scrcpyLocalRecordPath = null;

    try {
      final p = await processRunner.start(adbPath, [
        '-s',
        serial,
        'shell',
        'screenrecord',
        '--bit-rate',
        bitRate.toString(),
        remotePath,
      ]);

      // Give the process 1.5 s to prove it's alive (segfaulting processes exit instantly)
      final exitCode = await _processExitCodeWithin(
        p,
        const Duration(milliseconds: 1500),
      );

      if (_isDisposed) {
        p.kill();
        return false;
      }

      if (exitCode == null) {
        _recordProcess = p;
        _recordingStartedAt = DateTime.now();
        _system('Recording started via screenrecord ($remotePath)');

        // Handle the 3-minute hard limit of Android screenrecord (180s)
        _recordLimitTimer?.cancel();
        _recordLimitTimer = Timer(const Duration(seconds: 175), () {
          _system('Recording approaching 3-minute limit (175s elapsed)');
        });

        unawaited(p.exitCode.then((_) => _onRecordProcessExit(p)));
        return true;
      }

      // screenrecord crashed early — try to kill it cleanly
      try {
        p.kill();
      } catch (_) {}
      _recordingStartError = 'Android screenrecord exited with code $exitCode.';
      _system(
        'screenrecord exited with code $exitCode — retrying with scrcpy --record',
      );
    } catch (e) {
      _recordingStartError = 'Could not launch Android screenrecord: $e';
      _system(
        'screenrecord failed to start: $e — retrying with scrcpy --record',
      );
    }

    // Clean up stale remote file from the failed attempt
    _currentRecordingDevicePath = null;
    try {
      await processRunner.run(adbPath, [
        '-s',
        serial,
        'shell',
        'rm',
        '-f',
        remotePath,
      ]);
    } catch (_) {}

    // --- Attempt 2: scrcpy -N --record (bypasses screenrecord binary) ---
    return _startScrcpyRecord(sanitizedSerial, timestamp, bitRate);
  }

  /// On macOS the mirror pane works without the scrcpy program, so it never
  /// offers to install it.
  static String _scrcpyInstallAdvice() =>
      Platform.isMacOS
          ? 'install it (for example with "brew install scrcpy")'
          : 'install it from the mirror pane';

  /// Falls back to recording via [scrcpy -N --record].
  /// The MP4 is written directly to the host's temp directory.
  Future<bool> _startScrcpyRecord(
    String sanitizedSerial,
    int timestamp,
    int bitRate,
  ) async {
    final scrcpyExe = ScrcpyResolver.findScrcpyExecutable();
    if (scrcpyExe == null) {
      _recordingStartError =
          '${_recordingStartError ?? 'Android screenrecord failed.'} '
          'scrcpy is not installed; ${_scrcpyInstallAdvice()} to enable the fallback.';
      _system(_recordingStartError!);
      return false;
    }

    final localPath =
        '${Directory.systemTemp.path}${Platform.pathSeparator}'
        'thruwire_${sanitizedSerial}_$timestamp.mp4';

    // Servers already on the device (e.g. a mirror session) are not ours.
    final serversBefore = await _scrcpyServerPids();

    try {
      final p = await processRunner.start(scrcpyExe, [
        '-s',
        serial,
        // `--no-display` was removed in scrcpy 5.x (renamed `--no-playback`
        // in 3.0); `-N` is the short form that works on every version.
        '-N',
        '--record',
        localPath,
        '--video-bit-rate',
        '${(bitRate / 1000000).round()}M',
      ]);

      // scrcpy takes ~1 s to initialise; wait up to 3 s for it to stabilise
      final exitCode = await _processExitCodeWithin(
        p,
        const Duration(seconds: 3),
      );
      if (exitCode != null) {
        try {
          p.kill();
        } catch (_) {}
        _recordingStartError =
            'scrcpy exited with code $exitCode while starting.';
        _system(_recordingStartError!);
        return false;
      }
      if (_isDisposed) {
        p.kill();
        return false;
      }

      _recordProcess = p;
      _recordingStartedAt = DateTime.now();
      _usingScrcpyRecord = true;
      _scrcpyLocalRecordPath = localPath;
      // The new server(s) that appeared since we launched scrcpy are ours.
      _scrcpyRecordServerPids = (await _scrcpyServerPids()).difference(
        serversBefore,
      );
      _system('Recording started via scrcpy --record ($localPath)');

      unawaited(p.exitCode.then((_) => _onRecordProcessExit(p)));
      return true;
    } catch (e) {
      _recordingStartError = 'Could not launch scrcpy recording: $e';
      _system('scrcpy --record failed: $e');
      return false;
    }
  }

  /// Stops the scrcpy recording client so it finalises the MP4.
  ///
  /// macOS / Linux: SIGINT makes scrcpy stop recording and exit cleanly.
  /// Windows: Dart's [Process.kill] ignores the signal and hard-terminates the
  /// process, which leaves an MP4 with no moov atom. scrcpy also does not read
  /// stdin. So instead the scrcpy *server* on the device is killed: the client
  /// sees the stream end, finalises the file and exits by itself (with a
  /// non-zero code, which is expected here). This is also the fallback when
  /// SIGINT does not stop scrcpy in time.
  Future<void> _stopScrcpyRecordProcess(
    Process p,
    Set<String> serverPids,
  ) async {
    const grace = Duration(seconds: 8);

    if (!_isWindows) {
      try {
        p.kill(ProcessSignal.sigint);
      } catch (_) {}
      if (await _processExitCodeWithin(p, grace) != null) return;
    }

    if (await _killScrcpyServers(serverPids)) {
      if (await _processExitCodeWithin(p, grace) != null) return;
    }

    _system(
      'scrcpy did not stop cleanly; force-killing it. '
      'The recording will probably be unplayable.',
    );
    try {
      p.kill();
    } catch (_) {}
  }

  /// PIDs of every scrcpy server process currently running on the device.
  ///
  /// The `[S]` keeps `pgrep -f` from matching its own command line.
  Future<Set<String>> _scrcpyServerPids() async {
    try {
      final res = await processRunner.run(adbPath, [
        '-s',
        serial,
        'shell',
        'pgrep',
        '-f',
        'com.genymobile.scrcpy.[S]erver',
      ]);
      if (res.exitCode != 0 || res.stdout is! String) return {};
      return RegExp(
        r'\d+',
      ).allMatches(res.stdout as String).map((m) => m.group(0)!).toSet();
    } catch (_) {
      return {};
    }
  }

  /// Kills this recording's scrcpy server process(es) on the device, leaving
  /// any other scrcpy session (e.g. a mirror) untouched. Returns whether a
  /// kill was sent.
  Future<bool> _killScrcpyServers(Set<String> serverPids) async {
    // Only PIDs that are still scrcpy servers, in case a PID was reused.
    final targets = serverPids.intersection(await _scrcpyServerPids());
    if (targets.isEmpty) return false;
    try {
      // PIDs come from \d+ matches only, so they are safe as arguments.
      final res = await processRunner.run(adbPath, [
        '-s',
        serial,
        'shell',
        'kill',
        ...targets,
      ]);
      return res.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// Waits up to [timeout] for [process] to exit.
  /// Returns true if it exited (crashed), false if it is still running.
  Future<int?> _processExitCodeWithin(Process process, Duration timeout) async {
    try {
      return await process.exitCode.timeout(timeout);
    } on TimeoutException {
      return null; // still running → good
    }
  }

  /// Stops screen recording, finalises the MP4, pulls it to the host (for the
  /// native screenrecord path), and returns the raw MP4 bytes.
  ///
  /// Concurrent calls share one stop and all receive the same bytes.
  Future<List<int>?> stopRecording() {
    final stopping =
        _recordStopping ??= _stopRecording().whenComplete(() {
          _recordStopping = null;
          _recordingStartedAt = null;
          _reportRecordingState();
        });
    _reportRecordingState();
    return stopping;
  }

  Future<List<int>?> _stopRecording() async {
    // A stop that overtakes its own start waits for it instead of missing it.
    await _recordStarting;

    final p = _recordProcess;
    final remotePath = _currentRecordingDevicePath;
    final localPath = _scrcpyLocalRecordPath;
    final usingScrcpy = _usingScrcpyRecord;
    final serverPids = _scrcpyRecordServerPids;

    _recordLimitTimer?.cancel();
    _usingScrcpyRecord = false;
    _scrcpyLocalRecordPath = null;
    _scrcpyRecordServerPids = {};

    if (usingScrcpy) {
      // scrcpy records directly to [localPath] on the host. It must exit on
      // its own so it can write the MP4 moov atom; a hard kill leaves an
      // unplayable file.
      if (p != null) await _stopScrcpyRecordProcess(p, serverPids);
      _recordProcess = null;
      _currentRecordingDevicePath = null;

      if (localPath == null) return null;

      // Give scrcpy a moment to flush and close the file
      await Future<void>.delayed(const Duration(milliseconds: 400));

      final file = File(localPath);
      if (await file.exists()) {
        final bytes = await file.readAsBytes();
        try {
          await file.delete();
        } catch (_) {}
        _system('Recording finalised via scrcpy (${bytes.length} bytes)');
        return bytes;
      }
      _system('scrcpy recording file not found at $localPath');
      return null;
    }

    // --- native screenrecord path ---
    if (remotePath == null) return null;

    try {
      // [p] is null when the recorder already ended by itself; the file is
      // complete then and only needs collecting.
      if (p != null) {
        // 1. Send SIGINT on the device to gracefully terminate screenrecord
        //    so the MP4 moov atom is properly written.
        //    If pkill is not permitted, kill the adb shell process directly.
        final pkillResult = await processRunner.run(adbPath, [
          '-s',
          serial,
          'shell',
          'pkill',
          '-2',
          'screenrecord',
        ]);

        if (pkillResult.exitCode != 0) {
          // pkill not permitted on this device — kill via the adb shell process
          try {
            p.kill(ProcessSignal.sigint);
          } catch (_) {
            try {
              p.kill();
            } catch (_) {}
          }
        }

        // 2. Wait for the process to exit (up to 6 s)
        try {
          await p.exitCode.timeout(const Duration(seconds: 6));
        } catch (_) {
          p.kill();
        }
      }
      _recordProcess = null;

      // Small delay to ensure Android filesystem syncs the file before pull
      await Future<void>.delayed(const Duration(milliseconds: 200));

      // 3. Pull MP4 to a local temp file
      final localTemp =
          '${Directory.systemTemp.path}/${_tempFileName('thruwire', 'mp4')}';
      final pullResult = await processRunner.run(adbPath, [
        '-s',
        serial,
        'pull',
        remotePath,
        localTemp,
      ]);

      // 4. Delete the temp file from the device regardless of pull outcome
      await processRunner.run(adbPath, [
        '-s',
        serial,
        'shell',
        'rm',
        '-f',
        remotePath,
      ]);
      _currentRecordingDevicePath = null;

      if (pullResult.exitCode != 0) {
        _system('Failed to pull recording from device: ${pullResult.stderr}');
        return null;
      }

      final file = File(localTemp);
      if (await file.exists()) {
        final bytes = await file.readAsBytes();
        try {
          await file.delete();
        } catch (_) {}
        _system(
          'Recording successfully pulled and finalised (${bytes.length} bytes)',
        );
        return bytes;
      }
    } catch (e) {
      _system('Error stopping recording: $e');
      // Do not leave it "finished": that would block every later recording.
      _recordProcess = null;
      _currentRecordingDevicePath = null;
    }
    return null;
  }

  /// Takes an instant screenshot from the device.
  ///
  /// On Windows, [adb exec-out] corrupts binary data with CRLF translation,
  /// so we fall back to writing to a temp file on the device and pulling it.
  Future<Uint8List?> takeScreenshot() async {
    if (_isDisposed) return null;

    // Try exec-out first (fast path, works on macOS/Linux and most Windows builds)
    try {
      final res = await processRunner.run(adbPath, [
        '-s',
        serial,
        'exec-out',
        'screencap',
        '-p',
      ], stdoutEncoding: null);
      if (res.exitCode == 0 && res.stdout is List<int>) {
        final bytes = Uint8List.fromList(res.stdout as List<int>);
        // Validate PNG magic bytes (137 P N G \r \n 26 \n)
        if (_isPng(bytes)) return bytes;
      }
    } catch (_) {}

    // Fallback: write PNG to /sdcard/tmp, pull, delete (safe on Windows exec-out)
    final tempName = _tempFileName('thruwire_sc', 'png');
    final remotePath = '/sdcard/$tempName';
    try {
      final captureResult = await processRunner.run(adbPath, [
        '-s',
        serial,
        'shell',
        'screencap',
        '-p',
        remotePath,
      ]);
      if (captureResult.exitCode != 0) return null;

      final localTemp = '${Directory.systemTemp.path}/$tempName';
      final pullResult = await processRunner.run(adbPath, [
        '-s',
        serial,
        'pull',
        remotePath,
        localTemp,
      ]);

      // Always clean up the remote temp file
      await processRunner.run(adbPath, [
        '-s',
        serial,
        'shell',
        'rm',
        '-f',
        remotePath,
      ]);

      if (pullResult.exitCode != 0) return null;

      final file = File(localTemp);
      if (await file.exists()) {
        final bytes = await file.readAsBytes();
        try {
          await file.delete();
        } catch (_) {}
        if (_isPng(bytes)) return bytes;
      }
    } catch (e) {
      _system('Screenshot fallback failed: $e');
    }
    return null;
  }

  /// Returns true if [bytes] starts with the PNG magic signature.
  static bool _isPng(Uint8List bytes) =>
      bytes.length > 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 && // P
      bytes[2] == 0x4E && // N
      bytes[3] == 0x47; // G

  /// Starts the persistent `adb shell` used for input injection, if needed.
  ///
  /// Concurrent callers share one in-flight start, so simultaneous requests
  /// cannot each spawn (and leak) their own shell.
  Future<void> _ensureInputShell() {
    if (_isDisposed || _inputShellProcess != null) return Future.value();
    return _inputShellStarting ??= _startInputShell().whenComplete(
      () => _inputShellStarting = null,
    );
  }

  Future<void> _startInputShell() async {
    if (_isDisposed) return;
    try {
      final p = await processRunner.start(adbPath, ['-s', serial, 'shell']);
      _inputShellProcess = p;
      _inputStdin = p.stdin;

      // A shell that dies (device unplugged, adb server killed) closes stdin
      // with an error. Nobody else observes `done`, so swallow it here instead
      // of letting it surface as an uncaught async error.
      unawaited(p.stdin.done.catchError((Object _) {}));

      _inputStdoutSub = p.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(_onInputShellLine, onError: (Object _) {});
      // Drain stderr so a chatty shell can never block on a full pipe.
      unawaited(p.stderr.drain<void>().catchError((Object _) {}));

      unawaited(
        p.exitCode.then((_) {
          if (_inputShellProcess == p) _resetInputShell();
        }),
      );
    } catch (e) {
      _system('Failed to start input shell: $e');
    }
  }

  /// Tears down the input shell and fails every command still awaiting an ack.
  void _resetInputShell() {
    final p = _inputShellProcess;
    _inputShellProcess = null;
    _inputStdin = null;
    _inputStdoutSub?.cancel();
    _inputStdoutSub = null;

    if (p != null) {
      try {
        p.kill();
      } catch (_) {}
    }

    final pending = _pendingInputAcks.values.toList();
    _pendingInputAcks.clear();
    for (final ack in pending) {
      if (!ack.isCompleted) ack.complete(false);
    }
  }

  /// Handles one stdout line from the input shell, resolving the matching ack.
  void _onInputShellLine(String line) {
    final m = _inputAckRe.firstMatch(line.trim());
    if (m == null) return;
    final ack = _pendingInputAcks.remove(int.parse(m.group(1)!));
    if (ack != null && !ack.isCompleted) ack.complete(m.group(2) == '0');
  }

  /// Runs [command] in the persistent shell and completes with whether it
  /// *finished without a shell-level error on the device*.
  ///
  /// Writing to stdin only proves the bytes were queued, so each command is
  /// followed by `echo "<token>:$?"`. The shell runs commands in order, so
  /// that echo is printed once [command] has finished and carries its exit
  /// status. Resolves `false` if the shell is unavailable, dies, or does not
  /// answer within [inputAckTimeout] (plus [extraTimeout]).
  ///
  /// Note this is the exit status of Android's `input` tool, which reports 0
  /// for some rejected arguments, so `true` means "ran to completion", not
  /// "the app received the event".
  ///
  /// Commands run strictly one at a time. Each real `input` call costs
  /// roughly a second (it starts a new `app_process`), so if every caller's
  /// timeout started when it was *queued*, a burst of a handful of commands
  /// would time out while merely waiting its turn, and every timeout resets
  /// the shell and discards what was queued behind it. Queueing here makes
  /// the timeout apply to the command actually in flight.
  Future<bool> _runInput(
    String command, {
    Duration extraTimeout = Duration.zero,
  }) {
    final previous = _inputQueueTail;
    final finished = Completer<void>();
    _inputQueueTail = finished.future;
    return previous
        .then((_) => _runInputNow(command, extraTimeout))
        .whenComplete(finished.complete);
  }

  Future<bool> _runInputNow(String command, Duration extraTimeout) async {
    if (_isDisposed) return false;
    await _ensureInputShell();
    final stdin = _inputStdin;
    if (stdin == null) return false;

    final id = ++_inputAckSeq;
    final ack = Completer<bool>();
    _pendingInputAcks[id] = ack;

    try {
      stdin.writeln(command);
      stdin.writeln('echo "$kInputAckPrefix$id:\$?"');
      await stdin.flush();
    } catch (e) {
      _pendingInputAcks.remove(id);
      _system('Input write failed: $e');
      _resetInputShell();
      return false;
    }

    return ack.future.timeout(
      inputAckTimeout + extraTimeout,
      onTimeout: () {
        _system('Input command timed out: $command');
        // The shell is wedged or the device stopped responding; start fresh
        // next time rather than queueing behind it.
        _resetInputShell();
        return false;
      },
    );
  }

  /// Sends a tap event to the device at (x, y).
  ///
  /// Returns true only if the command ran and exited 0 on the device.
  Future<bool> sendInputTap(int x, int y) => _runInput('input tap $x $y');

  /// Sends a swipe/drag event from (x1, y1) to (x2, y2) over [durationMs].
  Future<bool> sendInputSwipe(
    int x1,
    int y1,
    int x2,
    int y2, [
    int durationMs = 300,
  ]) => _runInput(
    'input swipe $x1 $y1 $x2 $y2 $durationMs',
    extraTimeout: Duration(milliseconds: durationMs),
  );

  /// Sends an Android keycode (e.g. 4 for Back, 3 for Home, 187 for App Switcher).
  Future<bool> sendInputKey(int keyCode) =>
      _runInput('input keyevent $keyCode');

  /// Sends raw text input to the active focused field with sanitization
  /// against shell injection.
  Future<bool> sendInputText(String text) async {
    // Strip control characters (including CR, LF, null bytes) to prevent command injection
    final cleaned = text.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '');
    if (cleaned.isEmpty) return false;

    // Encode spaces as %s for Android input command
    final spaceEncoded = cleaned.replaceAll(' ', '%s');
    // POSIX shell escape: wrap in single quotes and replace ' with '\''
    final escaped = spaceEncoded.replaceAll("'", r"'\''");
    return _runInput("input text '$escaped'");
  }

  /// Performs [input], which must be [InputCommand.isComplete].
  Future<bool> sendInput(InputCommand input) => switch (input.action) {
    'tap' => sendInputTap(input.x!, input.y!),
    'swipe' => sendInputSwipe(
      input.x1!,
      input.y1!,
      input.x2!,
      input.y2!,
      input.durationMs ?? InputCommand.kDefaultSwipeMs,
    ),
    'key' => sendInputKey(input.keyCode!),
    'text' => sendInputText(input.text!),
    _ => Future.value(false),
  };

  /// Launches an external scrcpy window for this device serial with zero host CPU cost.
  ///
  /// Concurrent calls share one launch, so a double click opens one window.
  Future<Map<String, dynamic>> launchScrcpy() =>
      _scrcpyLaunching ??= _launchScrcpy().whenComplete(
        () => _scrcpyLaunching = null,
      );

  Future<Map<String, dynamic>> _launchScrcpy() async {
    if (_isDisposed) {
      return {'status': 'error', 'message': 'Device session disposed'};
    }

    final existingProcess = _scrcpyProcess;
    if (existingProcess != null) {
      return {
        'status': 'launched',
        'serial': serial,
        'pid': existingProcess.pid,
      };
    }

    final executable = ScrcpyResolver.findScrcpyExecutable();
    if (executable == null) {
      return {
        'status': 'not_installed',
        'message':
            'scrcpy is not installed on this system. You can install it automatically in ThruWire.',
      };
    }

    try {
      final p = await processRunner.start(executable, [
        '-s',
        serial,
        '--window-title',
        'ThruWire mirror - $serial',
      ]);
      _scrcpyProcess = p;
      unawaited(
        p.exitCode.then((_) {
          if (_scrcpyProcess == p) _scrcpyProcess = null;
        }),
      );
      _system(
        'Launched scrcpy window for $serial (PID ${p.pid}) using $executable',
      );
      return {'status': 'launched', 'serial': serial, 'pid': p.pid};
    } catch (e) {
      return {
        'status': 'error',
        'message': 'Failed to launch scrcpy ($executable): $e',
      };
    }
  }

  Future<bool> stopScrcpy() async {
    // A stop that overtakes its own launch must still close that window.
    await _scrcpyLaunching;

    final process = _scrcpyProcess;
    if (process == null) return false;
    _scrcpyProcess = null;
    try {
      return process.kill();
    } catch (_) {
      return false;
    }
  }

  /// Disposes this session, terminating all associated processes.
  Future<void> dispose() async {
    _isDisposed = true;
    _recordLimitTimer?.cancel();
    await stopLogcat();
    await stopScrcpy();

    _resetInputShell();

    final recordP = _recordProcess;
    _recordProcess = null;
    if (recordP != null) {
      try {
        recordP.kill();
      } catch (_) {}
    }
    _currentRecordingDevicePath = null;
    _scrcpyLocalRecordPath = null;
    _reportRecordingState();

    await killOrphans();
  }
}
