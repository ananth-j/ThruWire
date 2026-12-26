import 'dart:async';
import 'package:flutter/foundation.dart';

import '../../bridge/bridge_manager.dart' show activeBridgePort;
import '../../protocol/models/recording_info.dart';
import '../../core/utils/export.dart';
import 'services/capture_client.dart';

/// Callback signature for copying raw PNG bytes to the system clipboard.
typedef ImageClipboardCopier = Future<void> Function(List<int> pngBytes);

/// What this app shows for the recording of a device.
enum RecordingPhase { idle, starting, recording, saving }

@immutable
class RecordingStatus {
  const RecordingStatus(this.phase, {this.elapsed = Duration.zero, this.limit});

  static const RecordingStatus idle = RecordingStatus(RecordingPhase.idle);

  final RecordingPhase phase;

  /// How long it has been recording; zero in any other phase.
  final Duration elapsed;

  /// When the device will end the recording by itself, or null if it will not.
  final Duration? limit;
}

/// Service managing device screenshot capture, screen recording lifecycle,
/// and file export.
class CaptureService {
  CaptureService({
    CaptureClient? client,
    ImageClipboardCopier? copyImage,
    String? bridgeHost,
    int? bridgePort,
  }) : _client = client ?? CaptureClient(),
       _copyImage = copyImage ?? copyPngToClipboard,
       _bridgeHost =
           bridgeHost ?? (Uri.base.host.isEmpty ? '127.0.0.1' : Uri.base.host),
       _bridgePort = bridgePort;

  final CaptureClient _client;
  final ImageClipboardCopier _copyImage;
  final String _bridgeHost;
  final int? _bridgePort;

  /// Explicit port if one was given, else wherever the bridge actually is.
  int get _port => _bridgePort ?? activeBridgePort;

  final ValueNotifier<bool> isTakingScreenshot = ValueNotifier<bool>(false);

  /// Every device whose recording is not idle, by serial. Updated each second
  /// while one is recording.
  final ValueNotifier<Map<String, RecordingStatus>> recordings =
      ValueNotifier<Map<String, RecordingStatus>>(const {});

  /// What the bridge last reported. It is the source of truth: a recording can
  /// be started or stopped by another client, or end on the device.
  final Map<String, RecordingInfo> _reported = {};

  /// Requests of this app in flight. They take precedence over [_reported],
  /// which only catches up once the bridge has seen the request.
  final Map<String, RecordingPhase> _requests = {};

  Timer? _ticker;

  Uri _screenshotUri(String? serial) {
    return Uri(
      scheme: 'http',
      host: _bridgeHost,
      port: _port,
      path: '/api/screenshot',
      queryParameters: serial != null ? {'serial': serial} : null,
    );
  }

  Uri _recordStartUri(String serial, int bitRate) {
    return Uri(
      scheme: 'http',
      host: _bridgeHost,
      port: _port,
      path: '/api/record/start',
      queryParameters: {'serial': serial, 'bitRate': bitRate.toString()},
    );
  }

  Uri _recordStopUri(String serial) {
    return Uri(
      scheme: 'http',
      host: _bridgeHost,
      port: _port,
      path: '/api/record/stop',
      queryParameters: {'serial': serial},
    );
  }

  int _activeScreenshotCount = 0;

  /// Takes an instant screenshot from the active device and returns the raw PNG bytes.
  Future<Uint8List?> takeScreenshot({String? serial}) async {
    _activeScreenshotCount++;
    isTakingScreenshot.value = true;
    try {
      final bytes = await _client.getScreenshot(_screenshotUri(serial));
      return bytes;
    } finally {
      _activeScreenshotCount--;
      if (_activeScreenshotCount <= 0) {
        _activeScreenshotCount = 0;
        isTakingScreenshot.value = false;
      }
    }
  }

  /// The recording of [serial] as it should be shown now.
  RecordingStatus recordingOf(String? serial) =>
      recordings.value[serial] ?? RecordingStatus.idle;

  /// Starts native hardware-encoded screen recording on [serial].
  ///
  /// Returns false without doing anything unless that device is idle.
  Future<bool> startRecording({
    required String serial,
    int bitRate = 6000000,
  }) async {
    if (recordingOf(serial).phase != RecordingPhase.idle) return false;
    _setRequest(serial, RecordingPhase.starting);
    try {
      final started = await _client.startRecord(
        _recordStartUri(serial, bitRate),
      );
      if (started) {
        // Normally reported by now, unless the bridge does not do that.
        _reported.putIfAbsent(
          serial,
          () => RecordingInfo(
            serial: serial,
            state: RecordingState.recording,
            startedAt: DateTime.now(),
          ),
        );
      }
      return started;
    } finally {
      _setRequest(serial, null);
    }
  }

  /// Stops the recording of [serial], or collects the one the device ended,
  /// and returns the MP4 bytes.
  Future<Uint8List?> stopRecording({required String serial}) async {
    if (_requests.containsKey(serial) || !_reported.containsKey(serial)) {
      return null;
    }
    _setRequest(serial, RecordingPhase.saving);
    try {
      return await _client.stopRecord(_recordStopUri(serial));
    } finally {
      // Also after a failure: if it is still running, the bridge says so in
      // its next status.
      _reported.remove(serial);
      _setRequest(serial, null);
    }
  }

  /// Applies the complete list of recordings the bridge reports.
  ///
  /// Returns the devices whose recording has `finished` and should be
  /// collected now with [stopRecording], and those whose recording was `lost`:
  /// it is gone without anyone having stopped it.
  ({List<String> finished, List<String> lost}) syncRecordings(
    List<RecordingInfo> current,
  ) {
    final now = {
      for (final r in current)
        if (r.state != RecordingState.idle) r.serial: r,
    };
    final lost = [
      for (final r in _reported.values)
        if (!now.containsKey(r.serial) &&
            !_requests.containsKey(r.serial) &&
            (r.state == RecordingState.recording ||
                r.state == RecordingState.finished))
          r.serial,
    ];
    _reported
      ..clear()
      ..addAll(now);
    _publish();
    return (
      finished: [
        for (final r in now.values)
          if (r.state == RecordingState.finished &&
              !_requests.containsKey(r.serial))
            r.serial,
      ],
      lost: lost,
    );
  }

  void _setRequest(String serial, RecordingPhase? phase) {
    if (phase == null) {
      _requests.remove(serial);
    } else {
      _requests[serial] = phase;
    }
    _publish();
  }

  void _publish() {
    if (_isDisposed) return;
    recordings.value = {
      for (final serial in {..._reported.keys, ..._requests.keys})
        serial: _statusOf(serial),
    };

    if (recordings.value.values.any(
      (s) => s.phase == RecordingPhase.recording,
    )) {
      _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) => _publish());
    } else {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  RecordingStatus _statusOf(String serial) {
    final info = _reported[serial];
    final phase =
        _requests[serial] ??
        switch (info?.state) {
          null || RecordingState.idle => RecordingPhase.idle,
          RecordingState.starting => RecordingPhase.starting,
          RecordingState.recording => RecordingPhase.recording,
          RecordingState.stopping ||
          RecordingState.finished => RecordingPhase.saving,
        };
    if (phase != RecordingPhase.recording) return RecordingStatus(phase);

    final now = DateTime.now();
    final elapsed = now.difference(info?.startedAt ?? now);
    return RecordingStatus(
      phase,
      elapsed: elapsed.isNegative ? Duration.zero : elapsed,
      limit: info?.limit,
    );
  }

  /// Copies PNG screenshot [bytes] to the system clipboard.
  Future<void> copyScreenshotToClipboard(List<int> bytes) async {
    if (bytes.isEmpty) {
      throw ArgumentError.value(bytes, 'bytes', 'Screenshot data is empty');
    }
    await _copyImage(bytes);
  }

  /// Exports screenshot bytes to user's Downloads directory.
  Future<String> saveScreenshot(List<int> bytes, {String? serial}) async {
    final timestamp = DateTime.now().toIso8601String().replaceAll(
      RegExp(r'[:.]'),
      '-',
    );
    final filename = 'screenshot_${serial ?? 'device'}_$timestamp.png';
    return exportBinary(bytes, filename);
  }

  /// Exports MP4 recording bytes to user's Downloads directory.
  Future<String> saveRecording(List<int> bytes, {String? serial}) async {
    final timestamp = DateTime.now().toIso8601String().replaceAll(
      RegExp(r'[:.]'),
      '-',
    );
    final filename = 'screenrecord_${serial ?? 'device'}_$timestamp.mp4';
    return exportBinary(bytes, filename);
  }

  bool _isDisposed = false;

  void dispose() {
    _isDisposed = true;
    _ticker?.cancel();
    isTakingScreenshot.dispose();
    recordings.dispose();
  }
}
