import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/bridge/server/device_session.dart';
import 'package:thruwire/bridge/server/runners/process_runner.dart';
import 'package:thruwire/bridge/server/runners/scrcpy_resolver.dart';

/// Stopping a scrcpy recording must let scrcpy finish the MP4 itself.
///
/// On Windows Dart's `Process.kill` hard-terminates (the signal is ignored),
/// which leaves a file with no moov atom, so the Windows path stops the
/// scrcpy server on the device instead. These tests force each branch via
/// [DeviceSession]'s `isWindows` override so they run on any host OS.
void main() {
  const mp4Bytes = [0x00, 0x00, 0x00, 0x20, 0x66, 0x74, 0x79, 0x70];

  late FakeProcessRunner runner;
  late FakeProcess scrcpy;

  /// scrcpy server PIDs currently "running" on the fake device. 999 is a
  /// pre-existing session (e.g. a mirror) that a recording stop must not kill.
  late List<String> deviceServers;
  late List<List<String>> killCalls;
  late String recordPath;

  /// Simulates scrcpy finalising the file on the host and exiting.
  Future<void> finishRecording() async {
    await File(recordPath).writeAsBytes(mp4Bytes);
  }

  setUp(() {
    runner = FakeProcessRunner();
    deviceServers = ['999'];
    killCalls = [];
    ScrcpyResolver.executableOverride = 'scrcpy';

    // Native screenrecord crashes immediately, forcing the scrcpy fallback.
    runner.onStart('screenrecord', (_) async => FakeProcess(exitCode: 1));

    runner.onRun('pgrep', (_) async {
      return ProcessResult(1, 0, deviceServers.join('\n'), '');
    });
  });

  tearDown(() {
    ScrcpyResolver.executableOverride = null;
  });

  /// Registers the fake scrcpy client; [onKill] runs when the host process is
  /// signalled.
  void registerScrcpy({void Function(ProcessSignal)? onKill}) {
    scrcpy = FakeProcess(onKill: onKill);
    runner.onStart('scrcpy -s', (args) async {
      recordPath = args[args.indexOf('--record') + 1];
      deviceServers.addAll(['111', '222']); // this recording's server
      return scrcpy;
    });
  }

  DeviceSession newSession({required bool isWindows}) => DeviceSession(
    serial: 'dev-1',
    adbPath: 'adb',
    processRunner: runner,
    isWindows: isWindows,
  );

  test(
    'Windows: stops only this recording\'s device server, never hard-kills',
    () async {
      registerScrcpy();
      runner.onRun('shell kill', (args) async {
        killCalls.add(args);
        deviceServers.removeWhere(args.contains);
        await finishRecording();
        scrcpy.completeExit(2); // scrcpy exits non-zero when the server dies
        return ProcessResult(2, 0, '', '');
      });

      final session = newSession(isWindows: true);
      expect(await session.startRecording(), isTrue);
      expect(session.isRecording, isTrue);
      expect(
        session.recordingInfo.limit,
        isNull,
        reason: 'only screenrecord ends after 3 minutes',
      );

      final bytes = await session.stopRecording();

      expect(bytes, mp4Bytes);
      expect(killCalls, hasLength(1));
      expect(
        killCalls.single.skipWhile((a) => a != 'kill').skip(1).toSet(),
        {'111', '222'},
        reason: 'must kill this recording\'s server only, not mirror 999',
      );
      expect(deviceServers, ['999']);
      expect(scrcpy.isKilled, isFalse, reason: 'a hard kill breaks the MP4');
      await session.dispose();
    },
  );

  test(
    'macOS/Linux: stops scrcpy with SIGINT and does not touch the device',
    () async {
      registerScrcpy(
        onKill: (signal) {
          // scrcpy finalises the file when interrupted.
          File(recordPath).writeAsBytesSync(mp4Bytes);
        },
      );
      runner.onRun('shell kill', (args) async {
        killCalls.add(args);
        return ProcessResult(2, 0, '', '');
      });

      final session = newSession(isWindows: false);
      expect(await session.startRecording(), isTrue);

      final bytes = await session.stopRecording();

      expect(bytes, mp4Bytes);
      expect(scrcpy.lastSignal, ProcessSignal.sigint);
      expect(killCalls, isEmpty);
      await session.dispose();
    },
  );

  test(
    'Windows: force-kills as a last resort when no server can be found',
    () async {
      registerScrcpy();
      // The device reports no server for this recording.
      runner.onStart('scrcpy -s', (args) async {
        recordPath = args[args.indexOf('--record') + 1];
        return scrcpy;
      });
      runner.onRun('shell kill', (args) async {
        killCalls.add(args);
        return ProcessResult(2, 0, '', '');
      });

      final session = newSession(isWindows: true);
      expect(await session.startRecording(), isTrue);
      await session.stopRecording();

      expect(killCalls, isEmpty, reason: 'nothing to kill on the device');
      expect(scrcpy.isKilled, isTrue);
      await session.dispose();
    },
  );
}
