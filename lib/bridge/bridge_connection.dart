import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../core/utils/backoff.dart';
import '../protocol/commands.dart';
import '../protocol/messages.dart';
import 'bridge_manager.dart';

enum BridgeConnectionState { connecting, live, offline }

/// The client's end of the bridge WebSocket: finds or starts a bridge,
/// connects, checks that the peer really is a compatible ThruWire bridge, and
/// keeps reconnecting with backoff until [dispose].
///
/// Notifies when [state] or [note] changes. Messages arrive on [messages].
class BridgeConnection extends ChangeNotifier {
  BridgeConnection({
    Future<BridgeStartResult> Function()? ensureBridge,
    Duration Function(int attempt)? reconnectDelayFor,
    Duration handshakeTimeout = const Duration(seconds: 3),
  }) : _ensureBridge = ensureBridge ?? (() => ensureBridgeRunning()),
       _reconnectDelayFor = reconnectDelayFor ?? reconnectDelay,
       _handshakeTimeout = handshakeTimeout;

  final Future<BridgeStartResult> Function() _ensureBridge;
  final Duration Function(int attempt) _reconnectDelayFor;
  final Duration _handshakeTimeout;

  // Synchronous so that listeners see messages in step with [state].
  final StreamController<BridgeMessage> _messages =
      StreamController<BridgeMessage>.broadcast(sync: true);

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  Timer? _reconnect;
  Timer? _handshakeTimer;

  /// Bumped to invalidate callbacks of earlier connection attempts.
  int _generation = 0;

  /// Consecutive failed connection attempts; drives reconnect backoff.
  int _attempt = 0;
  bool _isDisposed = false;

  BridgeConnectionState _state = BridgeConnectionState.connecting;
  String? _note;

  /// Port of the bridge being connected to; null until known.
  int? _port;

  BridgeConnectionState get state => _state;
  bool get isLive => _state == BridgeConnectionState.live;

  /// Explains an unusual situation (fallback port, failed start, a peer that
  /// is not a usable bridge); null when there is nothing to say.
  String? get note => _note;

  /// Everything the bridge sends, starting with its handshake.
  Stream<BridgeMessage> get messages => _messages.stream;

  int get _effectivePort => _port ?? activeBridgePort;

  /// Finds or starts the bridge, then connects to it. Also the retry entry
  /// point: [ensureBridgeRunning] is idempotent, so re-running this after a
  /// failure also restarts an embedded bridge that has died.
  Future<void> start() async {
    BridgeStartResult bridge;
    try {
      bridge = await _ensureBridge();
    } catch (e) {
      // Never let a failure here escape the retry timer: that would end the
      // reconnect loop silently, leaving the UI offline for good.
      final port = _effectivePort;
      bridge = BridgeStartResult(
        port: port,
        requestedPort: port,
        error: 'Could not start the ThruWire bridge: $e',
      );
    }
    if (_isDisposed) return;

    _port = bridge.port;
    _note = bridge.notice;
    if (!bridge.ok) {
      _scheduleReconnect();
      return;
    }
    await _connect();
  }

  /// Sends [command], or drops it when not connected.
  void send(BridgeCommand command) =>
      _channel?.sink.add(jsonEncode(command.toJson()));

  Future<void> _connect() async {
    _reconnect?.cancel();
    _closeSocket();
    final generation = ++_generation;
    _state = BridgeConnectionState.connecting;
    notifyListeners();

    final host = Uri.base.host.isEmpty ? '127.0.0.1' : Uri.base.host;
    final ch = WebSocketChannel.connect(
      Uri(scheme: 'ws', host: host, port: _effectivePort, path: '/ws'),
    );
    try {
      await ch.ready;
    } catch (_) {
      if (generation == _generation) _scheduleReconnect();
      return;
    }
    if (_isDisposed || generation != _generation) {
      unawaited(ch.sink.close());
      return;
    }

    void onClosed() {
      if (generation == _generation) _scheduleReconnect();
    }

    _channel = ch;
    _sub = ch.stream.listen(
      _onRawMessage,
      onDone: onClosed,
      onError: (_) => onClosed(),
    );
    // Not "live" yet: the socket only proves something accepted the
    // connection. The bridge announces itself with a handshake first thing;
    // anything else on this port is not ours.
    _handshakeTimer = Timer(_handshakeTimeout, () {
      if (generation == _generation && !isLive) _rejectPeer();
    });
  }

  void _onRawMessage(dynamic raw) {
    final BridgeMessage message;
    try {
      message = BridgeMessage.fromJson(
        jsonDecode(raw as String) as Map<String, dynamic>,
      );
    } catch (_) {
      // Not our format: before the handshake this means a foreign peer.
      if (!isLive) _rejectPeer();
      return;
    }

    if (!isLive) {
      if (message is! HandshakeMessage) {
        _rejectPeer();
        return;
      }
      if (message.protocolVersion != kProtocolVersion) {
        _rejectPeer(
          'The bridge on port $_effectivePort uses protocol version '
          '${message.protocolVersion}, but this app needs version '
          '$kProtocolVersion. Update ThruWire or stop that bridge.',
        );
        return;
      }
      _handshakeTimer?.cancel();
      _attempt = 0;
      _state = BridgeConnectionState.live;
      notifyListeners();
    }
    _messages.add(message);
  }

  /// Drops a connection whose peer never identified itself as a ThruWire
  /// bridge, or for the given [reason].
  void _rejectPeer([String? reason]) {
    _note =
        reason ?? 'Port $_effectivePort is not answering as a ThruWire bridge';
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_isDisposed) return;
    _closeSocket();
    _state = BridgeConnectionState.offline;
    notifyListeners();

    // onDone and onError can both fire for one failure; schedule only once.
    if (_reconnect?.isActive ?? false) return;
    _reconnect = Timer(_reconnectDelayFor(_attempt++), start);
  }

  void _closeSocket() {
    ++_generation;
    _handshakeTimer?.cancel();
    unawaited(_sub?.cancel());
    _sub = null;
    unawaited(_channel?.sink.close());
    _channel = null;
  }

  @override
  void dispose() {
    _isDisposed = true;
    _reconnect?.cancel();
    _closeSocket();
    unawaited(_messages.close());
    super.dispose();
  }
}
