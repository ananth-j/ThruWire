import 'dart:async';
import 'dart:isolate';

import 'server/bridge_server.dart';

Isolate? _bridgeIsolate;
SendPort? _bridgeControlPort;
Future<void>? _startingBridge;

/// Entrypoint for the dedicated background isolate running [LogcatBridgeServer]
/// so ADB parsing and WebSocket multiplexing never contend with Flutter UI frames.
Future<void> _bridgeIsolateMain(List<Object?> args) async {
  final port = args[0] as int;
  final replyPort = args[1] as SendPort;

  final controlPort = ReceivePort();
  final server = LogcatBridgeServer(port: port);
  final started = await server.start();

  replyPort.send(<String, Object?>{
    'started': started,
    'controlPort': controlPort.sendPort,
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

Future<void> ensureBridgeRunning({int port = 8080}) async {
  if (_bridgeIsolate != null) return;
  if (_startingBridge != null) {
    await _startingBridge;
    return;
  }

  final completer = Completer<void>();
  _startingBridge = completer.future;

  final initPort = ReceivePort();
  try {
    final isolate = await Isolate.spawn<List<Object?>>(
      _bridgeIsolateMain,
      <Object?>[port, initPort.sendPort],
      debugName: 'ThruWireBridgeIsolate',
    );
    final result = await initPort.first as Map<Object?, Object?>;
    final started = result['started'] == true;
    final controlPort = result['controlPort'] as SendPort?;

    if (started) {
      _bridgeIsolate = isolate;
      _bridgeControlPort = controlPort;
    } else {
      isolate.kill(priority: Isolate.immediate);
    }
  } catch (_) {
    // Bridge may already be running externally on this port.
  } finally {
    initPort.close();
    completer.complete();
    _startingBridge = null;
  }
}

Future<void> stopBridge() async {
  final control = _bridgeControlPort;
  final isolate = _bridgeIsolate;
  _bridgeControlPort = null;
  _bridgeIsolate = null;

  if (control != null) {
    try {
      control.send('stop');
    } catch (_) {}
  }
  if (isolate != null) {
    Future<void>.delayed(const Duration(milliseconds: 250), () {
      try {
        isolate.kill(priority: Isolate.immediate);
      } catch (_) {}
    });
  }
}
