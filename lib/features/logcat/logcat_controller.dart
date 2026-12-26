import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../bridge/bridge_connection.dart';
import '../../core/constants.dart';
import '../../core/utils/export.dart';
import '../../protocol/commands.dart';
import '../../protocol/messages.dart';
import '../../protocol/models/adb_status.dart';
import '../../protocol/models/device_info.dart';
import '../../protocol/models/log_entry.dart';
import '../devices/device_controller.dart';
import 'filter_preset_store.dart';
import 'log_filter.dart';
import 'log_formatter.dart';
import 'log_tab_layout.dart';
import 'models/column_config.dart';
import 'models/filter_preset.dart';
import 'models/log_tab_state.dart';
import 'models/noise_filter.dart';
import 'regex_filter_worker.dart';

// Re-export device, tab, and noise models for backward compatibility
export '../devices/device_controller.dart'
    show DeviceViewMode, DeviceTabState, DeviceController;
export 'log_tab_layout.dart' show LogSplitAxis;
export 'models/log_tab_state.dart' show LogTabState;
export 'models/noise_filter.dart' show NoiseFilterMode, NoiseFilter;

/// State of the logcat screen: the open tabs and panes, and the log buffers
/// that feed them.
///
/// Talking to the bridge ([BridgeConnection]), deciding what a tab shows
/// ([LogFilter]), arranging tabs in panes ([LogTabLayout]), text output
/// ([LogFormatter]) and saved presets ([FilterPresetStore]) live in their own
/// classes.
class LogcatController extends ChangeNotifier with WidgetsBindingObserver {
  /// Takes ownership of [connection] and closes it in [dispose].
  LogcatController({
    int maxLines = kMaxLines,
    DeviceController? deviceController,
    BridgeConnection? connection,
  }) : _maxLines = maxLines,
       _deviceController = deviceController ?? DeviceController(),
       _connection = connection ?? BridgeConnection() {
    _deviceController.addListener(_onDeviceChanged);
    _connection.addListener(notifyListeners);
    _presetStore.addListener(notifyListeners);
    _messages = _connection.messages.listen(handleMessage);
    _attachTabListeners(_layout.tabs.first);
  }

  final int _maxLines;
  final DeviceController _deviceController;
  final BridgeConnection _connection;
  final FilterPresetStore _presetStore = FilterPresetStore();
  late final StreamSubscription<BridgeMessage> _messages;

  void _onDeviceChanged() {
    // Tabs without a pinned device follow the active one.
    _syncPackageFilters();
    notifyListeners();
  }

  /// Packages the bridge has been told to track, by device serial.
  final Map<String, Set<String>> _sentPackages = {};

  /// Tells the bridge which packages the open tabs filter by, per device, so
  /// it can report a PID for each of them. Only sends what changed.
  void _syncPackageFilters() {
    if (!_connection.isLive) return;

    // The bridge drops commands for devices that are not connected and
    // authorized, and forgets a device's packages when it is unplugged.
    final wanted = <String, Set<String>>{
      for (final d in _deviceController.devices)
        if (d.authorized) d.serial: {},
    };
    for (final tab in _layout.tabs) {
      final pkg = tab.packageFilter.trim();
      if (pkg.isNotEmpty) wanted[_effectiveSerialFor(tab)]?.add(pkg);
    }

    _sentPackages.removeWhere((serial, _) => !wanted.containsKey(serial));
    wanted.forEach((serial, packages) {
      final sent = _sentPackages[serial] ?? const <String>{};
      if (setEquals(sent, packages)) return;
      _sentPackages[serial] = packages;
      sendCommand(FilterCommand.all(packages.toList(), serial: serial));
    });
  }

  final Map<String, VoidCallback> _scrollListeners = {};
  final Map<String, Timer> _searchDebounces = {};
  final Set<String> _pendingScrollTabs = {};
  bool _isProgrammaticScroll = false;

  bool _isDisposed = false;
  String _serverStatus = '';
  AdbStatus? _adbStatus;
  int? _appPid;
  String? _lastStatusPackage;

  // Multi-tab & split state (Android Studio Logcat-style)
  final LogTabLayout _layout = LogTabLayout();
  final ValueNotifier<double> splitRatioNotifier = ValueNotifier<double>(0.5);

  DeviceTabState _getOrCreateDeviceBuffer(String serial) =>
      _deviceController.getOrCreateTab(serial);

  LogColumnConfig _columns = const LogColumnConfig();

  // Background mode tracking (Phase 2.4)
  bool _isAppActive = true;
  bool _needsUiSync = false;

  // Fallback empty notifiers when not split
  final ValueNotifier<List<LogEntry>> _emptyVisibleNotifier =
      ValueNotifier<List<LogEntry>>(const []);
  final ValueNotifier<LogStats> _emptyStatsNotifier = ValueNotifier<LogStats>((
    total: 0,
    visible: 0,
    hiddenNoise: 0,
  ));
  final ScrollController _dummyScrollController = ScrollController();

  // Active tab delegated getters
  int get maxLines => _maxLines;
  List<LogEntry> get lines => activeTab.lines;
  List<LogEntry> get visible => activeTab.visible;
  ValueNotifier<List<LogEntry>> get visibleNotifier =>
      activeTab.visibleNotifier;
  ValueNotifier<LogStats> get statsNotifier => activeTab.statsNotifier;
  ScrollController get scrollController => activeTab.scrollController;
  TextEditingController get searchController => activeTab.searchController;
  TextEditingController get pkgController => activeTab.pkgController;

  /// `connecting`, `live` or `offline`.
  String get connection => _connection.state.name;

  /// Explains an unusual bridge situation (fallback port, failed start, or a
  /// non-ThruWire program on the port); null when there is nothing to say.
  String? get bridgeNote => _connection.note;
  String get serverStatus => _serverStatus;

  /// Whether the bridge has adb; null until it said so.
  AdbStatus? get adbStatus => _adbStatus;

  /// Phones are connected, but Linux lets adb open none of them, and there is
  /// no log on screen that would be worth keeping.
  bool get needsUsbPermission =>
      devices.isNotEmpty &&
      devices.every((d) => d.lacksUsbPermission) &&
      lines.isEmpty;

  /// Effective PID for the active tab's package filter on its target device.
  int? get appPid => appPidForTab(activeTab);

  int? appPidForTab(LogTabState tab) {
    final pkg = tab.packageFilter.trim();
    final serial = _effectiveSerialFor(tab);
    if (pkg.isNotEmpty) {
      if (serial != null) {
        final pids = _deviceController.tabStates[serial]?.packagePids;
        if (pids != null && pids.containsKey(pkg)) return pids[pkg];
      }
      return _lastStatusPackage == pkg ? _appPid : null;
    }
    return _appPid;
  }

  List<DeviceInfo> get devices => _deviceController.devices;
  String? get activeDevice => activeTabSerial ?? _deviceController.activeDevice;
  String? get pickedDevice =>
      activeTab.deviceSerial ?? _deviceController.pickedDevice;
  DeviceViewMode get viewMode => _deviceController.viewMode;
  Map<String, DeviceTabState> get tabStates => _deviceController.tabStates;
  DeviceController get deviceController => _deviceController;
  List<FilterPreset> get presets => _presetStore.presets;
  String get search => activeTab.search;
  String get minLevel => activeTab.minLevel;
  bool get paused => activeTab.paused;
  bool get wrap => activeTab.wrap;
  bool get autoScroll => activeTab.autoScroll;
  bool get useRegex => activeTab.useRegex;
  NoiseFilterMode get noiseMode => activeTab.noiseMode;
  bool get reduceNoise => activeTab.noiseMode == NoiseFilterMode.reduce;
  int get hiddenNoiseCount => activeTab.hiddenNoiseCount;
  LogColumnConfig get columns => _columns;

  // Multi-tab & split getters
  List<LogTabState> get logTabs => List.unmodifiable(_layout.tabs);
  String get activeTabId => activeTab.id;
  LogTabState get activeTab => _layout.active;
  int get activeTabIndex => _layout.activeIndex;
  String? get activeTabSerial => _effectiveSerialFor(activeTab);

  LogSplitAxis get splitAxis => _layout.splitAxis;
  double get splitRatio => splitRatioNotifier.value;
  int get focusedPane => _layout.focusedPane;
  bool get isSplit => _layout.isSplit;
  LogTabState get primaryTab => _layout.primary;
  LogTabState? get secondaryTab => _layout.secondary;

  // Pane-specific accessors
  ValueNotifier<List<LogEntry>> get primaryVisibleNotifier =>
      primaryTab.visibleNotifier;
  ValueNotifier<LogStats> get primaryStatsNotifier => primaryTab.statsNotifier;
  ScrollController get primaryScrollController => primaryTab.scrollController;
  List<LogEntry> get primaryLines => primaryTab.lines;
  List<LogEntry> get primaryVisible => primaryTab.visible;

  ValueNotifier<List<LogEntry>> get secondaryVisibleNotifier =>
      secondaryTab?.visibleNotifier ?? _emptyVisibleNotifier;
  ValueNotifier<LogStats> get secondaryStatsNotifier =>
      secondaryTab?.statsNotifier ?? _emptyStatsNotifier;
  ScrollController get secondaryScrollController =>
      secondaryTab?.scrollController ?? _dummyScrollController;
  List<LogEntry> get secondaryLines => secondaryTab?.lines ?? const [];
  List<LogEntry> get secondaryVisible => secondaryTab?.visible ?? const [];

  String? _effectiveSerialFor(LogTabState tab) =>
      tab.deviceSerial ?? _deviceController.activeDevice;

  void _attachTabListeners(LogTabState tab) {
    if (_scrollListeners.containsKey(tab.id)) return;
    void listener() => _onTabScroll(tab);
    _scrollListeners[tab.id] = listener;
    tab.scrollController.addListener(listener);
  }

  void _detachAndDisposeTab(LogTabState tab) {
    _searchDebounces.remove(tab.id)?.cancel();
    final listener = _scrollListeners.remove(tab.id);
    if (listener != null && !tab.isDisposed) {
      tab.scrollController.removeListener(listener);
    }
    try {
      WidgetsBinding.instance.addPostFrameCallback((_) => tab.dispose());
    } catch (_) {
      tab.dispose();
    }
    _syncPackageFilters();
  }

  void init() {
    WidgetsBinding.instance.addObserver(this);
    LogFilter.compile(activeTab);

    loadColumnConfig().then((c) {
      if (_isDisposed) return;
      _columns = c;
      notifyListeners();
    });
    unawaited(_presetStore.load());
    unawaited(clearSavedLogTabs());
    unawaited(_connection.start());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (_isAppActive != active) {
      _isAppActive = active;
      if (_isAppActive && _needsUiSync) {
        _needsUiSync = false;
        _recomputeVisiblePanes();
      }
    }
  }

  void _onTabScroll(LogTabState tab) {
    if (_isProgrammaticScroll || !tab.scrollController.hasClients) return;
    final max = tab.scrollController.position.maxScrollExtent;
    final current = tab.scrollController.offset;
    final atBottom = max <= 0 || current >= (max - 50);

    if (atBottom && !tab.autoScroll) {
      tab.autoScroll = true;
      notifyListeners();
    } else if (!atBottom && tab.autoScroll) {
      tab.autoScroll = false;
      tab.scrollOffset = current;
      notifyListeners();
    } else if (!tab.autoScroll) {
      tab.scrollOffset = current;
    }
  }

  static const double _rowExtent = 23.0;

  void _jumpToWithoutScrollTrigger(ScrollController ctrl, double offset) {
    _isProgrammaticScroll = true;
    try {
      ctrl.jumpTo(offset);
    } finally {
      _isProgrammaticScroll = false;
    }
  }

  void scrollToBottom([String? tabId]) {
    final tab = tabId != null ? (_layout.byId(tabId) ?? activeTab) : activeTab;
    if (!_isAppActive || !tab.scrollController.hasClients) return;

    if (!tab.wrap && tab.visible.isNotEmpty) {
      final viewportHeight = tab.scrollController.position.viewportDimension;
      final totalHeight = tab.visible.length * _rowExtent;
      final target = (totalHeight - viewportHeight).clamp(0.0, double.infinity);
      _jumpToWithoutScrollTrigger(tab.scrollController, target);
    } else {
      if (!_pendingScrollTabs.add(tab.id)) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _pendingScrollTabs.remove(tab.id);
        if (!tab.isDisposed &&
            tab.autoScroll &&
            tab.scrollController.hasClients) {
          _jumpToWithoutScrollTrigger(
            tab.scrollController,
            tab.scrollController.position.maxScrollExtent,
          );
        }
      });
    }
  }

  void scrollToEndForTab(String tabId) {
    final tab = _layout.byId(tabId);
    if (tab == null) return;
    scrollToBottom(tab.id);
    tab.autoScroll = true;
    notifyListeners();
  }

  void scrollToEnd() => scrollToEndForTab(activeTabId);

  void scrollToTopForTab(String tabId) {
    final tab = _layout.byId(tabId);
    if (tab == null) return;
    tab.autoScroll = false;
    tab.scrollOffset = 0.0;
    notifyListeners();
    if (tab.scrollController.hasClients) {
      _jumpToWithoutScrollTrigger(tab.scrollController, 0);
    }
  }

  void scrollToTop() => scrollToTopForTab(activeTabId);

  void sendCommand(BridgeCommand cmd) => _connection.send(cmd);

  @visibleForTesting
  void handleMessage(BridgeMessage message) {
    switch (message) {
      case HistoryMessage(:final lines, :final serial):
        final targetSerial = serial ?? _deviceController.activeDevice;
        if (targetSerial != null) {
          final devBuf = _getOrCreateDeviceBuffer(targetSerial);
          devBuf.lines
            ..clear()
            ..addAll(lines);
        }
        final visibleIds = _layout.shown.map((t) => t.id).toSet();
        for (final t in _layout.tabs) {
          if (!visibleIds.contains(t.id) &&
              (targetSerial == null ||
                  _effectiveSerialFor(t) == targetSerial)) {
            t.needsRecompute = true;
          }
        }
        for (final tab in _layout.shown) {
          _applyHistoryToTab(tab, lines, targetSerial);
        }
        break;

      case LogBatchMessage(:final lines, :final serial):
        final targetSerial = serial ?? _deviceController.activeDevice;
        if (targetSerial == null) {
          final hasUnpaused = _layout.shown.any((t) => !t.paused);
          if (!hasUnpaused) return;
        } else {
          final matchingTabs =
              _layout.tabs
                  .where((t) => _effectiveSerialFor(t) == targetSerial)
                  .toList();
          final hasUnpausedTab =
              matchingTabs.isEmpty || matchingTabs.any((t) => !t.paused);
          if (!hasUnpausedTab) return;

          final devBuf = _getOrCreateDeviceBuffer(targetSerial);
          devBuf.lines.addAll(lines);
          final anyScrollPaused = matchingTabs.any((t) => !t.autoScroll);
          final cap = anyScrollPaused ? _maxLines * 2 : _maxLines;
          final devExcess = devBuf.lines.length - cap;
          if (devExcess > 0) {
            devBuf.lines.removeRange(0, devExcess);
          }
        }

        for (final tab in _layout.shown) {
          _applyBatchToTab(tab, lines, targetSerial);
        }
        break;

      case ClearMessage(:final serial):
        final targetSerial = serial ?? _deviceController.activeDevice;
        if (targetSerial != null) {
          _deviceController.tabStates[targetSerial]?.lines.clear();
          for (final t in _layout.tabs) {
            if (_effectiveSerialFor(t) == targetSerial) {
              t.clearedAfterSeq = null;
              t.pausedBufferSnapshot = null;
            }
          }
        } else {
          activeTab.clearedAfterSeq = null;
          activeTab.pausedBufferSnapshot = null;
        }

        final visibleIds = _layout.shown.map((t) => t.id).toSet();
        for (final t in _layout.tabs) {
          if (!visibleIds.contains(t.id) &&
              (targetSerial == null ||
                  _effectiveSerialFor(t) == targetSerial)) {
            t.needsRecompute = true;
          }
        }
        for (final tab in _layout.shown) {
          final paneSerial = _effectiveSerialFor(tab);
          if (targetSerial == null ||
              paneSerial == null ||
              targetSerial == paneSerial) {
            tab.lines.clear();
            tab.hiddenNoiseCount = 0;
            _recomputeTab(tab, notifyController: tab.id == activeTabId);
          }
        }
        break;

      case StatusMessage(
        :final status,
        :final package,
        :final pid,
        :final devices,
        :final activeDevice,
        :final serial,
        :final packagePids,
        :final adb,
      ):
        final pidSerial =
            serial ?? activeDevice ?? _deviceController.activeDevice;
        final prevCachedPid =
            pidSerial != null
                ? _deviceController.tabStates[pidSerial]?.packagePids[package]
                : null;
        final pidsBefore = {
          for (final t in _layout.tabs) t.id: appPidForTab(t),
        };
        final pidsChanged =
            packagePids != null &&
            _deviceController.setPackagePids(packagePids);
        final unchanged =
            !pidsChanged &&
            _serverStatus == status &&
            _adbStatus == adb &&
            _appPid == pid &&
            _lastStatusPackage == package &&
            _deviceController.activeDevice == activeDevice &&
            listEquals(_deviceController.devices, devices) &&
            (package == null || prevCachedPid == pid);
        if (unchanged) {
          _syncPackageFilters(); // first status after a reconnect
          break;
        }

        _serverStatus = status;
        _adbStatus = adb;
        _appPid = pid;
        _lastStatusPackage = package;
        if (pidSerial != null && packagePids == null) {
          _deviceController.setPackagePid(pidSerial, package, pid);
        }
        _deviceController.updateDevices(
          devices,
          serverActiveDevice: activeDevice,
        );
        _syncPackageFilters();
        _refilterTabsWithNewPid(pidsBefore);
        notifyListeners();
        break;

      case HandshakeMessage():
        _sentPackages.clear(); // a new connection starts without any filter
        break;

      case UnknownMessage():
        break;
    }
  }

  /// Re-evaluates tabs whose package got a new PID. When an app restarts, its
  /// first lines arrive before the bridge knows the new PID, so they were
  /// filtered out although they belong to the package.
  void _refilterTabsWithNewPid(Map<String, int?> pidsBefore) {
    final visibleIds = {for (final t in _layout.shown) t.id};
    for (final tab in _layout.tabs) {
      if (tab.packageFilter.trim().isEmpty) continue;
      final pid = appPidForTab(tab);
      if (pid == null || pid == pidsBefore[tab.id]) continue;
      if (visibleIds.contains(tab.id) && _isAppActive) {
        _recomputeTab(tab, notifyController: false);
        if (tab.autoScroll) scrollToBottom(tab.id);
      } else {
        tab.needsRecompute = true;
        if (!_isAppActive) _needsUiSync = true;
      }
    }
  }

  void _applyHistoryToTab(
    LogTabState tab,
    List<LogEntry> lines,
    String? targetSerial,
  ) {
    final tabSerial = _effectiveSerialFor(tab);
    if (targetSerial != null &&
        tabSerial != null &&
        targetSerial != tabSerial) {
      return;
    }
    if (tab.paused) return;

    tab.lines
      ..clear()
      ..addAll(lines);
    _recomputeTab(tab, notifyController: tab.id == activeTabId);
    if (tab.autoScroll) {
      scrollToBottom(tab.id);
    }
  }

  void _applyBatchToTab(
    LogTabState tab,
    List<LogEntry> lines,
    String? targetSerial,
  ) {
    final tabSerial = _effectiveSerialFor(tab);
    if (targetSerial != null &&
        tabSerial != null &&
        targetSerial != tabSerial) {
      return;
    }
    if (tab.paused) return;

    tab.lines.addAll(lines);
    final maxCapacity = tab.autoScroll ? _maxLines : _maxLines * 2;
    final excess = tab.lines.length - maxCapacity;
    if (excess > 0) {
      tab.lines.removeRange(0, excess);
    }

    if (!_isAppActive) {
      _needsUiSync = true;
      return;
    }

    final filter = LogFilter(
      tab,
      appPid: appPidForTab(tab),
      regex: _regexWorker,
    );
    final passing = <LogEntry>[];
    for (final l in lines) {
      switch (filter.evaluate(l)) {
        case LogVerdict.show:
          passing.add(l);
        case LogVerdict.hideAsNoise:
          tab.hiddenNoiseCount++;
        case LogVerdict.hide:
          break;
      }
    }
    if (excess > 0 && tab.hiddenNoiseCount > tab.lines.length) {
      tab.hiddenNoiseCount = (tab.lines.length - tab.visible.length).clamp(
        0,
        tab.lines.length,
      );
    }
    if (passing.isNotEmpty) {
      tab.visible.addAll(passing);
    }
    // After adding: a batch larger than the buffer has lines that are already
    // trimmed from it.
    var trimmedVisible = false;
    if (excess > 0) {
      final beforeLen = tab.visible.length;
      _trimVisibleToBufferStart(tab);
      trimmedVisible = tab.visible.length != beforeLen;
    }

    tab.publishVisibleAndStats(
      listChanged: passing.isNotEmpty || trimmedVisible,
    );
    if (tab.autoScroll && passing.isNotEmpty) {
      scrollToBottom(tab.id);
    }
  }

  // ---------------------------------------------------------------------------
  // Multi-tab & split-pane management
  // ---------------------------------------------------------------------------

  void _syncTabLinesFromBuffer(LogTabState tab) {
    if (tab.paused && tab.pausedBufferSnapshot != null) {
      tab.lines
        ..clear()
        ..addAll(tab.pausedBufferSnapshot!);
      return;
    }
    final serial = _effectiveSerialFor(tab);
    if (serial != null) {
      final devBuf = _getOrCreateDeviceBuffer(serial);
      tab.lines
        ..clear()
        ..addAll(devBuf.lines);
    }
  }

  /// Adds a new log tab and opens it in the currently focused pane.
  String addTab({
    String? deviceSerial,
    FilterPreset? preset,
    bool duplicateCurrent = false,
    String? title,
  }) {
    final num = _layout.takeNumber();
    final id = 'tab_$num';
    final current = activeTab;

    final LogTabState newTab;
    if (duplicateCurrent) {
      newTab = current.copyWith(
        id: id,
        title: title ?? '${current.displayTitle} ($num)',
        isCustomTitle: title != null || current.isCustomTitle,
        paused: false,
      );
    } else if (preset != null) {
      newTab = LogTabState(
        id: id,
        title: title ?? preset.name,
        isCustomTitle: true,
        deviceSerial: deviceSerial ?? current.deviceSerial,
        packageFilter: preset.package,
        search: preset.search,
        minLevel: preset.minLevel,
        useRegex: preset.useRegex,
      );
    } else {
      newTab = LogTabState(
        id: id,
        title: title ?? 'Logcat $num',
        isCustomTitle: title != null,
        deviceSerial: deviceSerial ?? current.deviceSerial,
      );
    }

    newTab.needsRecompute = true;
    _attachTabListeners(newTab);
    _layout.add(newTab);
    selectTab(newTab.id);
    return newTab.id;
  }

  String duplicateTab(String tabId) {
    final idx = _layout.tabs.indexWhere((t) => t.id == tabId);
    if (idx < 0) return addTab(duplicateCurrent: true);
    if (activeTabId != tabId) {
      selectTab(tabId);
    }
    return addTab(duplicateCurrent: true);
  }

  void reorderTab(String draggedTabId, int newIndex) {
    if (_layout.reorder(draggedTabId, newIndex)) notifyListeners();
  }

  void splitWithTab(
    String tabId,
    LogSplitAxis axis, {
    bool putInPrimary = false,
  }) {
    if (axis == LogSplitAxis.none) {
      closeSplit();
      return;
    }
    if (_layout.byId(tabId) == null) return;

    _layout.split(
      tabId,
      axis,
      putInPrimary: putInPrimary,
      findSibling: () => _findOrCreateSiblingTabId(tabId),
    );
    _layout.shown.forEach(_syncTabLinesFromBuffer);
    _syncPackageFilters();
    _recomputeVisiblePanes();
  }

  String _findOrCreateSiblingTabId(String tabId) {
    for (final t in _layout.tabs) {
      if (t.id != tabId) return t.id;
    }
    final num = _layout.takeNumber();
    final created = _layout
        .byId(tabId)!
        .copyWith(
          id: 'tab_$num',
          title: 'Logcat $num',
          isCustomTitle: false,
          paused: false,
        );
    _attachTabListeners(created);
    _layout.add(created);
    return created.id;
  }

  void toggleSplit([LogSplitAxis axis = LogSplitAxis.horizontal]) {
    if (isSplit) {
      closeSplit();
    } else {
      splitWithTab(activeTabId, axis);
    }
  }

  void closeSplit() {
    if (!isSplit) return;
    _layout.unsplit();
    _syncTabLinesFromBuffer(activeTab);
    _recomputeTab(activeTab);
  }

  void setSplitRatio(double ratio) {
    final clamped = ratio.clamp(0.2, 0.8);
    if ((splitRatioNotifier.value - clamped).abs() < 0.001) return;
    splitRatioNotifier.value = clamped;
  }

  void focusPane(int paneIndex) {
    if (!isSplit) return;
    if (paneIndex != 0 && paneIndex != 1) return;
    if (focusedPane == paneIndex) return;

    _layout.focus(paneIndex);

    final nextSerial = activeTabSerial;
    if (nextSerial != null && nextSerial != _deviceController.activeDevice) {
      _deviceController.setActiveDevice(nextSerial);
      sendCommand(DeviceCommand(nextSerial));
    }
    notifyListeners();
  }

  void selectTab(String tabId) {
    final target = _layout.byId(tabId);
    if (target == null) return;

    if (activeTabId == tabId) return;
    final shownIn = _layout.paneOf(tabId);
    if (shownIn != null) {
      focusPane(shownIn);
      return;
    }

    final prevSerial = activeTabSerial;
    _layout.show(tabId);

    final nextSerial = _effectiveSerialFor(target);
    final devBuf =
        nextSerial != null ? _getOrCreateDeviceBuffer(nextSerial) : null;
    if (nextSerial != null && nextSerial != _deviceController.activeDevice) {
      _deviceController.setActiveDevice(nextSerial);
      if (devBuf!.lines.isEmpty) {
        sendCommand(DeviceCommand(nextSerial));
      }
    } else if (nextSerial != null &&
        nextSerial != prevSerial &&
        devBuf!.lines.isEmpty) {
      sendCommand(DeviceCommand(nextSerial));
    }

    _syncPackageFilters();

    var switchedContentChanged = false;
    if (!target.paused && devBuf != null) {
      switchedContentChanged = _syncAndFilterTabFast(
        target,
        devBuf,
        nextSerial,
      );
    }

    if (!switchedContentChanged) {
      notifyListeners();
    }

    if (switchedContentChanged) {
      if (target.autoScroll) {
        scrollToBottom(target.id);
      } else {
        final offset = target.scrollOffset;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!target.isDisposed && target.scrollController.hasClients) {
            final max = target.scrollController.position.maxScrollExtent;
            target.scrollController.jumpTo(offset.clamp(0.0, max));
          }
        });
      }
    }
  }

  /// Syncs [target] with [devBuf] in O(1) when unchanged, O(delta) when new
  /// lines were appended while inactive, or full recompute only when dirty.
  /// Returns `true` if [target]'s visible rows or buffer changed.
  bool _syncAndFilterTabFast(
    LogTabState target,
    DeviceTabState devBuf,
    String? serial,
  ) {
    final bufLines = devBuf.lines;
    if (!target.needsRecompute &&
        target.lines.length == bufLines.length &&
        (bufLines.isEmpty ||
            (target.lines.first.seq == bufLines.first.seq &&
                target.lines.last.seq == bufLines.last.seq))) {
      return false;
    }

    if (!target.needsRecompute &&
        target.lines.isNotEmpty &&
        bufLines.isNotEmpty &&
        bufLines.last.seq > target.lines.last.seq) {
      final lastKnownSeq = target.lines.last.seq;
      var matchIdx = -1;
      for (var i = bufLines.length - 1; i >= 0; i--) {
        if (bufLines[i].seq == lastKnownSeq) {
          matchIdx = i;
          break;
        }
        if (bufLines[i].seq < lastKnownSeq) break;
      }
      if (matchIdx >= 0) {
        final delta = bufLines.sublist(matchIdx + 1);
        _applyBatchToTab(target, delta, serial);
        notifyListeners();
        return delta.isNotEmpty;
      }
    }

    _syncTabLinesFromBuffer(target);
    _recomputeTab(target);
    return true;
  }

  void selectNextTab() {
    if (_layout.tabs.length <= 1) return;
    final nextIdx = (activeTabIndex + 1) % _layout.tabs.length;
    selectTab(_layout.tabs[nextIdx].id);
  }

  void selectPreviousTab() {
    if (_layout.tabs.length <= 1) return;
    final prevIdx =
        (activeTabIndex - 1 + _layout.tabs.length) % _layout.tabs.length;
    selectTab(_layout.tabs[prevIdx].id);
  }

  void selectTabByIndex(int index) {
    if (index < 0 || index >= _layout.tabs.length) return;
    selectTab(_layout.tabs[index].id);
  }

  void closeTab(String tabId) {
    final idx = _layout.indexOf(tabId);
    if (idx < 0 || _layout.tabs.length <= 1) return;

    // In a split, closing a shown tab leaves the other one on screen.
    final endsSplit = isSplit && _layout.paneOf(tabId) != null;
    if (!endsSplit && activeTabId == tabId) {
      selectTab(_layout.tabs[idx > 0 ? idx - 1 : 1].id);
    }
    final removed = _layout.remove((t) => t.id == tabId);
    if (endsSplit) {
      _syncTabLinesFromBuffer(activeTab);
      _recomputeTab(activeTab, notifyController: false);
    }
    removed.forEach(_detachAndDisposeTab);
    notifyListeners();
  }

  void closeOtherTabs(String tabId) {
    if (_layout.byId(tabId) == null || _layout.tabs.length <= 1) return;
    _layout.unsplit();
    selectTab(tabId);
    _layout.remove((t) => t.id != tabId).forEach(_detachAndDisposeTab);
    notifyListeners();
  }

  void closeTabsToRight(String tabId) {
    final idx = _layout.indexOf(tabId);
    if (idx < 0 || idx >= _layout.tabs.length - 1) return;
    if (activeTabIndex > idx) selectTab(tabId);

    final toRemove = _layout.tabs.sublist(idx + 1).toSet();
    _layout.remove(toRemove.contains).forEach(_detachAndDisposeTab);
    notifyListeners();
  }

  void renameTab(String tabId, String title) {
    final tab = _layout.byId(tabId);
    if (tab == null) return;
    final trimmed = title.trim();
    tab.isCustomTitle = trimmed.isNotEmpty;
    tab.title =
        trimmed.isNotEmpty ? trimmed : 'Logcat ${_layout.indexOf(tabId) + 1}';
    notifyListeners();
  }

  void setTabDeviceForTab(String tabId, String? serial) {
    final tab = _layout.byId(tabId);
    if (tab == null) return;
    final normalized = (serial == null || serial.isEmpty) ? null : serial;
    tab.deviceSerial = normalized;
    tab.clearedAfterSeq = null;
    tab.pausedBufferSnapshot = null;

    if (tab.id == activeTabId) {
      _deviceController.applyDevice(normalized);
    }
    final effective = _effectiveSerialFor(tab);
    if (effective != null) {
      sendCommand(DeviceCommand(effective));
    } else if (tab.id == activeTabId) {
      sendCommand(const DeviceCommand(null));
    }
    _syncPackageFilters();

    _syncTabLinesFromBuffer(tab);
    _recomputeTab(tab);
  }

  void setTabDevice(String? serial) => setTabDeviceForTab(activeTabId, serial);

  void selectDeviceTab(String serial) {
    final currentEffective = activeTabSerial;
    if (currentEffective == serial && activeTab.deviceSerial == serial) return;

    if (activeTab.deviceSerial == null && currentEffective != null) {
      activeTab.deviceSerial = currentEffective;
    }

    if (currentEffective == serial) {
      _deviceController.setActiveDevice(serial);
      notifyListeners();
      return;
    }

    final existingIdx = _layout.tabs.indexWhere(
      (t) => t.deviceSerial == serial,
    );
    if (existingIdx >= 0) {
      selectTab(_layout.tabs[existingIdx].id);
      return;
    }

    final isFreshSingleTab =
        _layout.tabs.length == 1 &&
        activeTab.deviceSerial == null &&
        activeTab.lines.isEmpty &&
        activeTab.search.isEmpty &&
        activeTab.pkgController.text.trim().isEmpty;
    if (isFreshSingleTab) {
      setTabDevice(serial);
    } else {
      addTab(deviceSerial: serial);
    }
  }

  void setViewMode(DeviceViewMode mode) {
    _deviceController.setViewMode(mode);
  }

  void toggleViewMode() {
    _deviceController.toggleViewMode();
  }

  void _trimVisibleToBufferStart(LogTabState tab) {
    if (tab.visible.isEmpty || tab.lines.isEmpty) return;
    final minSeq = tab.lines.first.seq;
    var trimCount = 0;
    while (trimCount < tab.visible.length &&
        tab.visible[trimCount].seq < minSeq) {
      trimCount++;
    }
    if (trimCount > 0) {
      tab.visible.removeRange(0, trimCount);
    }
  }

  late final RegexFilterWorker _regexWorker = RegexFilterWorker(
    onResults: _onRegexResults,
  );

  /// Completes once every line has been matched against the regex searches.
  @visibleForTesting
  Future<void> get regexIdle => _regexWorker.idle;

  void _onRegexResults() {
    final shownIds = {for (final t in _layout.shown) t.id};
    for (final tab in _layout.tabs) {
      if (!tab.cachedQuery.hasRegexTerm) continue;
      if (!shownIds.contains(tab.id)) {
        tab.needsRecompute = true;
        continue;
      }
      _recomputeTab(tab, notifyController: false);
      if (tab.autoScroll && !tab.paused) scrollToBottom(tab.id);
    }
    notifyListeners();
  }

  void _recomputeVisiblePanes() {
    for (final tab in _layout.shown) {
      _recomputeTab(tab, notifyController: false);
    }
    notifyListeners();
  }

  void _recomputeTab(LogTabState tab, {bool notifyController = true}) {
    LogFilter.compile(tab);
    final filter = LogFilter(
      tab,
      appPid: appPidForTab(tab),
      regex: _regexWorker,
    );
    tab.visible.clear();
    tab.hiddenNoiseCount = 0;
    for (final e in tab.lines) {
      switch (filter.evaluate(e)) {
        case LogVerdict.show:
          tab.visible.add(e);
        case LogVerdict.hideAsNoise:
          tab.hiddenNoiseCount++;
        case LogVerdict.hide:
          break;
      }
    }
    tab.needsRecompute = false;
    tab.regexTooSlow = _regexWorker.isTooSlow(
      tab.cachedSearch,
      tab.cachedQuery.useRegex,
    );
    tab.publishVisibleAndStats();
    if (notifyController) {
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------------------
  // Per-tab User Actions (with active-tab convenience delegates)
  // ---------------------------------------------------------------------------

  void setNoiseModeForTab(String tabId, NoiseFilterMode mode) {
    final tab = _layout.byId(tabId);
    if (tab == null || tab.noiseMode == mode) return;
    tab.noiseMode = mode;
    _recomputeTab(tab);
  }

  void setNoiseMode(NoiseFilterMode mode) =>
      setNoiseModeForTab(activeTabId, mode);

  void toggleReduceNoiseForTab(String tabId) {
    final tab = _layout.byId(tabId);
    if (tab == null) return;
    setNoiseModeForTab(
      tabId,
      tab.noiseMode == NoiseFilterMode.reduce
          ? NoiseFilterMode.showAll
          : NoiseFilterMode.reduce,
    );
  }

  void toggleReduceNoise() => toggleReduceNoiseForTab(activeTabId);

  void setSearchForTab(String tabId, String v, {bool immediate = true}) {
    final tab = _layout.byId(tabId);
    if (tab == null) return;
    tab.search = v;
    _searchDebounces.remove(tabId)?.cancel();
    if (immediate) {
      _recomputeTab(tab);
    } else {
      _searchDebounces[tabId] = Timer(const Duration(milliseconds: 150), () {
        if (!tab.isDisposed) {
          _recomputeTab(tab);
        }
      });
    }
  }

  void setSearch(String v, {bool immediate = true}) =>
      setSearchForTab(activeTabId, v, immediate: immediate);

  void setMinLevelForTab(String tabId, String v) {
    final tab = _layout.byId(tabId);
    if (tab == null) return;
    tab.minLevel = v;
    _recomputeTab(tab);
  }

  void setMinLevel(String v) => setMinLevelForTab(activeTabId, v);

  void toggleRegexForTab(String tabId) {
    final tab = _layout.byId(tabId);
    if (tab == null) return;
    tab.useRegex = !tab.useRegex;
    _recomputeTab(tab);
  }

  void toggleRegex() => toggleRegexForTab(activeTabId);

  void togglePausedForTab(String tabId) {
    final tab = _layout.byId(tabId);
    if (tab == null) return;
    tab.paused = !tab.paused;
    if (tab.paused) {
      tab.pausedBufferSnapshot = List<LogEntry>.of(tab.lines);
      notifyListeners();
    } else {
      tab.pausedBufferSnapshot = null;
      _syncTabLinesFromBuffer(tab);
      _recomputeTab(tab);
    }
  }

  void togglePaused() => togglePausedForTab(activeTabId);

  void toggleWrapForTab(String tabId) {
    final tab = _layout.byId(tabId);
    if (tab == null) return;
    tab.wrap = !tab.wrap;
    notifyListeners();
  }

  void toggleWrap() => toggleWrapForTab(activeTabId);

  void applyPackageForTab(String tabId) {
    final tab = _layout.byId(tabId);
    if (tab == null) return;
    final pkg = tab.pkgController.text.trim();
    tab.packageFilter = pkg;
    _syncPackageFilters();
    _recomputeTab(tab);
  }

  void applyPackage() => applyPackageForTab(activeTabId);

  void setFilterPackageForTab(String tabId, String pkg) {
    final tab = _layout.byId(tabId);
    if (tab == null) return;
    tab.packageFilter = pkg;
    applyPackageForTab(tabId);
  }

  void setFilterPackage(String pkg) => setFilterPackageForTab(activeTabId, pkg);

  void setFilterTagForTab(String tabId, String tag) {
    final tab = _layout.byId(tabId);
    if (tab == null) return;
    tab.search = tag;
    _recomputeTab(tab);
  }

  void setFilterTag(String tag) => setFilterTagForTab(activeTabId, tag);

  /// Clears logs for [tabId] by default. Pass [clearDeviceBuffer] as `true`
  /// to run `adb logcat -c` on the bridge for that tab's device.
  void clearLogsForTab(String tabId, {bool clearDeviceBuffer = false}) {
    final tab = _layout.byId(tabId);
    if (tab == null) return;
    if (clearDeviceBuffer) {
      sendCommand(ClearCommand(serial: _effectiveSerialFor(tab)));
      return;
    }
    if (tab.lines.isNotEmpty) {
      tab.clearedAfterSeq = tab.lines.last.seq;
    }
    if (tab.paused) {
      tab.pausedBufferSnapshot = [];
      tab.lines.clear();
    }
    _recomputeTab(tab);
  }

  void clearLogs({bool clearDeviceBuffer = false}) =>
      clearLogsForTab(activeTabId, clearDeviceBuffer: clearDeviceBuffer);

  void restartAdbForTab(String tabId) {
    final tab = _layout.byId(tabId);
    if (tab == null) return;
    sendCommand(RestartCommand(serial: _effectiveSerialFor(tab)));
  }

  void restartAdb() => restartAdbForTab(activeTabId);

  void applyDevice(String? serial) => setTabDeviceForTab(activeTabId, serial);

  void updateColumns(LogColumnConfig next) {
    _columns = next;
    saveColumnConfig(next);
    notifyListeners();
  }

  Future<void> savePresetForTab(String tabId, String name) {
    final tab = _layout.byId(tabId) ?? activeTab;
    return _presetStore.save(
      FilterPreset(
        name: name,
        package: tab.pkgController.text.trim(),
        search: tab.searchController.text,
        minLevel: tab.minLevel,
        useRegex: tab.useRegex,
      ),
    );
  }

  Future<void> savePreset(String name) => savePresetForTab(activeTabId, name);

  Future<void> deletePreset(FilterPreset preset) => _presetStore.delete(preset);

  void applyPresetForTab(String tabId, FilterPreset preset) {
    final tab = _layout.byId(tabId);
    if (tab == null) return;
    tab.packageFilter = preset.package;
    tab.search = preset.search;
    tab.minLevel = preset.minLevel;
    tab.useRegex = preset.useRegex;
    applyPackageForTab(tabId);
  }

  void applyPreset(FilterPreset preset) =>
      applyPresetForTab(activeTabId, preset);

  LogFormatter _formatterFor(LogTabState tab) => LogFormatter(
    columns: _columns,
    package: tab.pkgController.text.trim(),
    appPid: appPidForTab(tab),
  );

  /// The visible entries of a tab as text, one line each.
  String formatLogsForTab(String tabId) {
    final tab = _layout.byId(tabId) ?? activeTab;
    return _formatterFor(tab).formatAll(tab.visible);
  }

  /// Writes the visible entries of a tab to a file and returns its path.
  Future<String> exportLogsForTab(String tabId) {
    final stamp = DateTime.now().toIso8601String().replaceAll(
      RegExp(r'[:.]'),
      '-',
    );
    return exportLog(formatLogsForTab(tabId), 'logcat_$stamp.log');
  }

  Future<String> exportLogs() => exportLogsForTab(activeTabId);

  void copyLogEntry(LogEntry e, {LogTabState? tab}) {
    Clipboard.setData(
      ClipboardData(text: _formatterFor(tab ?? activeTab).format(e)),
    );
  }

  @override
  void dispose() {
    _regexWorker.dispose();
    _deviceController.removeListener(_onDeviceChanged);
    try {
      WidgetsBinding.instance.removeObserver(this);
    } catch (_) {}
    _isDisposed = true;
    _connection.removeListener(notifyListeners);
    _messages.cancel();
    _connection.dispose();
    _presetStore.dispose();
    for (final timer in _searchDebounces.values) {
      timer.cancel();
    }
    _searchDebounces.clear();
    for (final tab in _layout.tabs) {
      final listener = _scrollListeners.remove(tab.id);
      if (listener != null && !tab.isDisposed) {
        tab.scrollController.removeListener(listener);
      }
      tab.dispose();
    }
    _emptyVisibleNotifier.dispose();
    _emptyStatsNotifier.dispose();
    _dummyScrollController.dispose();
    splitRatioNotifier.dispose();
    super.dispose();
  }
}
