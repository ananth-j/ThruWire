import 'dart:async';

import 'package:thruwire/bridge/server/runners/adb_installer.dart';
import 'package:thruwire/bridge/server/runners/host_platform.dart';
import 'package:thruwire/bridge/server/runners/tool_download.dart';

/// An [AdbInstaller] that only pretends, so that no test downloads anything.
class FakeAdbInstaller extends AdbInstaller {
  FakeAdbInstaller({super.host = const HostPlatform(os: HostOs.linux)});

  static const String path = '/tools/platform-tools/adb';

  int installs = 0;

  /// When set, [install] fails with this message.
  String? error;

  /// When set, [install] stops halfway until it completes.
  Completer<void>? gate;

  @override
  Future<String> install({
    void Function(AdbInstallPhase phase, double? progress)? onProgress,
  }) async {
    installs++;
    onProgress?.call(AdbInstallPhase.downloading, 0.5);
    await gate?.future;
    if (error != null) throw ToolInstallException(error!);
    onProgress?.call(AdbInstallPhase.installing, null);
    return path;
  }
}
