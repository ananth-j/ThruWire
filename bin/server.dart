// A tiny logcat bridge: spawns `adb logcat`, parses each line, and streams
// batches of structured entries to any connected WebSocket client.
//
//   dart run bin/server.dart
//   dart run bin/server.dart --port 9000
//
// The port defaults to $THRUWIRE_PORT (else 8080). Launch the ThruWire app
// with the same THRUWIRE_PORT to have it use this bridge instead of its own.

import 'dart:io';

import 'package:thruwire/bridge/bridge_endpoint.dart';
import 'package:thruwire/bridge/server/bridge_server.dart';

Future<void> main(List<String> args) async {
  final portArg = _argValue(args, '--port');
  final port =
      portArg == null ? configuredBridgePort() : parseBridgePort(portArg);
  if (port == null) {
    stderr.writeln(
      'Error: --port must be a number from 1 to 65535 (got "$portArg").',
    );
    exit(64);
  }
  final adb = Platform.environment['ADB'];
  final token = _argValue(args, '--token');
  final requireAuth = args.contains('--auth') || token != null;

  final server = LogcatBridgeServer(
    port: port,
    adbPath: adb == null || adb.isEmpty ? null : adb,
    authToken: token,
    requireAuth: requireAuth,
    onLog: stdout.writeln,
  );

  final started = await server.start();
  if (!started) {
    stderr.writeln(
      'Error: Failed to bind to port $port (address already in use).',
    );
    exit(1);
  }

  if (!Platform.isWindows) {
    ProcessSignal.sigint.watch().listen((_) async {
      await server.stop();
      exit(0);
    });
  }
}

String? _argValue(List<String> args, String name) {
  final i = args.indexOf(name);
  if (i == -1 || i + 1 >= args.length) return null;
  return args[i + 1];
}
