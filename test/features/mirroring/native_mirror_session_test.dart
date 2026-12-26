import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/features/mirroring/services/native_mirror_session.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('adb and scrcpy are not looked up on the UI isolate', () async {
    // The lookup probes files and waits for processes. Overrides only apply to
    // this isolate, so they see it exactly when it runs here.
    final probedHere = <String>[];
    T record<T>(String path, T Function() create) {
      probedHere.add(path);
      return Zone.root.run(create);
    }

    await IOOverrides.runZoned(
      () => expectLater(
        NativeMirrorSession(serial: 'none').start(),
        // Without the native plugin it cannot get past the lookup. Which of
        // the two it is depends on whether this machine has scrcpy.
        throwsA(
          anyOf(
            isA<MissingPluginException>(),
            isA<NativeMirrorException>().having(
              (e) => e.notInstalled,
              'notInstalled',
              isTrue,
            ),
          ),
        ),
      ),
      createFile: (path) => record(path, () => File(path)),
      createDirectory: (path) => record(path, () => Directory(path)),
    );
    expect(probedHere, isEmpty);
  });
}
