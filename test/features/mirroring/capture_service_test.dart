import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/features/mirroring/capture_service.dart';
import 'package:thruwire/features/mirroring/services/capture_client.dart';
import 'package:thruwire/protocol/models/recording_info.dart';

class MockCaptureClient implements CaptureClient {
  Uri? lastScreenshotUri;
  Uri? lastRecordStartUri;
  Uri? lastRecordStopUri;

  Uint8List? mockScreenshotData = Uint8List.fromList([
    0x89,
    0x50,
    0x4E,
    0x47,
  ]); // PNG header
  bool mockRecordStartResult = true;

  /// Holds recording requests back until completed.
  Completer<void>? gate;
  Exception? recordStopError;
  Uint8List? mockRecordStopData = Uint8List.fromList([
    0x00,
    0x00,
    0x00,
    0x18,
    0x66,
    0x74,
    0x79,
    0x70,
  ]); // MP4 ftyp

  @override
  Future<Uint8List?> getScreenshot(Uri uri) async {
    lastScreenshotUri = uri;
    return mockScreenshotData;
  }

  @override
  Future<bool> startRecord(Uri uri) async {
    lastRecordStartUri = uri;
    await gate?.future;
    return mockRecordStartResult;
  }

  @override
  Future<Uint8List?> stopRecord(Uri uri) async {
    lastRecordStopUri = uri;
    await gate?.future;
    final error = recordStopError;
    if (error != null) throw error;
    return mockRecordStopData;
  }

  Map<String, dynamic>? mockPostJsonResult;
  Uri? lastPostJsonUri;
  Map<String, dynamic>? lastPostJsonBody;

  @override
  Future<Map<String, dynamic>?> postJson(
    Uri uri, [
    Map<String, dynamic>? body,
  ]) async {
    lastPostJsonUri = uri;
    lastPostJsonBody = body;
    return mockPostJsonResult;
  }

  @override
  Future<Map<String, dynamic>?> getJson(Uri uri) async {
    return null;
  }
}

void main() {
  group('CaptureService Tests (Phase 3)', () {
    late MockCaptureClient mockClient;
    late CaptureService service;

    setUp(() {
      mockClient = MockCaptureClient();
      service = CaptureService(client: mockClient);
    });

    tearDown(() {
      service.dispose();
    });

    test('takeScreenshot invokes endpoint and returns bytes', () async {
      expect(service.isTakingScreenshot.value, isFalse);

      final bytes = await service.takeScreenshot(serial: 'pixel-7');

      expect(bytes, isNotNull);
      expect(bytes!.length, 4);
      expect(
        mockClient.lastScreenshotUri.toString(),
        contains('/api/screenshot?serial=pixel-7'),
      );
      expect(service.isTakingScreenshot.value, isFalse);
    });

    RecordingPhase phase([String serial = 'dev-1']) =>
        service.recordingOf(serial).phase;

    RecordingInfo info(
      RecordingState state, {
      String serial = 'dev-1',
      DateTime? startedAt,
      Duration? limit,
    }) => RecordingInfo(
      serial: serial,
      state: state,
      startedAt: startedAt,
      limit: limit,
    );

    test('a recording goes through starting, recording and saving', () async {
      expect(phase(), RecordingPhase.idle);

      mockClient.gate = Completer();
      final starting = service.startRecording(
        serial: 'dev-1',
        bitRate: 4000000,
      );
      expect(phase(), RecordingPhase.starting);
      expect(
        mockClient.lastRecordStartUri.toString(),
        contains('/api/record/start?serial=dev-1&bitRate=4000000'),
      );
      mockClient.gate!.complete();
      expect(await starting, isTrue);
      expect(phase(), RecordingPhase.recording);

      mockClient.gate = Completer();
      final stopping = service.stopRecording(serial: 'dev-1');
      expect(phase(), RecordingPhase.saving);
      expect(
        mockClient.lastRecordStopUri.toString(),
        contains('/api/record/stop?serial=dev-1'),
      );
      mockClient.gate!.complete();
      expect(await stopping, hasLength(8));
      expect(phase(), RecordingPhase.idle);
    });

    test('a second request is refused while one is in flight', () async {
      mockClient.gate = Completer();
      final starting = service.startRecording(serial: 'dev-1');
      mockClient.lastRecordStartUri = null;
      expect(await service.startRecording(serial: 'dev-1'), isFalse);
      expect(await service.stopRecording(serial: 'dev-1'), isNull);
      expect(mockClient.lastRecordStartUri, isNull);
      expect(mockClient.lastRecordStopUri, isNull);
      mockClient.gate!.complete();
      expect(await starting, isTrue);
    });

    test('a failed start or stop leaves the device idle', () async {
      mockClient.mockRecordStartResult = false;
      expect(await service.startRecording(serial: 'dev-1'), isFalse);
      expect(phase(), RecordingPhase.idle);

      service.syncRecordings([info(RecordingState.recording)]);
      mockClient.recordStopError = const HttpException('no');
      await expectLater(
        service.stopRecording(serial: 'dev-1'),
        throwsA(isA<HttpException>()),
      );
      expect(phase(), RecordingPhase.idle);

      // Still running after all: the next status puts it back.
      service.syncRecordings([info(RecordingState.recording)]);
      expect(phase(), RecordingPhase.recording);
    });

    test('devices are recorded independently of each other', () async {
      await service.startRecording(serial: 'dev-1');
      await service.startRecording(serial: 'dev-2');
      await service.stopRecording(serial: 'dev-1');
      expect(phase('dev-1'), RecordingPhase.idle);
      expect(phase('dev-2'), RecordingPhase.recording);
    });

    test('only a running recording counts, and only while it runs', () {
      final startedAt = DateTime.now().subtract(const Duration(seconds: 65));
      const limit = Duration(minutes: 3);
      service.syncRecordings([
        info(RecordingState.recording, startedAt: startedAt, limit: limit),
      ]);
      expect(service.recordingOf('dev-1').elapsed.inSeconds, 65);
      expect(service.recordingOf('dev-1').limit, limit);

      service.syncRecordings([
        info(RecordingState.stopping, startedAt: startedAt),
      ]);
      expect(service.recordingOf('dev-1').elapsed, Duration.zero);
    });

    group('syncRecordings', () {
      test('adopts what the bridge reports', () {
        const phases = {
          RecordingState.starting: RecordingPhase.starting,
          RecordingState.recording: RecordingPhase.recording,
          RecordingState.stopping: RecordingPhase.saving,
          RecordingState.finished: RecordingPhase.saving,
          RecordingState.idle: RecordingPhase.idle,
        };
        phases.forEach((state, expected) {
          service.syncRecordings([info(state)]);
          expect(phase(), expected, reason: '$state');
        });
      });

      test('asks to collect a finished recording exactly once', () async {
        final finished = [
          info(RecordingState.finished),
          info(RecordingState.recording, serial: 'dev-2'),
        ];
        expect(service.syncRecordings(finished).finished, ['dev-1']);

        mockClient.gate = Completer();
        final collecting = service.stopRecording(serial: 'dev-1');
        expect(service.syncRecordings(finished).finished, isEmpty);
        mockClient.gate!.complete();
        expect(await collecting, isNotNull);
      });

      test('a recording that vanishes is lost', () {
        for (final state in [
          RecordingState.recording,
          RecordingState.finished,
        ]) {
          service.syncRecordings([info(state)]);
          expect(service.syncRecordings([]).lost, ['dev-1'], reason: '$state');
          expect(phase(), RecordingPhase.idle);
          expect(service.syncRecordings([]).lost, isEmpty);
        }
      });

      test('one that someone stopped, or that never started, is not', () async {
        for (final state in [
          RecordingState.stopping,
          RecordingState.starting,
        ]) {
          service.syncRecordings([info(state)]);
          expect(service.syncRecordings([]).lost, isEmpty, reason: '$state');
        }

        await service.startRecording(serial: 'dev-1');
        mockClient.gate = Completer();
        final stopping = service.stopRecording(serial: 'dev-1');
        expect(service.syncRecordings([]).lost, isEmpty);
        expect(phase(), RecordingPhase.saving, reason: 'still downloading');
        mockClient.gate!.complete();
        await stopping;
      });
    });

    test(
      'saveScreenshot and saveRecording generate properly formatted file exports',
      () async {
        final pngBytes = [1, 2, 3];
        final pngPath = await service.saveScreenshot(
          pngBytes,
          serial: 'device-1',
        );
        expect(pngPath, contains('screenshot_device-1_'));
        expect(pngPath, endsWith('.png'));

        final mp4Bytes = [4, 5, 6];
        final mp4Path = await service.saveRecording(
          mp4Bytes,
          serial: 'device-2',
        );
        expect(mp4Path, contains('screenrecord_device-2_'));
        expect(mp4Path, endsWith('.mp4'));
      },
    );

    test(
      'copyScreenshotToClipboard delegates PNG bytes to clipboard copier',
      () async {
        List<int>? copiedBytes;
        final copyService = CaptureService(
          client: mockClient,
          copyImage: (bytes) async {
            copiedBytes = bytes;
          },
        );
        addTearDown(copyService.dispose);

        final pngBytes = [0x89, 0x50, 0x4E, 0x47];
        await copyService.copyScreenshotToClipboard(pngBytes);

        expect(copiedBytes, equals(pngBytes));
      },
    );

    test('copyScreenshotToClipboard rejects empty bytes', () async {
      await expectLater(
        () => service.copyScreenshotToClipboard(const []),
        throwsArgumentError,
      );
    });
  });
}
