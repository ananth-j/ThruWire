import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../bridge/bridge_manager.dart' show activeBridgePort;
import 'services/capture_client.dart';
import 'services/native_mirror_session.dart';

/// Starts and manages the native scrcpy client used for live screen mirroring.
class MirrorController {
  MirrorController({
    CaptureClient? client,
    String? bridgeHost,
    int? bridgePort,
    bool? useNativeRenderer,
  }) : _client = client ?? CaptureClient(),
       _nativeUnavailable = !(useNativeRenderer ?? defaultUseNativeRenderer),
       _bridgeHost =
           bridgeHost ?? (Uri.base.host.isEmpty ? '127.0.0.1' : Uri.base.host),
       _bridgePort = bridgePort;

  static const _embedChannel = MethodChannel('ThruWire/scrcpy_embed');

  final CaptureClient _client;
  final String _bridgeHost;
  final int? _bridgePort;

  /// Explicit port if one was given, else wherever the bridge actually is.
  int get _port => _bridgePort ?? activeBridgePort;

  final ValueNotifier<bool> isOpen = ValueNotifier<bool>(false);
  final ValueNotifier<bool> isPaused = ValueNotifier<bool>(false);
  final ValueNotifier<bool> isScrcpyRunning = ValueNotifier<bool>(false);
  final ValueNotifier<bool> isScrcpyEmbedded = ValueNotifier<bool>(false);
  final ValueNotifier<String?> errorMessage = ValueNotifier<String?>(null);
  final ValueNotifier<String?> lastScrcpyStatus = ValueNotifier<String?>(null);

  /// In-app mirror session (macOS). When non-null the stream is rendered in a
  /// Flutter texture instead of an external scrcpy window.
  final ValueNotifier<NativeMirrorSession?> nativeSession =
      ValueNotifier<NativeMirrorSession?>(null);
  final bool _nativeUnavailable;

  /// Whether new controllers render in-app by default. Tests that exercise the
  /// bridge/external-window path turn this off.
  @visibleForTesting
  static bool defaultUseNativeRenderer = NativeMirrorSession.isSupported;

  String? activeSerial;
  bool _isDisposed = false;
  int _openCycle = 0;

  void toggleOpen({String? serial}) => setOpen(!isOpen.value, serial: serial);

  void setOpen(bool open, {String? serial}) {
    if (_isDisposed) return;
    _openCycle++;
    isOpen.value = open;
    if (serial != null) activeSerial = serial;

    if (open) {
      if (!isPaused.value && !isScrcpyRunning.value) {
        unawaited(launchScrcpyWithStatus(serial: activeSerial));
      }
      return;
    }

    unawaited(_stopScrcpySession());
    isScrcpyEmbedded.value = false;
    isScrcpyRunning.value = false;
  }

  /// Stops mirroring while the host app is backgrounded. The scrcpy window is
  /// owned by the host window, so minimizing the app hides it with the app.
  void onPause() => isPaused.value = true;

  void onResume() {
    isPaused.value = false;
    if (isOpen.value && !isScrcpyRunning.value) {
      unawaited(launchScrcpyWithStatus(serial: activeSerial));
    }
  }

  Future<String> launchScrcpyWithStatus({String? serial}) async {
    final targetSerial = serial ?? activeSerial;
    if (targetSerial == null || targetSerial.isEmpty) {
      lastScrcpyStatus.value = 'error';
      errorMessage.value = 'No active device selected';
      return 'error';
    }

    activeSerial = targetSerial;
    final launchCycle = _openCycle;
    final uri = Uri(
      scheme: 'http',
      host: _bridgeHost,
      port: _port,
      path: '/api/scrcpy/launch',
      queryParameters: {'serial': targetSerial},
    );

    if (!_nativeUnavailable) return _launchNative(targetSerial, launchCycle);

    final res = await _client.postJson(uri);
    final status = res?['status']?.toString() ?? 'error';
    if (_isDisposed || launchCycle != _openCycle) {
      if (status == 'launched') await _requestStopScrcpy(targetSerial);
      return status;
    }
    lastScrcpyStatus.value = status;

    if (status == 'launched') {
      errorMessage.value = null;
      isScrcpyRunning.value = true;
      isScrcpyEmbedded.value = defaultTargetPlatform == TargetPlatform.windows;
    } else {
      isScrcpyRunning.value = false;
      isScrcpyEmbedded.value = false;
      errorMessage.value =
          res?['message']?.toString() ?? 'Unable to launch scrcpy';
    }
    return status;
  }

  /// Starts the in-app renderer (macOS). There is deliberately no fallback to
  /// an external scrcpy window: failures are reported so the user can retry.
  Future<String> _launchNative(String serial, int launchCycle) async {
    if (_native != null) return 'launched';

    final session = NativeMirrorSession(serial: serial);
    String? failure;
    var notInstalled = false;
    try {
      await session.start();
    } on NativeMirrorException catch (e) {
      failure = e.message;
      notInstalled = e.notInstalled;
    } on MissingPluginException {
      failure = 'The in-app screen renderer is missing from this build.';
    }

    if (failure != null) {
      final status = notInstalled ? 'not_installed' : 'error';
      if (!_isDisposed && launchCycle == _openCycle) {
        lastScrcpyStatus.value = status;
        isScrcpyRunning.value = false;
        errorMessage.value = failure;
      }
      return status;
    }

    if (_isDisposed || launchCycle != _openCycle) {
      await session.stop();
      return 'launched';
    }

    session.onEnded = (reason) {
      if (_native != session) return;
      _native = null;
      nativeSession.value = null;
      isScrcpyRunning.value = false;
      lastScrcpyStatus.value = 'error';
      errorMessage.value = reason;
      unawaited(session.stop());
    };
    _native = session;
    nativeSession.value = session;
    lastScrcpyStatus.value = 'launched';
    errorMessage.value = null;
    isScrcpyRunning.value = true;
    isScrcpyEmbedded.value = false;
    return 'launched';
  }

  NativeMirrorSession? _native;

  /// Sends a touch to the in-app mirror (no-op when not mirroring in-app).
  void sendTouch(int action, Offset position, Size canvas) =>
      _native?.sendTouch(action, position, canvas);

  void sendScroll(
    Offset position,
    Size canvas, {
    double dx = 0,
    double dy = 0,
  }) => _native?.sendScroll(position, canvas, dx: dx, dy: dy);

  void sendKey(int keycode) => _native?.sendKey(keycode);

  Future<bool> launchScrcpy({String? serial}) async =>
      await launchScrcpyWithStatus(serial: serial) == 'launched';

  Future<void> _detachEmbeddedWindow() async {
    try {
      await _embedChannel.invokeMethod<void>('detach', {
        'title': 'ThruWire mirror - $activeSerial',
      });
    } on MissingPluginException {
      // Only the Windows desktop runner embeds the native scrcpy window.
    } on PlatformException {
      // The scrcpy process may already have closed its window.
    }
  }

  Future<void> _stopScrcpySession() async {
    final native = _native;
    if (native != null) {
      _native = null;
      nativeSession.value = null;
      await native.stop();
      return;
    }
    if (isScrcpyEmbedded.value) await _detachEmbeddedWindow();
    final serial = activeSerial;
    if (serial == null) return;
    await _requestStopScrcpy(serial);
  }

  Future<void> _requestStopScrcpy(String serial) async {
    final uri = Uri(
      scheme: 'http',
      host: _bridgeHost,
      port: _port,
      path: '/api/scrcpy/stop',
      queryParameters: {'serial': serial},
    );
    await _client.postJson(uri);
  }

  Future<Map<String, dynamic>?> checkScrcpyStatus() async {
    final uri = Uri(
      scheme: 'http',
      host: _bridgeHost,
      port: _port,
      path: '/api/scrcpy/status',
    );
    return _client.getJson(uri);
  }

  Future<Map<String, dynamic>?> installScrcpy() async {
    final uri = Uri(
      scheme: 'http',
      host: _bridgeHost,
      port: _port,
      path: '/api/scrcpy/install',
    );
    return _client.postJson(uri);
  }

  void dispose() {
    _isDisposed = true;
    final native = _native;
    _native = null;
    if (native != null) {
      native.onEnded = null;
      unawaited(native.stop());
    } else if (isScrcpyRunning.value) {
      unawaited(_stopScrcpySession());
    }
    isOpen.dispose();
    isPaused.dispose();
    isScrcpyRunning.dispose();
    isScrcpyEmbedded.dispose();
    nativeSession.dispose();
    errorMessage.dispose();
    lastScrcpyStatus.dispose();
  }
}
