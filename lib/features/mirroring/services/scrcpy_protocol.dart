import 'dart:async';
import 'dart:typed_data';

/// Wire-format helpers for talking to `scrcpy-server` (v3.x) directly.

/// Android `MotionEvent` actions used for touch injection.
class ScrcpyTouchAction {
  static const int down = 0;
  static const int up = 1;
  static const int move = 2;
}

/// Android `KeyEvent` actions and key codes used for navigation buttons.
class ScrcpyKey {
  static const int actionDown = 0;
  static const int actionUp = 1;

  static const int home = 3;
  static const int back = 4;
  static const int appSwitch = 187;
}

/// Builds scrcpy control-socket messages. All integers are big-endian.
class ScrcpyControlMessages {
  static const int _typeInjectKeycode = 0;
  static const int _typeInjectTouchEvent = 2;
  static const int _typeInjectScrollEvent = 3;

  /// scrcpy's generic "finger" pointer id (`UINT64_C(-2)`).
  static const int fingerPointerId = -2;

  /// `INJECT_KEYCODE`: type(1) action(1) keycode(4) repeat(4) metastate(4).
  static Uint8List keycode({required int action, required int keycode}) {
    final data = ByteData(14);
    data.setUint8(0, _typeInjectKeycode);
    data.setUint8(1, action);
    data.setInt32(2, keycode);
    data.setInt32(6, 0);
    data.setInt32(10, 0);
    return data.buffer.asUint8List();
  }

  /// `INJECT_TOUCH_EVENT`: type(1) action(1) pointerId(8) x(4) y(4) w(2) h(2)
  /// pressure(2) actionButton(4) buttons(4).
  static Uint8List touch({
    required int action,
    required int x,
    required int y,
    required int screenWidth,
    required int screenHeight,
    int pointerId = fingerPointerId,
  }) {
    final data = ByteData(32);
    data.setUint8(0, _typeInjectTouchEvent);
    data.setUint8(1, action);
    data.setInt64(2, pointerId);
    data.setInt32(10, x);
    data.setInt32(14, y);
    data.setUint16(18, screenWidth);
    data.setUint16(20, screenHeight);
    data.setUint16(22, action == ScrcpyTouchAction.up ? 0 : 0xFFFF);
    data.setInt32(24, 0);
    data.setInt32(28, 0);
    return data.buffer.asUint8List();
  }

  /// `INJECT_SCROLL_EVENT`: type(1) x(4) y(4) w(2) h(2) hscroll(2) vscroll(2)
  /// buttons(4). Scroll amounts are signed 16-bit fixed point in [-1, 1].
  static Uint8List scroll({
    required int x,
    required int y,
    required int screenWidth,
    required int screenHeight,
    required double hscroll,
    required double vscroll,
  }) {
    final data = ByteData(21);
    data.setUint8(0, _typeInjectScrollEvent);
    data.setInt32(1, x);
    data.setInt32(5, y);
    data.setUint16(9, screenWidth);
    data.setUint16(11, screenHeight);
    data.setInt16(13, _toFixed16(hscroll));
    data.setInt16(15, _toFixed16(vscroll));
    data.setInt32(17, 0);
    return data.buffer.asUint8List();
  }

  static int _toFixed16(double value) {
    final clamped = value.clamp(-1.0, 1.0);
    return (clamped * 0x7FFF).round();
  }
}

/// A single video packet from the scrcpy video socket.
class ScrcpyVideoPacket {
  const ScrcpyVideoPacket({
    required this.isConfig,
    required this.isKeyFrame,
    required this.data,
    this.sessionWidth,
    this.sessionHeight,
  });

  final bool isConfig;
  final bool isKeyFrame;
  final Uint8List data;

  /// Set on "session" packets (newer servers), which announce the video size.
  final int? sessionWidth;
  final int? sessionHeight;

  bool get isSession => sessionWidth != null;
}

/// Video stream header sent right after the 64-byte device name.
class ScrcpyStreamHeader {
  const ScrcpyStreamHeader({
    required this.width,
    required this.height,
    required this.sessionFormat,
  });

  final int width;
  final int height;

  /// True for servers that announce the size with a session packet and use
  /// bit 62 / 61 for the config / key-frame flags (scrcpy 4.x+). Older servers
  /// (3.x) send a fixed codec/width/height block and use bits 63 / 62.
  final bool sessionFormat;
}

/// Buffers a byte stream and lets callers await an exact number of bytes.
class ByteStreamReader {
  ByteStreamReader(Stream<List<int>> stream) {
    _subscription = stream.listen(
      _onData,
      onError: (Object _) => _finish(),
      onDone: _finish,
      cancelOnError: true,
    );
  }

  late final StreamSubscription<List<int>> _subscription;
  final List<Uint8List> _chunks = [];
  int _headOffset = 0;
  int _available = 0;
  bool _closed = false;
  Completer<void>? _waiter;

  bool get isClosed => _closed;

  void _onData(List<int> data) {
    if (data.isEmpty) return;
    _chunks.add(data is Uint8List ? data : Uint8List.fromList(data));
    _available += data.length;
    _wake();
  }

  void _finish() {
    _closed = true;
    _wake();
  }

  void _wake() {
    final waiter = _waiter;
    _waiter = null;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
  }

  /// Reads exactly [count] bytes, or returns `null` if the stream ends first.
  Future<Uint8List?> read(int count) async {
    while (_available < count) {
      if (_closed) return null;
      final waiter = _waiter ??= Completer<void>();
      await waiter.future;
    }
    final out = Uint8List(count);
    var written = 0;
    while (written < count) {
      final head = _chunks.first;
      final take = (head.length - _headOffset).clamp(0, count - written);
      out.setRange(written, written + take, head, _headOffset);
      written += take;
      _headOffset += take;
      if (_headOffset >= head.length) {
        _chunks.removeAt(0);
        _headOffset = 0;
      }
    }
    _available -= count;
    return out;
  }

  /// Reads the stream header that follows the device name. Both known layouts
  /// begin with the 4-byte codec id; the next word tells them apart.
  Future<ScrcpyStreamHeader?> readStreamHeader() async {
    final first = await read(12);
    if (first == null) return null;
    final view = ByteData.sublistView(first);
    if ((view.getUint32(4) & 0x80000000) != 0) {
      // codec(4) | session marker(4) | width(4) | height(4)
      final rest = await read(4);
      if (rest == null) return null;
      return ScrcpyStreamHeader(
        width: view.getUint32(8),
        height: ByteData.sublistView(rest).getUint32(0),
        sessionFormat: true,
      );
    }
    // codec(4) | width(4) | height(4)
    return ScrcpyStreamHeader(
      width: view.getUint32(4),
      height: view.getUint32(8),
      sessionFormat: false,
    );
  }

  /// Reads one video packet: 12-byte header, then the payload.
  ///
  /// Session-format servers may also send a session packet (marker `0x80000000`,
  /// width, height) with no payload whenever the video size changes.
  Future<ScrcpyVideoPacket?> readVideoPacket({
    bool sessionFormat = false,
  }) async {
    final header = await read(12);
    if (header == null) return null;
    final view = ByteData.sublistView(header);
    final high = view.getUint32(0);

    if (sessionFormat && (high & 0x80000000) != 0) {
      return ScrcpyVideoPacket(
        isConfig: false,
        isKeyFrame: false,
        data: Uint8List(0),
        sessionWidth: view.getUint32(4),
        sessionHeight: view.getUint32(8),
      );
    }

    final size = view.getUint32(8);
    final payload = size == 0 ? Uint8List(0) : await read(size);
    if (payload == null) return null;
    final configBit = sessionFormat ? 0x40000000 : 0x80000000;
    final keyBit = sessionFormat ? 0x20000000 : 0x40000000;
    return ScrcpyVideoPacket(
      isConfig: (high & configBit) != 0,
      isKeyFrame: (high & keyBit) != 0,
      data: payload,
    );
  }

  Future<void> cancel() => _subscription.cancel();
}
