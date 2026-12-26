import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/bridge/bridge_manager.dart';
import 'package:thruwire/core/utils/export_io.dart';

/// Runs around every test file and keeps tests away from the real machine:
/// exports go to a temporary directory instead of the Downloads folder, and a
/// bridge started by accident finds no adb, so it cannot touch a real phone.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  final dir = Directory.systemTemp.createTempSync('thruwire_test_');
  exportDirectoryOverride = dir.path;
  embeddedBridgeAdbPath = '/nonexistent/adb-for-tests';
  tearDownAll(() => dir.deleteSync(recursive: true));
  await testMain();
}
