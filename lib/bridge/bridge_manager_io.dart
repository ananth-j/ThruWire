import 'dart:async';
import 'dart:isolate';

import 'bridge_endpoint.dart';
import 'server/bridge_server.dart';

/// Outcome of [ensureBridgeRunning]: which bridge the UI should talk to.
class BridgeStartResult {
  const BridgeStartResult({
    required this.port,
    required this.requestedPort,
    this.external = false,
    this.error,
  });

  /// Port of the bridge to connect to. Meaningless when [error] is set.
  final int port;

  /// Port the user asked for ([configuredBridgePort] unless overridden).
  final int requestedPort;

  /// True when an already-running ThruWire bridge (for example
  /// `dart run bin/server.dart`) was reused instead of starting our own.
  final bool external;

  /// Why no bridge is available, or null on success.
  final String? error;

  bool get ok => error == null;

  /// The requested port was unavailable and another one is being used.
  bool get usedFallback => ok && port != requestedPort;

  /// Something worth telling the user, or null when all is as requested.
  String? get notice {
    if (!ok) return error;
    if (usedFallback) {
      return 'Port $requestedPort is in use by another program; '
          'bridge is on port $port';
    }
    return null;
  }
}

class _EmbeddedBridge {
  _EmbeddedBridge(this.isolate, this.control, this.port);
  final Isolate isolate;
  final SendPort control;
  final int port;
}

_EmbeddedBridge? _embedded;
Future<BridgeStartResult>? _startingBridge;
int? _activePort;

/// Port the UI should use to reach the bridge right now: the one found or
/// started by [ensureBridgeRunning], else the configured port.
int get activeBridgePort => _activePort ?? configuredBridgePort();

/// Entrypoint for the dedicated background isolate running [LogcatBridgeServer]
/// so ADB parsing and WebSocket multiplexing never contend with Flutter UI frames.
Future<void> _bridgeIsolateMain(List<Object?> args) async {
  final port = args[0] as int;
  final replyPort = args[1] as SendPort;
  final adbPath = args[2] as String?;

  final controlPort = ReceivePort();
  final server = LogcatBridgeServer(port: port, adbPath: adbPath);
  final started = await server.start();

  replyPort.send(<String, Object?>{
    'started': started,
    'controlPort': controlPort.sendPort,
    'port': started ? server.boundPort : null,
  });

  if (!started) {
    controlPort.close();
    return;
  }

  await for (final msg in controlPort) {
    if (msg == 'stop') {
      await server.stop();
      controlPort.close();
      break;
    }
  }
}

/// Spawns an embedded bridge on [port] (0 = any free port).
///
/// Returns null if the port could not be bound or the isolate died before it
/// could answer. Throws if the isolate itself cannot be started.
Future<_EmbeddedBridge?> _spawnBridge(int port, String? adbPath) async {
  final initPort = ReceivePort();
  final exitPort = ReceivePort();
  // A ReceivePort can only be listened to once, so a single listener feeds a
  // completer that both the startup race and the later "forget it" hook use.
  final exited = Completer<void>();
  exitPort.listen((_) {
    if (!exited.isCompleted) exited.complete();
    exitPort.close();
  });

  try {
    final isolate = await Isolate.spawn<List<Object?>>(
      _bridgeIsolateMain,
      <Object?>[port, initPort.sendPort, adbPath],
      debugName: 'ThruWireBridgeIsolate',
      onExit: exitPort.sendPort,
    );

    // Race the reply against the isolate dying: if it crashes before it can
    // answer, waiting on the reply alone would hang forever and leave the
    // UI stuck on "connecting".
    final reply = await Future.any<Object?>([
      initPort.first,
      exited.future.then((_) => null),
    ]);
    final result = reply is Map<Object?, Object?> ? reply : null;
    final boundPort = result?['port'] as int?;
    final control = result?['controlPort'] as SendPort?;

    if (result == null ||
        result['started'] != true ||
        boundPort == null ||
        control == null) {
      isolate.kill(priority: Isolate.immediate);
      return null;
    }

    final bridge = _EmbeddedBridge(isolate, control, boundPort);
    // If the isolate dies on its own, forget it so the next
    // ensureBridgeRunning() starts a fresh one instead of returning a dead port.
    unawaited(
      exited.future.then((_) {
        if (identical(_embedded, bridge)) {
          _embedded = null;
          _activePort = null;
        }
      }),
    );
    return bridge;
  } catch (_) {
    exitPort.close();
    rethrow;
  } finally {
    initPort.close();
  }
}

Future<BridgeStartResult> _startBridge(int requested, String? adbPath) async {
  // 1. A ThruWire bridge is already there (e.g. a standalone one): use it.
  if (await probeBridge(requested)) {
    _activePort = requested;
    return BridgeStartResult(
      port: requested,
      requestedPort: requested,
      external: true,
    );
  }

  // 2. Start our own on the requested port; if something else holds it,
  //    take any free port rather than leave the UI talking to a stranger.
  try {
    final bridge =
        await _spawnBridge(requested, adbPath) ??
        await _spawnBridge(0, adbPath);
    if (bridge == null) {
      return BridgeStartResult(
        port: requested,
        requestedPort: requested,
        error:
            'Could not start the ThruWire bridge on port $requested or any '
            'free port',
      );
    }
    _embedded = bridge;
    _activePort = bridge.port;
    return BridgeStartResult(port: bridge.port, requestedPort: requested);
  } catch (e) {
    return BridgeStartResult(
      port: requested,
      requestedPort: requested,
      error: 'Could not start the ThruWire bridge: $e',
    );
  }
}

/// Makes sure a usable bridge exists and reports where it is.
///
/// Reuses a running embedded bridge, joins an external ThruWire bridge on the
/// requested port, or starts an embedded one (falling back to a free port if
/// the requested one is taken). Safe to call repeatedly and concurrently.
///
/// [adbPath] overrides adb discovery for a bridge started here (tests).
Future<BridgeStartResult> ensureBridgeRunning({int? port, String? adbPath}) {
  final requested = port ?? configuredBridgePort();

  final running = _embedded;
  if (running != null) {
    return Future.value(
      BridgeStartResult(port: running.port, requestedPort: requested),
    );
  }

  return _startingBridge ??= _startBridge(
    requested,
    adbPath,
  ).whenComplete(() => _startingBridge = null);
}

Future<void> stopBridge() async {
  final bridge = _embedded;
  _embedded = null;
  _activePort = null;

  if (bridge != null) {
    try {
      bridge.control.send('stop');
    } catch (_) {}
    Future<void>.delayed(const Duration(milliseconds: 250), () {
      try {
        bridge.isolate.kill(priority: Isolate.immediate);
      } catch (_) {}
    });
  }
}
