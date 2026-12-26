import 'package:flutter/foundation.dart';

import '../../core/utils/ring_buffer_list.dart';
import '../../protocol/models/log_entry.dart';
import '../logcat/models/noise_filter.dart';
import '../../protocol/models/device_info.dart';

/// View display modes for multi-device workflows.
enum DeviceViewMode { singleOrTabs, grid }

/// Isolated log buffer and device-scoped state for a single connected device.
class DeviceTabState {
  DeviceTabState({required this.serial});

  final String serial;
  final List<LogEntry> lines = RingBufferList<LogEntry>(256);
  List<LogEntry> visible = [];
  String search = '';
  String minLevel = 'V';
  String packageFilter = '';
  bool useRegex = false;
  bool autoScroll = true;
  bool paused = false;
  NoiseFilterMode noiseMode = NoiseFilterMode.reduce;
  int? appPid;

  /// Cached PIDs resolved on the bridge for package names on this device.
  final Map<String, int?> packagePids = {};
}

/// Manages device discovery, active serial selection, tab states, and matrix/grid view modes.
class DeviceController extends ChangeNotifier {
  DeviceController({
    List<DeviceInfo> initialDevices = const [],
    String? initialActiveDevice,
  }) : _devices = initialDevices,
       _activeDevice = initialActiveDevice,
       _pickedDevice = initialActiveDevice;

  List<DeviceInfo> _devices = const [];
  String? _activeDevice;
  String? _pickedDevice;
  DeviceViewMode _viewMode = DeviceViewMode.singleOrTabs;

  final Map<String, DeviceTabState> _tabStates = {};

  // Getters
  List<DeviceInfo> get devices => _devices;
  String? get activeDevice => _activeDevice;
  String? get pickedDevice => _pickedDevice;
  DeviceViewMode get viewMode => _viewMode;
  Map<String, DeviceTabState> get tabStates => Map.unmodifiable(_tabStates);

  /// Retrieves or creates an isolated session state for a given device serial.
  DeviceTabState getOrCreateTab(String serial) {
    return _tabStates.putIfAbsent(serial, () => DeviceTabState(serial: serial));
  }

  /// Updates the connected devices list from server status messages.
  void updateDevices(List<DeviceInfo> devices, {String? serverActiveDevice}) {
    final devicesChanged = !listEquals(_devices, devices);
    final prevActive = _activeDevice;
    final prevPicked = _pickedDevice;

    _devices = devices;
    if (_activeDevice == null ||
        !_devices.any((d) => d.serial == _activeDevice)) {
      _activeDevice =
          serverActiveDevice ??
          (_devices.isNotEmpty ? _devices.first.serial : null);
      _pickedDevice = _activeDevice;
    }
    final activeSerials = _devices.map((d) => d.serial).toSet();
    final beforeTabCount = _tabStates.length;
    _tabStates.removeWhere((k, _) => !activeSerials.contains(k));

    if (devicesChanged ||
        _activeDevice != prevActive ||
        _pickedDevice != prevPicked ||
        _tabStates.length != beforeTabCount) {
      notifyListeners();
    }
  }

  /// Changes the currently active device tab.
  void setActiveDevice(String? serial) {
    if (_activeDevice == serial) return;
    _activeDevice = serial;
    _pickedDevice = serial;
    notifyListeners();
  }

  /// Changes the display view mode (Tabs vs MultiScreenGrid).
  void setViewMode(DeviceViewMode mode) {
    if (_viewMode == mode) return;
    _viewMode = mode;
    notifyListeners();
  }

  /// Toggles between single/tabs view and matrix grid view.
  void toggleViewMode() {
    _viewMode =
        _viewMode == DeviceViewMode.singleOrTabs
            ? DeviceViewMode.grid
            : DeviceViewMode.singleOrTabs;
    notifyListeners();
  }

  /// Records a resolved PID for a package on [serial].
  void setPackagePid(String serial, String? packageName, int? pid) {
    final tab = getOrCreateTab(serial);
    if (packageName != null && packageName.isNotEmpty) {
      tab.packagePids[packageName] = pid;
    }
    tab.appPid = pid;
  }

  /// Replaces the known package PIDs of every device with [pids].
  /// Returns whether anything changed.
  bool setPackagePids(Map<String, Map<String, int?>> pids) {
    var changed = false;
    for (final serial in {..._tabStates.keys, ...pids.keys}) {
      final next = pids[serial] ?? const <String, int?>{};
      final known = getOrCreateTab(serial).packagePids;
      if (mapEquals(known, next)) continue;
      known
        ..clear()
        ..addAll(next);
      changed = true;
    }
    return changed;
  }

  /// Applies device selection from dropdown or UI picker.
  void applyDevice(String? serial) {
    _pickedDevice = serial;
    if (serial != null && serial.isNotEmpty) {
      setActiveDevice(serial);
    }
    notifyListeners();
  }
}
