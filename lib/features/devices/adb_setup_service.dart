import '../../bridge/bridge_manager.dart' show activeBridgePort;
import '../mirroring/services/capture_client.dart';

/// Asks the bridge to download adb.
class AdbSetupService {
  AdbSetupService({CaptureClient? client, int? bridgePort})
    : _client = client ?? CaptureClient(),
      _bridgePort = bridgePort;

  final CaptureClient _client;
  final int? _bridgePort;

  /// Call this only after the user accepted Google's terms. Completes when the
  /// installation has ended; progress and errors of the installation itself
  /// arrive in the bridge's status messages.
  ///
  /// Returns false when the bridge could not be asked at all.
  Future<bool> install() async {
    final answer = await _client.postJson(
      Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: _bridgePort ?? activeBridgePort,
        path: '/api/adb/install',
        queryParameters: {'acceptLicense': 'true'},
      ),
    );
    return answer != null;
  }
}
