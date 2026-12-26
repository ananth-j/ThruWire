import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../bridge/server/runners/adb_locator.dart';
import '../../../bridge/server/runners/scrcpy_resolver.dart';
import 'scrcpy_protocol.dart';

/// Thrown when an in-app mirror session cannot be started.
class NativeMirrorException implements Exception {
  const NativeMirrorException(this.message, {this.notInstalled = false});

  final String message;

  /// True when the scrcpy server file could not be found on this machine.
  final bool notInstalled;

  @override
  String toString() => message;
}

/// Mirrors an Android device inside the app window.
///
/// Instead of spawning the scrcpy client (which opens its own window), this
/// pushes `scrcpy-server` to the device, reads the H.264 stream over an adb
/// tunnel and hands it to the native macOS runner, which decodes it with
/// VideoToolbox and exposes the frames as a Flutter [Texture].
class NativeMirrorSession {
  NativeMirrorSession({required this.serial, String? adbPath})
    : _adbPath = adbPath;

  static const MethodChannel _channel = MethodChannel('ThruWire/native_mirror');
  static final Map<int, NativeMirrorSession> _live = {};
  static bool _handlerInstalled = false;

  /// Whether this platform ships the native decoder.
  static bool get isSupported => !kIsWeb && Platform.isMacOS;

  static const String _remoteJar = '/data/local/tmp/scrcpy-server.jar';

  final String serial;
  final String? _adbPath;

  /// Flutter texture id once streaming has started.
  final ValueNotifier<int?> textureId = ValueNotifier<int?>(null);

  /// Size of the decoded device frame in device pixels.
  final ValueNotifier<Size?> frameSize = ValueNotifier<Size?>(null);

  /// Called once if the stream ends without [stop] having been requested.
  void Function(String reason)? onEnded;

  Process? _server;
  Socket? _videoSocket;
  Socket? _controlSocket;
  ByteStreamReader? _videoReader;
  int? _forwardPort;
  int? _id;
  bool _stopped = false;
  bool _sessionFormat = false;
  final List<String> _serverLog = [];

  /// Set by [start] before anything needs adb.
  late String _adb;

  /// Finds adb and scrcpy-server. The lookups run short processes (`adb
  /// version`, `which scrcpy`, `scrcpy --version`) and wait for them, which
  /// would freeze the UI if done here, so they run in their own isolate.
  static Future<({String adb, String? jar, String? version})> _locateTools(
    String? adbPath,
  ) => Isolate.run(() {
    final jar = ScrcpyResolver.findScrcpyServer();
    return (
      adb: adbPath ?? findAdbPath(),
      jar: jar,
      version: jar == null ? null : ScrcpyResolver.serverVersionFor(jar),
    );
  });

  static void _installHandler() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'size') return null;
      final args = call.arguments as Map;
      final session = _live[(args['id'] as num).toInt()];
      session?.frameSize.value = Size(
        (args['width'] as num).toDouble(),
        (args['height'] as num).toDouble(),
      );
      return null;
    });
  }

  /// Starts the server on the device and begins rendering. Throws
  /// [NativeMirrorException] on failure; state is cleaned up in that case.
  Future<void> start({int maxSize = 1920, int bitRate = 8000000}) async {
    final (:adb, :jar, :version) = await _locateTools(_adbPath);
    _adb = adb;
    if (jar == null || version == null) {
      throw const NativeMirrorException(
        'scrcpy is not installed on this system. You can install it '
        'automatically in ThruWire.',
        notInstalled: true,
      );
    }

    _installHandler();
    try {
      final id = await _channel.invokeMethod<int>('create');
      if (id == null) {
        throw const NativeMirrorException('Native renderer did not start.');
      }
      _id = id;
      _live[id] = this;
    } on MissingPluginException {
      rethrow; // Caller falls back to the external scrcpy window.
    }

    try {
      await _launchServer(jar, version, maxSize: maxSize, bitRate: bitRate);
    } catch (e) {
      await stop();
      if (e is NativeMirrorException) rethrow;
      throw NativeMirrorException('Could not start mirroring: $e');
    }
    textureId.value = _id;
  }

  Future<void> _launchServer(
    String jar,
    String version, {
    required int maxSize,
    required int bitRate,
  }) async {
    final push = await Process.run(_adb, [
      '-s',
      serial,
      'push',
      jar,
      _remoteJar,
    ]);
    if (push.exitCode != 0) {
      throw NativeMirrorException(
        'Could not push scrcpy-server to the device: '
        '${push.stderr.toString().trim()}',
      );
    }

    final scid = Random.secure().nextInt(0x7FFFFFFF);
    final scidHex = scid.toRadixString(16).padLeft(8, '0');

    final forward = await Process.run(_adb, [
      '-s',
      serial,
      'forward',
      'tcp:0',
      'localabstract:scrcpy_$scidHex',
    ]);
    final port = int.tryParse(forward.stdout.toString().trim());
    if (forward.exitCode != 0 || port == null) {
      throw NativeMirrorException(
        'Could not forward a port to the device: '
        '${forward.stderr.toString().trim()}',
      );
    }
    _forwardPort = port;

    final server = await Process.start(_adb, [
      '-s',
      serial,
      'shell',
      'CLASSPATH=$_remoteJar',
      'app_process',
      '/',
      'com.genymobile.scrcpy.Server',
      version,
      'scid=$scidHex',
      'log_level=info',
      'tunnel_forward=true',
      'audio=false',
      'control=true',
      'video_codec=h264',
      'max_size=$maxSize',
      'video_bit_rate=$bitRate',
      'send_dummy_byte=true',
    ]);
    _server = server;
    void collect(List<int> data) {
      for (final line in utf8.decode(data, allowMalformed: true).split('\n')) {
        final trimmed = line.trim();
        if (trimmed.isEmpty) continue;
        _serverLog.add(trimmed);
        if (_serverLog.length > 20) _serverLog.removeAt(0);
      }
    }

    server.stdout.listen(collect, onError: (_) {});
    server.stderr.listen(collect, onError: (_) {});
    var serverExited = false;
    unawaited(
      server.exitCode.then((_) {
        serverExited = true;
        _handleEnded('Device server stopped.');
      }),
    );

    // Video socket: retry until the server starts listening. adb accepts the
    // local connection immediately, so a closed socket without the dummy byte
    // means the server is not up yet.
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    ByteStreamReader? video;
    Socket? videoSocket;
    while (video == null) {
      if (_stopped) throw const NativeMirrorException('Mirroring stopped.');
      if (serverExited || DateTime.now().isAfter(deadline)) {
        throw NativeMirrorException(_serverFailureMessage(version));
      }
      Socket? socket;
      try {
        socket = await Socket.connect('127.0.0.1', port);
        socket.setOption(SocketOption.tcpNoDelay, true);
        final reader = ByteStreamReader(socket);
        final dummy = await reader
            .read(1)
            .timeout(const Duration(milliseconds: 1500), onTimeout: () => null);
        if (dummy != null) {
          video = reader;
          videoSocket = socket;
        } else {
          await reader.cancel();
          socket.destroy();
        }
      } on SocketException {
        socket?.destroy();
      }
      if (video == null) {
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
    }
    _videoReader = video;
    _videoSocket = videoSocket;

    final control = await Socket.connect('127.0.0.1', port);
    control.setOption(SocketOption.tcpNoDelay, true);
    control.listen((_) {}, onError: (_) {}, onDone: () {});
    _controlSocket = control;

    // Device name (64 bytes), then the stream header (layout depends on the
    // scrcpy-server version; detected from the stream).
    final name = await video.read(64);
    final header = name == null ? null : await video.readStreamHeader();
    if (header == null) {
      throw NativeMirrorException(_serverFailureMessage(version));
    }
    _sessionFormat = header.sessionFormat;
    if (header.width > 0 && header.height > 0) {
      frameSize.value ??= Size(
        header.width.toDouble(),
        header.height.toDouble(),
      );
    }

    unawaited(_pumpVideo(video));
  }

  String _serverFailureMessage(String version) {
    final tail = _serverLog.isEmpty ? '' : ' ${_serverLog.last}';
    return 'scrcpy server did not start (expected server version $version).'
        '$tail';
  }

  Future<void> _pumpVideo(ByteStreamReader reader) async {
    final id = _id;
    if (id == null) return;
    while (!_stopped) {
      final packet = await reader.readVideoPacket(
        sessionFormat: _sessionFormat,
      );
      if (packet == null) break;
      if (packet.isSession) {
        frameSize.value = Size(
          packet.sessionWidth!.toDouble(),
          packet.sessionHeight!.toDouble(),
        );
        continue;
      }
      if (_stopped || packet.data.isEmpty) continue;
      unawaited(
        _channel
            .invokeMethod<void>('push', {
              'id': id,
              'data': packet.data,
              'config': packet.isConfig,
            })
            .catchError((Object _) {}),
      );
    }
    _handleEnded('Device stream closed.');
  }

  void _handleEnded(String reason) {
    if (_stopped) return;
    final callback = onEnded;
    onEnded = null;
    callback?.call(reason);
  }

  // ---------------------------------------------------------------- input

  void _send(Uint8List message) {
    if (_stopped) return;
    try {
      _controlSocket?.add(message);
    } catch (_) {}
  }

  /// Sends a touch at [position] given in a canvas of [canvas] size.
  void sendTouch(int action, Offset position, Size canvas) {
    final frame = frameSize.value;
    if (frame == null || canvas.isEmpty) return;
    final x = (position.dx / canvas.width * frame.width).round().clamp(
      0,
      frame.width.toInt() - 1,
    );
    final y = (position.dy / canvas.height * frame.height).round().clamp(
      0,
      frame.height.toInt() - 1,
    );
    _send(
      ScrcpyControlMessages.touch(
        action: action,
        x: x,
        y: y,
        screenWidth: frame.width.toInt(),
        screenHeight: frame.height.toInt(),
      ),
    );
  }

  /// Sends a scroll wheel event at [position] within a canvas of [canvas] size.
  void sendScroll(
    Offset position,
    Size canvas, {
    double dx = 0,
    double dy = 0,
  }) {
    final frame = frameSize.value;
    if (frame == null || canvas.isEmpty) return;
    _send(
      ScrcpyControlMessages.scroll(
        x: (position.dx / canvas.width * frame.width).round().clamp(
          0,
          frame.width.toInt() - 1,
        ),
        y: (position.dy / canvas.height * frame.height).round().clamp(
          0,
          frame.height.toInt() - 1,
        ),
        screenWidth: frame.width.toInt(),
        screenHeight: frame.height.toInt(),
        hscroll: dx,
        vscroll: dy,
      ),
    );
  }

  /// Presses and releases an Android key (see [ScrcpyKey]).
  void sendKey(int keycode) {
    _send(
      ScrcpyControlMessages.keycode(
        action: ScrcpyKey.actionDown,
        keycode: keycode,
      ),
    );
    _send(
      ScrcpyControlMessages.keycode(
        action: ScrcpyKey.actionUp,
        keycode: keycode,
      ),
    );
  }

  // ------------------------------------------------------------- teardown

  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    onEnded = null;

    final id = _id;
    _id = null;
    textureId.value = null;
    if (id != null) {
      _live.remove(id);
      try {
        await _channel.invokeMethod<void>('dispose', {'id': id});
      } catch (_) {}
    }

    await _videoReader?.cancel();
    _videoSocket?.destroy();
    _controlSocket?.destroy();
    _videoSocket = null;
    _controlSocket = null;
    _videoReader = null;

    _server?.kill();
    _server = null;

    final port = _forwardPort;
    _forwardPort = null;
    if (port != null) {
      try {
        await Process.run(_adb, [
          '-s',
          serial,
          'forward',
          '--remove',
          'tcp:$port',
        ]);
      } catch (_) {}
    }
    frameSize.value = null;
  }
}
