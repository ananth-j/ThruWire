import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/features/mirroring/services/scrcpy_protocol.dart';

void main() {
  group('ScrcpyControlMessages', () {
    test('touch is 32 bytes with big-endian fields', () {
      final bytes = ScrcpyControlMessages.touch(
        action: ScrcpyTouchAction.down,
        x: 300,
        y: 900,
        screenWidth: 720,
        screenHeight: 1600,
      );
      expect(bytes.length, 32);
      final v = ByteData.sublistView(bytes);
      expect(v.getUint8(0), 2); // INJECT_TOUCH_EVENT
      expect(v.getUint8(1), ScrcpyTouchAction.down);
      expect(v.getInt64(2), ScrcpyControlMessages.fingerPointerId);
      expect(v.getInt32(10), 300);
      expect(v.getInt32(14), 900);
      expect(v.getUint16(18), 720);
      expect(v.getUint16(20), 1600);
      expect(v.getUint16(22), 0xFFFF); // pressed
    });

    test('touch up has zero pressure', () {
      final bytes = ScrcpyControlMessages.touch(
        action: ScrcpyTouchAction.up,
        x: 1,
        y: 1,
        screenWidth: 10,
        screenHeight: 10,
      );
      expect(ByteData.sublistView(bytes).getUint16(22), 0);
    });

    test('keycode is 14 bytes', () {
      final bytes = ScrcpyControlMessages.keycode(
        action: ScrcpyKey.actionDown,
        keycode: ScrcpyKey.back,
      );
      expect(bytes.length, 14);
      final v = ByteData.sublistView(bytes);
      expect(v.getUint8(0), 0);
      expect(v.getInt32(2), 4);
    });

    test('scroll is 21 bytes and clamps amounts', () {
      final bytes = ScrcpyControlMessages.scroll(
        x: 5,
        y: 6,
        screenWidth: 100,
        screenHeight: 200,
        hscroll: 0,
        vscroll: -5,
      );
      expect(bytes.length, 21);
      final v = ByteData.sublistView(bytes);
      expect(v.getUint8(0), 3);
      expect(v.getInt16(15), -0x7FFF);
    });
  });

  group('ByteStreamReader', () {
    test('reassembles packets split across chunks', () async {
      final controller = StreamController<List<int>>();
      final reader = ByteStreamReader(controller.stream);

      final header =
          ByteData(12)
            ..setUint32(0, 0x80000000) // config flag
            ..setUint32(8, 5);
      final bytes = [...header.buffer.asUint8List(), 1, 2, 3, 4, 5];

      final future = reader.readVideoPacket();
      controller.add(bytes.sublist(0, 4));
      controller.add(bytes.sublist(4, 14));
      controller.add(bytes.sublist(14));

      final packet = await future;
      expect(packet!.isConfig, isTrue);
      expect(packet.isKeyFrame, isFalse);
      expect(packet.data, [1, 2, 3, 4, 5]);
      await controller.close();
    });

    test('returns null when the stream ends early', () async {
      final controller = StreamController<List<int>>();
      final reader = ByteStreamReader(controller.stream);
      final future = reader.read(4);
      controller.add([1, 2]);
      await controller.close();
      expect(await future, isNull);
    });

    test('detects the legacy (3.x) stream header and flags', () async {
      final controller = StreamController<List<int>>();
      final reader = ByteStreamReader(controller.stream);
      final header =
          ByteData(12)
            ..setUint32(0, 0x68323634) // "h264"
            ..setUint32(4, 720)
            ..setUint32(8, 1600);
      final packet =
          ByteData(12)
            ..setUint32(0, 0x80000000) // config = bit 63
            ..setUint32(8, 2);
      controller.add([
        ...header.buffer.asUint8List(),
        ...packet.buffer.asUint8List(),
        7,
        8,
      ]);

      final h = (await reader.readStreamHeader())!;
      expect([h.width, h.height, h.sessionFormat], [720, 1600, false]);
      final p = (await reader.readVideoPacket())!;
      expect(p.isConfig, isTrue);
      expect(p.data, [7, 8]);
      await controller.close();
    });

    test('detects the session (5.x) stream header and flags', () async {
      final controller = StreamController<List<int>>();
      final reader = ByteStreamReader(controller.stream);
      final header =
          ByteData(16)
            ..setUint32(0, 0x68323634)
            ..setUint32(4, 0x80000000) // session marker
            ..setUint32(8, 720)
            ..setUint32(12, 1600);
      final config =
          ByteData(12)
            ..setUint32(0, 0x40000000) // config = bit 62
            ..setUint32(8, 1);
      final key =
          ByteData(12)
            ..setUint32(0, 0x20000000) // key frame = bit 61
            ..setUint32(8, 1);
      final resize =
          ByteData(12)
            ..setUint32(0, 0x80000000)
            ..setUint32(4, 1600)
            ..setUint32(8, 720);
      controller.add([
        ...header.buffer.asUint8List(),
        ...config.buffer.asUint8List(),
        1,
        ...key.buffer.asUint8List(),
        2,
        ...resize.buffer.asUint8List(),
      ]);

      final h = (await reader.readStreamHeader())!;
      expect([h.width, h.height, h.sessionFormat], [720, 1600, true]);
      final c = (await reader.readVideoPacket(sessionFormat: true))!;
      expect([c.isConfig, c.isKeyFrame], [true, false]);
      final k = (await reader.readVideoPacket(sessionFormat: true))!;
      expect([k.isConfig, k.isKeyFrame], [false, true]);
      final r = (await reader.readVideoPacket(sessionFormat: true))!;
      expect([r.isSession, r.sessionWidth, r.sessionHeight], [true, 1600, 720]);
      await controller.close();
    });
  });
}
