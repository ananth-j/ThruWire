import 'dart:convert';
import 'dart:io';

import '../protocol/messages.dart' show kProtocolVersion;
import 'server/bridge_server.dart' show kBridgeAppId;

/// Port the bridge uses unless told otherwise.
const int kDefaultBridgePort = 8080;

/// Environment variable that selects the bridge port for both the app and
/// `bin/server.dart`, so a standalone bridge on a custom port and the UI that
/// talks to it are configured the same way.
const String kBridgePortEnvVar = 'THRUWIRE_PORT';

/// Parses a TCP port, returning null unless [raw] is an integer in 1-65535.
int? parseBridgePort(String? raw) {
  final port = int.tryParse(raw?.trim() ?? '');
  return (port != null && port >= 1 && port <= 65535) ? port : null;
}

/// The port the user asked for: [kBridgePortEnvVar] if set to a valid port,
/// otherwise [kDefaultBridgePort].
int configuredBridgePort({Map<String, String>? environment}) =>
    parseBridgePort((environment ?? Platform.environment)[kBridgePortEnvVar]) ??
    kDefaultBridgePort;

/// True if a ThruWire bridge this client can talk to is answering on
/// [host]:[port].
///
/// "Something accepts connections" is not enough: another program may hold
/// the port. This asks `GET /api/health` and checks the bridge's identity.
/// Never throws; any failure (refused, timeout, wrong app, auth required, a
/// different protocol version) means "not a bridge we can use".
Future<bool> probeBridge(
  int port, {
  String host = '127.0.0.1',
  Duration timeout = const Duration(milliseconds: 800),
}) async {
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    final req = await client
        .getUrl(
          Uri(scheme: 'http', host: host, port: port, path: '/api/health'),
        )
        .timeout(timeout);
    final res = await req.close().timeout(timeout);
    if (res.statusCode != HttpStatus.ok) {
      await res.drain<void>().timeout(timeout);
      return false;
    }
    final body = await utf8.decoder.bind(res).join().timeout(timeout);
    final json = jsonDecode(body);
    return json is Map &&
        json['app'] == kBridgeAppId &&
        json['protocolVersion'] == kProtocolVersion;
  } catch (_) {
    return false;
  } finally {
    client.close(force: true);
  }
}
