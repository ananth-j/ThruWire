import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/protocol/commands.dart';
import 'package:thruwire/protocol/messages.dart';
import 'package:thruwire/protocol/models/adb_status.dart';
import 'package:thruwire/protocol/models/device_info.dart';
import 'package:thruwire/protocol/models/log_entry.dart';
import 'package:thruwire/protocol/models/recording_info.dart';

void main() {
  group('BridgeMessage protocol decoding', () {
    test('parses history message', () {
      final msg = BridgeMessage.fromJson({
        'type': 'history',
        'lines': [
          {
            'seq': 1,
            'time': '10-04 12:00:00.000',
            'pid': 100,
            'tid': 101,
            'level': 'D',
            'tag': 'TestTag',
            'msg': 'History item',
          },
        ],
      });

      expect(msg, isA<HistoryMessage>());
      final history = msg as HistoryMessage;
      expect(history.lines.length, 1);
      expect(history.lines.first.tag, 'TestTag');
    });

    test('parses lines batch message', () {
      final msg = BridgeMessage.fromJson({
        'type': 'lines',
        'lines': [
          {
            'seq': 2,
            'time': '10-04 12:00:01.000',
            'pid': 200,
            'tid': 201,
            'level': 'E',
            'tag': 'ErrTag',
            'msg': 'Something failed',
          },
        ],
      });

      expect(msg, isA<LogBatchMessage>());
      final batch = msg as LogBatchMessage;
      expect(batch.lines.length, 1);
      expect(batch.lines.first.level, 'E');
    });

    test('parses clear message', () {
      final msg = BridgeMessage.fromJson({'type': 'clear'});
      expect(msg, isA<ClearMessage>());
    });

    test('parses status message with devices', () {
      final msg = BridgeMessage.fromJson({
        'type': 'status',
        'status': 'streaming',
        'package': 'com.example.app',
        'pid': 4321,
        'devices': [
          {'serial': 'DEVICE1', 'model': 'Pixel 7', 'authorized': true},
        ],
        'device': 'DEVICE1',
      });

      expect(msg, isA<StatusMessage>());
      final status = msg as StatusMessage;
      expect(status.status, 'streaming');
      expect(status.package, 'com.example.app');
      expect(status.pid, 4321);
      expect(status.devices.length, 1);
      expect(status.devices.first.serial, 'DEVICE1');
      expect(status.activeDevice, 'DEVICE1');
      expect(status.recordings, isNull, reason: 'not reported, so unknown');
    });
  });

  group('BridgeCommand serialization', () {
    test('FilterCommand toJson matches protocol specification', () {
      const cmd = FilterCommand('com.example.test');
      expect(cmd.toJson(), {'cmd': 'filter', 'package': 'com.example.test'});
    });

    test('FilterCommand.all sends the whole set', () {
      const cmd = FilterCommand.all(['com.a', 'com.b'], serial: 'dev-1');
      expect(cmd.toJson(), {
        'cmd': 'filter',
        'packages': ['com.a', 'com.b'],
        'serial': 'dev-1',
      });
    });

    test('ClearCommand toJson matches protocol specification', () {
      const cmd = ClearCommand();
      expect(cmd.toJson(), {'cmd': 'clear'});
    });

    test('RestartCommand toJson matches protocol specification', () {
      const cmd = RestartCommand();
      expect(cmd.toJson(), {'cmd': 'restart'});
    });

    test('DeviceCommand toJson matches protocol specification', () {
      const cmd = DeviceCommand('DEVICE_XYZ');
      expect(cmd.toJson(), {'cmd': 'device', 'serial': 'DEVICE_XYZ'});
    });
  });

  group('both ends share one format', () {
    // What one side writes, the other must read back unchanged.
    Map<String, dynamic> wire(Map<String, dynamic> json) =>
        jsonDecode(jsonEncode(json)) as Map<String, dynamic>;

    test('every message survives a round trip', () {
      const entry = LogEntry(
        seq: 7,
        time: '01-01 10:00:00.000',
        pid: 1,
        tid: 2,
        level: 'W',
        tag: 'Tag',
        msg: 'text',
        pkg: 'com.a',
      );
      final messages = <BridgeMessage>[
        const HandshakeMessage(protocolVersion: 1, serverVersion: '1.0.0'),
        const HistoryMessage([entry], serial: 'dev-1'),
        const LogBatchMessage([entry], serial: 'dev-1'),
        const ClearMessage(serial: 'dev-1'),
        const StatusMessage(
          status: 'adb not installed',
          devices: [
            DeviceInfo(
              serial: 'dev-1',
              authorized: false,
              state: kNoPermissionsState,
            ),
          ],
          adb: AdbStatus(
            AdbState.installing,
            canInstall: true,
            downloadSize: 17,
            progress: 0.25,
            message: 'note',
          ),
        ),
        StatusMessage(
          status: 'connected',
          package: 'com.a',
          pid: 1,
          packagePids: const {
            'dev-1': {'com.a': 1, 'com.b': null},
          },
          devices: const [DeviceInfo(serial: 'dev-1', model: 'Pixel')],
          activeDevice: 'dev-1',
          serial: 'dev-1',
          isRecording: true,
          recordings: [
            RecordingInfo(
              serial: 'dev-1',
              state: RecordingState.recording,
              startedAt: DateTime(2026, 1, 2, 3, 4, 5),
              limit: const Duration(minutes: 3),
            ),
            const RecordingInfo(
              serial: 'dev-2',
              state: RecordingState.starting,
            ),
          ],
        ),
      ];
      for (final message in messages) {
        final json = wire(message.toJson());
        final back = BridgeMessage.fromJson(json);
        expect(back.runtimeType, message.runtimeType);
        expect(wire(back.toJson()), json, reason: '${message.runtimeType}');
      }
    });

    test('adb status is optional and tolerant', () {
      StatusMessage parse(Map<String, dynamic> extra) =>
          BridgeMessage.fromJson({'type': 'status', 'status': 'x', ...extra})
              as StatusMessage;

      expect(parse({}).adb, isNull, reason: 'an older bridge');
      expect(
        parse({
          'adb': {'state': 'missing', 'canInstall': true},
        }).adb,
        const AdbStatus(AdbState.missing, canInstall: true),
      );
      expect(
        parse({
          'adb': {'state': 'from the future'},
        }).adb!.state,
        AdbState.ready,
      );
    });

    test('every command survives a round trip', () {
      const commands = <BridgeCommand>[
        HelloCommand(clientInfo: 'test', serial: 'dev-1'),
        FilterCommand('com.a', serial: 'dev-1'),
        FilterCommand(null),
        FilterCommand.all(['com.a', 'com.b'], serial: 'dev-1'),
        ClearCommand(serial: 'dev-1'),
        RestartCommand(serial: 'dev-1'),
        DeviceCommand('dev-1'),
        DeviceCommand(null),
        ScrcpyCommand(serial: 'dev-1'),
        InputCommand.tap(x: 1, y: 2, serial: 'dev-1'),
        InputCommand.swipe(x1: 1, y1: 2, x2: 3, y2: 4),
        InputCommand.key(keyCode: 4),
        InputCommand.text(text: 'hi'),
      ];
      for (final command in commands) {
        final json = wire(command.toJson());
        final back = BridgeCommand.fromJson(json);
        expect(back.runtimeType, command.runtimeType);
        expect(wire(back!.toJson()), json);
      }
    });

    test('unknown commands are null, incomplete input is detectable', () {
      expect(BridgeCommand.fromJson({'cmd': 'reboot'}), isNull);
      expect(
        InputCommand.fromJson({'action': 'tap', 'x': 1}).isComplete,
        false,
      );
      expect(InputCommand.fromJson({'action': 'fly'}).isKnownAction, false);
      // Query strings carry numbers as text.
      final tap = InputCommand.fromJson({'action': 'tap', 'x': '1', 'y': '2'});
      expect((tap.isComplete, tap.x, tap.y), (true, 1, 2));
    });
  });
}
