import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../../protocol/commands.dart';
import '../../protocol/messages.dart';
import '../../protocol/models/adb_status.dart';
import '../../protocol/models/recording_info.dart';
import 'device_session.dart';
import 'runners/adb_installer.dart';
import 'runners/adb_locator.dart';
import 'runners/adb_tracker.dart';
import 'runners/process_runner.dart';
import 'runners/scrcpy_resolver.dart';
import 'runners/tool_download.dart';

/// Version reported in the WebSocket handshake and by `GET /api/health`.
const String kServerVersion = '1.0.0';

/// Identifies a ThruWire bridge in `GET /api/health`, so clients can tell it
/// apart from any other program that happens to hold the same port.
const String kBridgeAppId = 'thruwire-bridge';

/// Largest `POST /api/input` body. A real command is far smaller.
const int kMaxInputBodyBytes = 64 * 1024;

const Duration kFlushInterval = Duration(milliseconds: 100);
const Duration kPidPollInterval = Duration(seconds: 2);

/// How often to look for adb while there is none, so that one the user
/// installs by hand is picked up too.
const Duration kAdbSearchInterval = Duration(seconds: 5);

/// Generates a cryptographically secure random token.
String generateAuthToken([int length = 32]) {
  final rand = Random.secure();
  final bytes = List<int>.generate(length, (_) => rand.nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// Standalone Dart Bridge server managing ADB communication, per-device sessions,
/// and WebSocket/HTTP multiplexing.
class LogcatBridgeServer {
  /// Uses the adb at [adbPath] if given. Otherwise [locateAdb] looks for one,
  /// and when there is none clients can have [adbInstaller] download it.
  LogcatBridgeServer({
    this.port = 8080,
    this.webRoot,
    String? adbPath,
    String? Function() locateAdb = findInstalledAdb,
    AdbInstaller? adbInstaller,
    this.adbSearchInterval = kAdbSearchInterval,
    this.processRunner = const RealProcessRunner(),
    this.onLog,
    String? authToken,
    bool requireAuth = false,
  }) : _locateAdb = locateAdb,
       _adbInstaller = adbInstaller ?? AdbInstaller(),
       _adbPath = adbPath ?? locateAdb(),
       authToken =
           (requireAuth && (authToken == null || authToken.isEmpty))
               ? generateAuthToken()
               : authToken;

  final int port;
  final String? webRoot;
  final ProcessRunner processRunner;
  final Duration adbSearchInterval;
  final void Function(String text)? onLog;
  final String? authToken;

  final String? Function() _locateAdb;
  final AdbInstaller _adbInstaller;

  /// Null while this computer has no adb.
  String? _adbPath;
  String get adbPath => _adbPath ?? 'adb';

  AdbStatus _adbStatus = AdbStatus.ready;
  AdbStatus get adbStatus => _adbStatus;
  Future<String>? _adbInstall;
  Timer? _adbSearchTimer;

  HttpServer? _server;
  AdbTracker? _tracker;

  final Map<String, DeviceSession> _sessions = {};
  final Set<WebSocket> _clients = {};

  String? _selectedDevice;
  String _statusText = 'starting';
  bool _isDisposed = false;

  Timer? _flushTimer;
  Timer? _pidTimer;

  Map<String, DeviceSession> get sessions => Map.unmodifiable(_sessions);
  String? get activeSerial => _activeSerial();

  /// The port actually bound. Differs from [port] only when [port] is 0
  /// (let the OS pick a free one). Falls back to [port] before [start].
  int get boundPort => _server?.port ?? port;
  List<AdbDeviceEntry> get devices => _tracker?.devices ?? const [];

  /// Attempts to bind to loopback (127.0.0.1) and start the bridge server.
  Future<bool> start() async {
    _isDisposed = false;
    try {
      // Phase 1.5.5: Explicitly bind to 127.0.0.1 (loopback only) for security
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    } on SocketException catch (_) {
      return false;
    } catch (_) {
      return false;
    }

    _log('logcat bridge listening on http://127.0.0.1:$port');
    if (authToken != null && authToken!.isNotEmpty) {
      _log('Session auth token: $authToken');
    }
    if (webRoot != null) _log('serving web build from $webRoot');
    if (_adbPath != null) {
      await _startTracker();
    } else {
      _waitForAdb();
    }

    // Start periodic background tasks
    _flushTimer = Timer.periodic(kFlushInterval, (_) => _flushAllSessions());
    _pidTimer = Timer.periodic(kPidPollInterval, (_) => _resolveActivePids());

    _listenServer(_server!);
    return true;
  }

  // ---------------------------------------------------------------- adb

  /// Start push-based device tracker (Phase 1.5.4)
  Future<void> _startTracker() {
    _log('adb: $adbPath');
    final tracker =
        _tracker = AdbTracker(
          adbPath: adbPath,
          processRunner: processRunner,
          onDevicesChanged: _onDevicesChanged,
          onError: (err) => _log('[tracker] $err'),
        );
    return tracker.start();
  }

  void _waitForAdb() {
    _log('adb: not installed');
    _statusText = 'adb not installed';
    _adbStatus = _missingAdb();
    _adbSearchTimer = Timer.periodic(adbSearchInterval, (_) {
      if (_adbInstall != null) return;
      final found = _locateAdb();
      if (found != null) _useAdb(found);
    });
  }

  AdbStatus _missingAdb([String? error]) {
    final package = _adbInstaller.package;
    return AdbStatus(
      AdbState.missing,
      canInstall: package != null,
      downloadSize: package?.size,
      message: error ?? (package == null ? _adbInstaller.manualHint : null),
    );
  }

  /// Switches to an adb that turned up after the start.
  void _useAdb(String path) {
    if (_isDisposed || _adbPath != null) return;
    _adbSearchTimer?.cancel();
    _adbPath = path;
    _adbStatus = AdbStatus.ready;
    _statusText = 'starting';
    _broadcastStatus();
    // Not awaited: the first call starts the adb daemon, which takes seconds.
    unawaited(_startTracker());
  }

  /// Downloads adb and switches to it. Concurrent calls share one download.
  Future<String> _installAdb() =>
      _adbInstall ??= _runAdbInstall().whenComplete(() => _adbInstall = null);

  Future<String> _runAdbInstall() async {
    void report(double? progress) {
      if (_isDisposed) return;
      _adbStatus = AdbStatus(
        AdbState.installing,
        canInstall: true,
        downloadSize: _adbInstaller.package?.size,
        progress: progress,
      );
      _broadcastStatus();
    }

    var lastPercent = -1;
    try {
      final path = await _adbInstaller.install(
        onProgress: (phase, progress) {
          // Chunks are small; one message per percent is plenty.
          final percent = progress == null ? -1 : (progress * 100).floor();
          if (progress != null && percent == lastPercent) return;
          lastPercent = percent;
          report(progress == null ? null : percent / 100);
        },
      );
      _log('adb installed: $path');
      _useAdb(path);
      return path;
    } on ToolInstallException catch (e) {
      _log('adb installation failed: $e');
      if (!_isDisposed) {
        _adbStatus = _missingAdb(e.message);
        _broadcastStatus();
      }
      rethrow;
    }
  }

  Future<void> _handleAdbStatus(HttpRequest req) => _respondJson(req, {
    ..._adbStatus.toJson(),
    if (_adbPath != null) 'path': _adbPath,
  });

  /// Google only allows the use of adb to people who accept its terms, so the
  /// client has to say that the user did.
  Future<void> _handleAdbInstall(HttpRequest req) async {
    final existing = _adbPath;
    if (existing != null) {
      return _respondJson(req, {'status': 'ok', 'path': existing});
    }
    if (req.uri.queryParameters['acceptLicense'] != 'true') {
      return _respondJson(req, {
        'status': 'error',
        'message':
            'The user must accept the Android SDK License Agreement '
            '($kAndroidSdkTermsUrl). Pass acceptLicense=true once they did.',
      }, status: HttpStatus.badRequest);
    }
    final String path;
    try {
      path = await _installAdb();
    } on ToolInstallException catch (e) {
      return _respondJson(req, {
        'status': 'error',
        'message': e.message,
      }, status: HttpStatus.internalServerError);
    }
    return _respondJson(req, {'status': 'ok', 'path': path});
  }

  // ---------------------------------------------------------------- Requests

  static bool _isLoopbackName(String host) =>
      const {'localhost', '127.0.0.1', '::1'}.contains(host.toLowerCase());

  /// Validates the Origin header to prevent Cross-Site WebSocket Hijacking (CSWSH)
  /// and cross-origin attacks from malicious browser websites.
  ///
  /// Browsers also omit Origin on simple GETs (an `<img>` tag, for example), so
  /// this check alone does not protect anything reachable by GET. That is why
  /// every endpoint with a side effect is POST-only: see [_routes].
  bool _isValidOrigin(HttpRequest req) {
    final origin = req.headers.value('origin');
    // Non-browser clients (native desktop Flutter, curl, adb) omit the Origin header
    if (origin == null || origin.isEmpty) return true;
    return _isLoopbackName(Uri.tryParse(origin)?.host ?? '');
  }

  /// Rejects requests addressed to any name other than loopback.
  ///
  /// With DNS rebinding a website points its own domain at 127.0.0.1, which
  /// makes its requests same-origin (no Origin header on GET, readable
  /// responses). The Host header still carries the site's own name.
  bool _isValidHost(HttpRequest req) {
    final host = req.headers.value('host');
    if (host == null || host.isEmpty) return true; // HTTP/1.0, not a browser
    return _isLoopbackName(Uri.tryParse('http://$host')?.host ?? '');
  }

  /// Checks authentication token when token authentication is enabled.
  bool _isAuthorized(HttpRequest req) {
    final token = authToken;
    if (token == null || token.isEmpty) return true;

    final queryToken = req.uri.queryParameters['token'];
    if (queryToken != null && queryToken == token) return true;

    final headerToken = req.headers.value('x-auth-token');
    if (headerToken != null && headerToken == token) return true;

    final authHeader = req.headers.value('authorization');
    if (authHeader != null && authHeader.startsWith('Bearer ')) {
      final bearerToken = authHeader.substring(7).trim();
      if (bearerToken == token) return true;
    }

    return false;
  }

  /// Every API endpoint with the one method it accepts.
  ///
  /// Anything that changes state or acts on a device must be POST. Browsers
  /// always send an Origin header with a cross-site POST, which
  /// [_isValidOrigin] rejects; a cross-site GET can arrive without one.
  late final Map<String, (String, Future<void> Function(HttpRequest))> _routes =
      {
        '/api/health': ('GET', _handleHealth),
        '/api/adb/status': ('GET', _handleAdbStatus),
        '/api/adb/install': ('POST', _handleAdbInstall),
        '/api/screenshot': ('GET', _handleScreenshot),
        '/api/record/start': ('POST', _handleRecordStart),
        '/api/record/stop': ('POST', _handleRecordStop),
        '/api/scrcpy/status': ('GET', _handleScrcpyStatus),
        '/api/scrcpy/launch': ('POST', _handleScrcpyLaunch),
        '/api/scrcpy/stop': ('POST', _handleScrcpyStop),
        '/api/scrcpy/install': ('POST', _handleScrcpyInstall),
        '/api/input': ('POST', _handleInput),
      };

  /// Serves each request on its own: a slow one (a recording being pulled, a
  /// scrcpy download) must not delay the others, and one that throws must not
  /// stop the server.
  void _listenServer(HttpServer server) {
    server.listen(
      (req) => unawaited(_handleRequestSafely(req)),
      onError: (Object e) => _log('[bridge] connection error: $e'),
    );
  }

  Future<void> _handleRequestSafely(HttpRequest req) async {
    try {
      await _handleRequest(req);
    } catch (e) {
      _log('[bridge] ${req.method} ${req.uri.path} failed: $e');
      try {
        await _respondText(
          req,
          HttpStatus.internalServerError,
          'Internal bridge error',
        );
      } catch (_) {
        // The response had already started, or the client is gone.
      }
    }
  }

  Future<void> _handleRequest(HttpRequest req) async {
    if (_isDisposed) {
      return _respondText(
        req,
        HttpStatus.serviceUnavailable,
        'Bridge is stopping',
      );
    }

    if (!_isValidHost(req)) {
      return _respondText(req, HttpStatus.forbidden, 'Forbidden: Invalid Host');
    }

    // Origin check to prevent Cross-Site WebSocket Hijacking (CSWSH)
    if (!_isValidOrigin(req)) {
      return _respondText(
        req,
        HttpStatus.forbidden,
        'Forbidden: Invalid Origin',
      );
    }

    // Percent-encoding is decoded on first access and throws when it is not
    // valid UTF-8. Do that here so handlers can read parameters freely.
    try {
      req.uri.queryParameters;
    } catch (_) {
      return _respondText(req, HttpStatus.badRequest, 'Malformed query string');
    }

    final path = req.uri.path;

    // Static asset requests when serving a web bundle
    final isStaticAsset =
        webRoot != null &&
        (path == '/' ||
            path == '/index.html' ||
            path.startsWith('/assets/') ||
            path.endsWith('.js') ||
            path.endsWith('.css') ||
            path.endsWith('.wasm') ||
            path.endsWith('.png') ||
            path.endsWith('.svg') ||
            path.endsWith('.json'));

    // Token authentication check
    if (!isStaticAsset && !_isAuthorized(req)) {
      return _respondText(
        req,
        HttpStatus.unauthorized,
        'Unauthorized: Missing or invalid authentication token',
      );
    }

    if (path == '/ws' && WebSocketTransformer.isUpgradeRequest(req)) {
      _onClient(await WebSocketTransformer.upgrade(req));
      return;
    }

    final route = _routes[path];
    if (route != null) {
      final (method, handler) = route;
      if (req.method != method) {
        req.response.headers.set(HttpHeaders.allowHeader, method);
        return _respondText(
          req,
          HttpStatus.methodNotAllowed,
          '$path only accepts $method',
        );
      }
      return handler(req);
    }

    if (webRoot != null) return _serveStatic(req, webRoot!);

    return _respondText(
      req,
      HttpStatus.notFound,
      'logcat bridge. connect a websocket to /ws',
    );
  }

  Future<void> _respondText(HttpRequest req, int status, String body) async {
    req.response
      ..statusCode = status
      ..headers.contentType = ContentType.text
      ..write(body);
    await req.response.close();
  }

  Future<void> _respondJson(
    HttpRequest req,
    Map<String, dynamic> body, {
    int status = HttpStatus.ok,
  }) async {
    req.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    await req.response.close();
  }

  Future<void> stop() async {
    _isDisposed = true;
    _adbSearchTimer?.cancel();
    _flushTimer?.cancel();
    _pidTimer?.cancel();

    await _tracker?.stop();
    _tracker = null;

    for (final session in _sessions.values.toList()) {
      try {
        await session.dispose();
      } catch (_) {}
    }
    _sessions.clear();

    for (final c in _clients.toList()) {
      try {
        await c.close();
      } catch (_) {}
    }
    _clients.clear();

    await _server?.close(force: true);
    _server = null;
    _log('logcat bridge stopped');
  }

  void _log(String text) {
    onLog?.call(text);
  }

  // ---------------------------------------------------------------- Device management

  DeviceSession _getOrCreateSession(String serial) {
    if (!DeviceSession.isValidSerial(serial)) {
      throw ArgumentError('Invalid device serial format: $serial');
    }
    return _sessions.putIfAbsent(serial, () {
      final session = DeviceSession(
        serial: serial,
        adbPath: adbPath,
        processRunner: processRunner,
        onStatusChange: (status) {
          if (serial == _activeSerial()) {
            _statusText = status;
            _broadcastStatus();
          }
        },
        onSystemMessage: (msg) => _log(msg),
        onRecordingStateChange: _broadcastStatus,
      );
      // Clean up any lingering screenrecord orphans on initialization
      unawaited(session.killOrphans());
      return session;
    });
  }

  void _onDevicesChanged(List<AdbDeviceEntry> currentDevices) async {
    if (_isDisposed) return;

    final currentSerials = currentDevices.map((d) => d.serial).toSet();

    // Clean up disconnected sessions
    final disconnectedSerials =
        _sessions.keys.where((s) => !currentSerials.contains(s)).toList();
    for (final s in disconnectedSerials) {
      final session = _sessions.remove(s);
      if (session != null) {
        _log('[bridge] Device disconnected: $s. Disposing session.');
        await session.dispose();
      }
    }

    final serial = _activeSerial();
    if (serial != null) {
      final session = _getOrCreateSession(serial);
      _statusText = session.status;
      if (session.status != 'connected') {
        unawaited(session.startLogcat());
      }
    } else {
      if (currentDevices.isEmpty) {
        _statusText = 'no device';
      } else if (currentDevices.every((d) => d.lacksUsbPermission)) {
        _statusText = 'no USB permission';
      } else {
        _statusText = 'unauthorized';
      }
    }

    _broadcastStatus();
  }

  String? _activeSerial() {
    final devList = devices;
    final authorized = devList.where((d) => d.isAuthorized).toList();
    if (_selectedDevice != null &&
        authorized.any((d) => d.serial == _selectedDevice)) {
      return _selectedDevice;
    }
    return authorized.isEmpty ? null : authorized.first.serial;
  }

  /// The tracker's entry for [serial], or null if adb does not list it.
  AdbDeviceEntry? _listedDevice(String serial) {
    for (final d in devices) {
      if (d.serial == serial) return d;
    }
    return null;
  }

  /// True only for a device adb currently lists in the `device` (authorized)
  /// state. This is the serial whitelist: a well-formed serial is not enough,
  /// because anything that passes the regex could otherwise spawn a session
  /// (and `adb` processes) for a device that does not exist.
  bool _isKnownDevice(String serial) =>
      _listedDevice(serial)?.isAuthorized ?? false;

  /// Resolves the target serial of an HTTP request (explicit value, `serial`
  /// query parameter, then the active device).
  ///
  /// On any problem the error response is written and closed here and null is
  /// returned, so callers just `if (serial == null) return;`:
  ///  * 400: missing serial or malformed serial (flag/shell injection guard)
  ///  * 404: well-formed but not a device adb knows about
  ///  * 409: known, but unauthorized/offline and so unusable
  ///
  /// Endpoints that only wind down an existing session (stop recording, stop
  /// scrcpy) pass `requireKnownDevice: false`: they must still work right
  /// after a device is unplugged, and they cannot create sessions anyway.
  Future<String?> _resolveSerial(
    HttpRequest req, {
    String? explicitSerial,
    bool requireKnownDevice = true,
  }) async {
    final serial =
        explicitSerial ?? req.uri.queryParameters['serial'] ?? _activeSerial();

    int? failure;
    String message = '';
    if (serial == null) {
      failure = HttpStatus.badRequest;
      message = 'No active device serial provided';
    } else if (!DeviceSession.isValidSerial(serial)) {
      failure = HttpStatus.badRequest;
      message = 'Invalid device serial format';
    } else if (requireKnownDevice) {
      final listed = _listedDevice(serial);
      if (listed == null) {
        failure = HttpStatus.notFound;
        message = 'Unknown device: $serial';
      } else if (!listed.isAuthorized) {
        failure = HttpStatus.conflict;
        message = 'Device $serial is not ready (state: ${listed.state})';
      }
    }

    if (failure == null) return serial;

    req.response
      ..statusCode = failure
      ..headers.contentType = ContentType.text
      ..write(message);
    await req.response.close();
    return null;
  }

  Future<void> _resolveActivePids() async {
    var changed = false;
    // Copied: devices can be plugged in or out while resolvePid() waits on
    // adb, and changing the map mid-iteration throws.
    for (final session in _sessions.values.toList()) {
      if (session.status == 'connected' && await session.resolvePid()) {
        changed = true;
      }
    }
    if (changed) _broadcastStatus();
  }

  void _flushAllSessions() {
    // Runs with no client connected too: flushing is what moves pending lines
    // into the bounded history, so skipping it lets them pile up forever.
    for (final entry in _sessions.entries) {
      final serial = entry.key;
      final session = entry.value;
      final batch = session.flushPending();
      if (batch.isNotEmpty && _clients.isNotEmpty) {
        _broadcast(LogBatchMessage(batch, serial: serial));
      }
    }
  }

  // ---------------------------------------------------------------- WebSocket clients

  void _onClient(WebSocket socket) {
    if (_isDisposed) {
      unawaited(socket.close());
      return;
    }
    _clients.add(socket);

    void send(BridgeMessage msg) => socket.add(jsonEncode(msg.toJson()));

    // Send handshake and current status
    send(
      const HandshakeMessage(
        protocolVersion: kProtocolVersion,
        serverVersion: kServerVersion,
      ),
    );

    final serial = _activeSerial();
    if (serial != null) {
      send(HistoryMessage(_getOrCreateSession(serial).history, serial: serial));
    }

    send(_statusMessage());

    socket.listen(
      (dynamic data) => unawaited(_onCommandSafely(socket, data)),
      onDone: () => _dropClient(socket),
      onError: (_) => _dropClient(socket),
      cancelOnError: true,
    );
  }

  void _dropClient(WebSocket socket) {
    _clients.remove(socket);
    for (final session in _sessions.values) {
      session.watchPackages(socket, const []);
    }
  }

  /// An uncaught error here would be fatal to the whole bridge isolate, so a
  /// malformed command (say, a numeric `serial`) is logged and dropped.
  Future<void> _onCommandSafely(WebSocket client, dynamic data) async {
    try {
      await _onCommand(client, data);
    } catch (e) {
      _log('[bridge] command failed: $e');
    }
  }

  Future<void> _onCommand(WebSocket client, dynamic data) async {
    final cmd = BridgeCommand.fromJson(
      jsonDecode(data as String) as Map<String, dynamic>,
    );
    if (cmd == null) return;

    final requested = cmd is DeviceCommand ? cmd.targetSerial : cmd.serial;
    if (requested != null && !DeviceSession.isValidSerial(requested)) {
      _log('[bridge] Command rejected: invalid serial format "$requested"');
      return;
    }

    switch (cmd) {
      case HelloCommand(:final protocolVersion):
        if (protocolVersion != kProtocolVersion) {
          _log(
            '[bridge] Client version mismatch: client=$protocolVersion, server=$kProtocolVersion',
          );
        }
        _broadcastStatus();
        return;

      case DeviceCommand(:final targetSerial):
        _selectedDevice = targetSerial;
        final active = _activeSerial();
        if (active != null) {
          final session = _getOrCreateSession(active);
          if (session.status != 'connected') await session.startLogcat();
          _broadcast(HistoryMessage(session.history, serial: active));
        }
        _broadcastStatus();
        return;

      // Everything else acts on one device.
      case FilterCommand():
      case ClearCommand():
      case RestartCommand():
      case ScrcpyCommand():
      case InputCommand():
        break;
    }

    final serial = requested ?? _activeSerial();
    if (serial == null) {
      if (cmd is ClearCommand) _broadcast(const ClearMessage());
      if (cmd is FilterCommand) _broadcastStatus();
      return;
    }
    // Without this check a session would be created (and adb spawned) for
    // whatever serial the client names.
    if (!_isKnownDevice(serial)) {
      _log(
        '[bridge] ${cmd.runtimeType} rejected: "$serial" is not a connected, '
        'authorized device',
      );
      return;
    }
    final session = _getOrCreateSession(serial);

    switch (cmd) {
      case FilterCommand(:final package, :final packages):
        if (packages != null) {
          session.watchPackages(client, packages);
        } else {
          session.setPackageFilter(package, owner: client);
        }
        await session.resolvePid();
        _broadcastStatus();

      case ClearCommand():
        await session.clear();
        _broadcast(ClearMessage(serial: serial));

      case RestartCommand():
        await session.startLogcat();

      case ScrcpyCommand():
        await session.launchScrcpy();

      case InputCommand():
        if (cmd.isComplete && !await session.sendInput(cmd)) {
          _log('[bridge] input "${cmd.action}" failed on $serial');
        }

      case HelloCommand():
      case DeviceCommand():
        break; // handled above
    }
  }

  StatusMessage _statusMessage() {
    final active = _activeSerial();
    final activeSession = active != null ? _sessions[active] : null;

    return StatusMessage(
      status: activeSession?.status ?? _statusText,
      package: activeSession?.packageFilter,
      pid: activeSession?.appPid,
      packagePids: {
        for (final session in _sessions.values)
          if (session.packagePids.isNotEmpty)
            session.serial: session.packagePids,
      },
      devices: [for (final d in devices) d.toDeviceInfo()],
      activeDevice: active,
      serial: active,
      isRecording: activeSession?.isRecording ?? false,
      recordings: [
        for (final session in _sessions.values)
          if (session.recordingState != RecordingState.idle)
            session.recordingInfo,
      ],
      adb: _adbStatus,
    );
  }

  void _broadcastStatus() => _broadcast(_statusMessage());

  void _broadcast(BridgeMessage msg) {
    if (_clients.isEmpty) return;
    final encoded = jsonEncode(msg.toJson());
    for (final c in _clients.toList()) {
      try {
        c.add(encoded);
      } catch (_) {
        _dropClient(c);
      }
    }
  }

  /// Lets a client confirm that whatever answers on this port is a ThruWire
  /// bridge before it commits to using it. Subject to the same Origin and
  /// token checks as every other endpoint.
  Future<void> _handleHealth(HttpRequest req) async {
    req.response.headers.contentType = ContentType.json;
    req.response.write(
      jsonEncode({
        'app': kBridgeAppId,
        'protocolVersion': kProtocolVersion,
        'serverVersion': kServerVersion,
      }),
    );
    await req.response.close();
  }

  // ---------------------------------------------------------------- Screenshot & Recording

  Future<void> _handleScreenshot(HttpRequest req) async {
    final serial = await _resolveSerial(req);
    if (serial == null) return;

    try {
      // Delegate to DeviceSession which handles Windows exec-out CRLF corruption
      // via a PNG-validated fast path with a pull-based fallback.
      final session = _getOrCreateSession(serial);
      final bytes = await session.takeScreenshot();
      if (bytes == null) {
        req.response
          ..statusCode = HttpStatus.internalServerError
          ..write('screencap failed: no PNG data returned from device');
        await req.response.close();
        return;
      }

      req.response.headers.contentType = ContentType('image', 'png');
      req.response.add(bytes);
      await req.response.close();
    } catch (e) {
      req.response
        ..statusCode = HttpStatus.internalServerError
        ..write('screencap error: $e');
      await req.response.close();
    }
  }

  Future<void> _handleRecordStart(HttpRequest req) async {
    final serial = await _resolveSerial(req);
    if (serial == null) return;

    final session = _getOrCreateSession(serial);
    if (session.isRecordingBusy) {
      req.response
        ..statusCode = HttpStatus.conflict
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode({
            'status': 'error',
            'message':
                session.recordingState == RecordingState.finished
                    ? 'A finished recording on $serial has not been saved yet'
                    : 'Device $serial is already recording',
          }),
        );
      await req.response.close();
      return;
    }
    final bitRate =
        int.tryParse(req.uri.queryParameters['bitRate'] ?? '') ?? 6000000;
    final started = await session.startRecording(bitRate: bitRate);

    req.response.headers.contentType = ContentType.json;
    if (started) {
      req.response.write(
        jsonEncode({
          'status': 'recording',
          'serial': serial,
          'startedAt': session.recordingStartedAt?.toIso8601String(),
        }),
      );
    } else {
      req.response.statusCode = HttpStatus.internalServerError;
      req.response.write(
        jsonEncode({
          'status': 'error',
          'message':
              session.recordingStartError ??
              'Recording could not start. Check that the device is connected and screenrecord is available.',
        }),
      );
    }
    await req.response.close();
  }

  Future<void> _handleRecordStop(HttpRequest req) async {
    final serial = await _resolveSerial(req, requireKnownDevice: false);
    if (serial == null) return;

    final session = _sessions[serial];
    if (session == null || !session.isRecordingBusy) {
      req.response
        ..statusCode = HttpStatus.badRequest
        ..write('No active recording session for device $serial');
      await req.response.close();
      return;
    }

    final bytes = await session.stopRecording();
    if (bytes != null) {
      final filename =
          'thruwire_${serial}_${DateTime.now().millisecondsSinceEpoch}.mp4';
      req.response.headers.contentType = ContentType('video', 'mp4');
      req.response.headers.set(
        'Content-Disposition',
        'attachment; filename="$filename"',
      );
      req.response.add(bytes);
    } else {
      req.response.statusCode = HttpStatus.internalServerError;
      req.response.write('Failed to pull or finalize MP4 recording');
    }
    await req.response.close();
  }

  Future<void> _handleScrcpyLaunch(HttpRequest req) async {
    final serial = await _resolveSerial(req);
    if (serial == null) return;

    final session = _getOrCreateSession(serial);
    final result = await session.launchScrcpy();
    req.response.headers.contentType = ContentType.json;
    if (result['status'] == 'error') {
      req.response.statusCode = HttpStatus.internalServerError;
    }
    req.response.write(jsonEncode(result));
    await req.response.close();
  }

  Future<void> _handleScrcpyStatus(HttpRequest req) async {
    final path = ScrcpyResolver.findScrcpyExecutable();
    req.response.headers.contentType = ContentType.json;
    req.response.write(
      jsonEncode({
        'installed': path != null,
        'path': path,
        'version': ScrcpyResolver.version,
      }),
    );
    await req.response.close();
  }

  Future<void> _handleScrcpyStop(HttpRequest req) async {
    final serial = await _resolveSerial(req, requireKnownDevice: false);
    if (serial == null) return;

    final stopped = await _sessions[serial]?.stopScrcpy() ?? false;
    req.response.headers.contentType = ContentType.json;
    req.response.write(
      jsonEncode({'status': stopped ? 'stopped' : 'not_running'}),
    );
    await req.response.close();
  }

  Future<void> _handleScrcpyInstall(HttpRequest req) async {
    final result = await ScrcpyResolver.installScrcpy(
      onStatus: (msg) => _log('[scrcpy install] $msg'),
    );
    req.response.headers.contentType = ContentType.json;
    if (result['status'] != 'ok') {
      req.response.statusCode = HttpStatus.internalServerError;
    }
    req.response.write(jsonEncode(result));
    await req.response.close();
  }

  Future<void> _handleInput(HttpRequest req) async {
    // Read to the end even when too large, so the client gets the response, but
    // keep nothing beyond the limit.
    final body = BytesBuilder(copy: false);
    var length = 0;
    await for (final chunk in req) {
      length += chunk.length;
      if (length <= kMaxInputBodyBytes) body.add(chunk);
    }
    if (length > kMaxInputBodyBytes) {
      return _respondText(
        req,
        HttpStatus.requestEntityTooLarge,
        'Request body exceeds $kMaxInputBodyBytes bytes',
      );
    }

    Map<String, dynamic> data = {};
    try {
      final content = utf8.decode(body.takeBytes());
      if (content.isNotEmpty) {
        data = jsonDecode(content) as Map<String, dynamic>;
      }
    } catch (_) {}

    // A value in the body wins over the same parameter in the query.
    data.removeWhere((_, value) => value == null);
    final input = InputCommand.fromJson({...req.uri.queryParameters, ...data});

    final serial = await _resolveSerial(req, explicitSerial: input.serial);
    if (serial == null) return;

    final action = input.action;
    if (!input.isKnownAction) {
      return _respondText(
        req,
        HttpStatus.badRequest,
        'Invalid or missing input action: $action',
      );
    }

    final attempted = input.isComplete;
    final success =
        attempted && await _getOrCreateSession(serial).sendInput(input);

    // Only report ok when the command ran and exited 0 on the device. A
    // failure is a failure at the HTTP level too, not a 200 with an error body.
    req.response.headers.contentType = ContentType.json;
    if (!success) {
      req.response.statusCode =
          attempted ? HttpStatus.internalServerError : HttpStatus.badRequest;
    }
    req.response.write(
      jsonEncode({
        'status': success ? 'ok' : 'error',
        'action': action,
        if (!success)
          'message':
              attempted
                  ? 'Command did not complete successfully on the device'
                  : 'Missing or invalid parameters for action "$action"',
      }),
    );
    await req.response.close();
  }

  // ---------------------------------------------------------------- Static files

  Future<void> _serveStatic(HttpRequest req, String root) async {
    var path = req.uri.path;
    if (path == '/' || path.isEmpty) path = '/index.html';

    var file = File('$root$path');
    if (!await file.exists()) file = File('$root/index.html');

    if (!await file.exists()) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }

    req.response.headers.contentType = _contentTypeFor(file.path);
    await req.response.addStream(file.openRead());
    await req.response.close();
  }

  ContentType _contentTypeFor(String path) {
    if (path.endsWith('.html')) return ContentType.html;
    if (path.endsWith('.js')) return ContentType('application', 'javascript');
    if (path.endsWith('.json')) return ContentType.json;
    if (path.endsWith('.css')) return ContentType('text', 'css');
    if (path.endsWith('.wasm')) return ContentType('application', 'wasm');
    if (path.endsWith('.png')) return ContentType('image', 'png');
    if (path.endsWith('.svg')) return ContentType('image', 'svg+xml');
    return ContentType.binary;
  }
}
