import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../../protocol/models/device_info.dart';
import 'process_runner.dart';

class AdbDeviceEntry {
  final String serial;
  final String state;
  final String? model;

  const AdbDeviceEntry({required this.serial, required this.state, this.model});

  bool get isAuthorized => state == 'device';

  /// Linux did not let adb open the USB device.
  bool get lacksUsbPermission => state == kNoPermissionsState;

  /// This device as clients see it.
  DeviceInfo toDeviceInfo() => DeviceInfo(
    serial: serial,
    model:
        model ??
        (state == 'unauthorized'
            ? 'Unauthorized (Accept USB debugging)'
            : state),
    authorized: isAuthorized,
    state: state,
  );
}

/// Tracks connected Android devices via push-based `adb track-devices` stream.
///
/// Avoids CPU-intensive polling and zero CPU footprint while idle.
class AdbTracker {
  AdbTracker({
    required this.adbPath,
    this.processRunner = const RealProcessRunner(),
    this.onDevicesChanged,
    this.onError,
  });

  final String adbPath;
  final ProcessRunner processRunner;
  final void Function(List<AdbDeviceEntry> devices)? onDevicesChanged;
  final void Function(String error)? onError;

  Process? _process;
  Timer? _reconnectTimer;
  bool _isDisposed = false;
  bool _refreshing = false;
  bool _refreshQueued = false;
  List<AdbDeviceEntry> _currentDevices = const [];

  List<AdbDeviceEntry> get devices => _currentDevices;

  /// Starts the push-based device listener.
  Future<void> start() async {
    _isDisposed = false;
    _reconnectTimer?.cancel();
    await _startTracking();
  }

  Future<void> _startTracking() async {
    if (_isDisposed) return;

    // Refresh model metadata initially
    await _refreshFullDeviceList();

    try {
      final p = await processRunner.start(adbPath, ['track-devices']);
      _process = p;

      p.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(
            _onTrackLine,
            onError: (Object e) {
              onError?.call('track-devices stdout error: $e');
              _scheduleReconnect();
            },
          );

      p.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen((l) => onError?.call('track-devices: $l'));

      unawaited(
        p.exitCode.then((code) {
          if (_process == p) {
            _process = null;
          }
          if (!_isDisposed) {
            _scheduleReconnect();
          }
        }),
      );
    } catch (e) {
      onError?.call('Could not start adb track-devices: $e');
      _scheduleReconnect();
    }
  }

  void _onTrackLine(String line) {
    // On any change event from track-devices (including empty line on disconnect),
    // refresh device list while coalescing bursts into a single sequential query.
    unawaited(_refreshFullDeviceList());
  }

  Future<void> _refreshFullDeviceList() async {
    if (_isDisposed) return;
    if (_refreshing) {
      _refreshQueued = true;
      return;
    }
    _refreshing = true;
    try {
      do {
        _refreshQueued = false;
        if (_isDisposed) break;
        try {
          final r = await processRunner.run(adbPath, ['devices', '-l']);
          final output = r.stdout as String;
          final parsed = parseAdbDevicesOutput(output);

          _currentDevices = parsed;
          onDevicesChanged?.call(_currentDevices);
        } catch (e) {
          onError?.call('Failed to refresh devices: $e');
        }
      } while (_refreshQueued && !_isDisposed);
    } finally {
      _refreshing = false;
    }
  }

  static final RegExp _noPermissions = RegExp(r'^(.*?)\s*\bno permissions\b');

  static List<AdbDeviceEntry> parseAdbDevicesOutput(String stdout) {
    final devices = <AdbDeviceEntry>[];
    for (final line in stdout.split('\n').skip(1)) {
      // `<serial> no permissions (<reason>); see [<url>] usb:1-2`. The serial
      // can be missing or a row of question marks: adb could not read it.
      final denied = _noPermissions.firstMatch(line.trim());
      if (denied != null) {
        final serial = denied.group(1)!.trim();
        devices.add(
          AdbDeviceEntry(
            serial: serial.isEmpty ? 'unknown device' : serial,
            state: kNoPermissionsState,
            model: 'No USB permission',
          ),
        );
        continue;
      }

      final parts = line.trim().split(RegExp(r'\s+'));
      if (parts.length < 2) continue;

      final serial = parts[0];
      final state = parts[1];

      if (state == 'unauthorized') {
        devices.add(
          AdbDeviceEntry(
            serial: serial,
            state: state,
            model: 'Unauthorized (Accept USB debugging)',
          ),
        );
        continue;
      }
      if (state == 'offline') {
        devices.add(
          AdbDeviceEntry(serial: serial, state: state, model: 'Offline'),
        );
        continue;
      }
      if (state != 'device') continue;

      String? model;
      for (final p in parts.skip(2)) {
        if (p.startsWith('model:')) model = p.substring(6);
      }
      devices.add(AdbDeviceEntry(serial: serial, state: state, model: model));
    }
    return devices;
  }

  void _scheduleReconnect() {
    if (_isDisposed) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 2), () {
      if (!_isDisposed) {
        _startTracking();
      }
    });
  }

  Future<void> stop() async {
    _isDisposed = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;

    final p = _process;
    _process = null;
    if (p != null) {
      try {
        p.kill();
      } catch (_) {}
    }
  }
}
