import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'host_platform.dart';
import 'process_runner.dart';
import 'tool_download.dart';
import 'tool_packages.dart';

enum AdbInstallPhase { downloading, installing }

/// Downloads adb into ThruWire's own folder.
///
/// Nothing is put in place until it has the expected checksum and has been
/// seen to run, so a failed attempt leaves no half-installed adb behind.
class AdbInstaller {
  AdbInstaller({
    HostPlatform? host,
    this.processRunner = const RealProcessRunner(),
    this.download = downloadTool,
    ToolPackage? Function(HostPlatform host) packageFor = adbPackageFor,
  }) : _host = host,
       _packageFor = packageFor;

  static const String _stagingPrefix = '.adb_install_';
  static const Duration _firstRunTimeout = Duration(seconds: 20);

  final HostPlatform? _host;
  final ProcessRunner processRunner;
  final ToolDownloader download;
  final ToolPackage? Function(HostPlatform host) _packageFor;

  late final HostPlatform host = _host ?? HostPlatform.current();

  /// What [install] would download, or null when this computer has to get adb
  /// some other way (see [manualHint]).
  late final ToolPackage? package = _packageFor(host);

  /// How to get adb where there is nothing to download.
  String get manualHint =>
      host.os == HostOs.linux
          ? 'Google publishes no adb for this processor (${host.arch}). '
              'Install it with your package manager, for example: '
              'sudo apt install adb'
          : 'There is no adb download for this system. Install the Android '
              'platform-tools yourself.';

  /// Installs adb and returns its path. Throws [ToolInstallException] with a
  /// message for the user when that fails.
  ///
  /// [onProgress] gets a fraction from 0 to 1 while downloading and null once
  /// the length of the remaining work is not known.
  Future<String> install({
    void Function(AdbInstallPhase phase, double? progress)? onProgress,
  }) async {
    final package = this.package;
    if (package == null) throw ToolInstallException(manualHint);

    Directory? staging;
    try {
      final tools = Directory(host.toolsDir);
      await tools.create(recursive: true);
      await _removeLeftovers(tools);
      staging = await tools.createTemp(_stagingPrefix);

      onProgress?.call(AdbInstallPhase.downloading, 0);
      final archive = File(_join(staging.path, package.fileName));
      await download(
        Uri.parse(package.url),
        archive,
        expectedSize: package.size,
        onProgress:
            (received) => onProgress?.call(
              AdbInstallPhase.downloading,
              (received / package.size).clamp(0.0, 1.0),
            ),
      );

      onProgress?.call(AdbInstallPhase.installing, null);
      if (!await matchesChecksum(archive, package)) {
        throw const ToolInstallException(
          'The downloaded file is not the expected one, so it was deleted. '
          'Try again.',
        );
      }

      final unpacked = await staging.createTemp('unpacked_');
      await _unpack(archive.path, unpacked.path);
      final folder = Directory(_join(unpacked.path, package.folder));
      await _checkRuns(_join(folder.path, adbFileName(host)));
      await _moveIntoPlace(folder, package);
      return package.installedPath(host, adbFileName(host));
    } on ToolInstallException {
      rethrow;
    } on FileSystemException catch (e) {
      throw ToolInstallException(
        'Could not write to ${host.toolsDir}: '
        '${e.osError?.message ?? e.message}.',
      );
    } catch (e) {
      throw ToolInstallException('Could not install adb: $e');
    } finally {
      try {
        await staging?.delete(recursive: true);
      } catch (_) {
        // Removed by the next attempt.
      }
    }
  }

  static String _join(String a, String b) => '$a${Platform.pathSeparator}$b';

  // Static so that the closure captures two strings and not this object, which
  // cannot be sent to another isolate.
  static Future<void> _unpack(String archive, String destination) =>
      Isolate.run(() => unpackTool(archive, destination));

  /// Deletes what an attempt that was cut short (the app was closed) left.
  /// Recent folders are kept: another ThruWire may be installing right now.
  Future<void> _removeLeftovers(Directory tools) async {
    final cutoff = DateTime.now().subtract(const Duration(hours: 1));
    await for (final entry in tools.list(followLinks: false)) {
      final name = entry.path.split(Platform.pathSeparator).last;
      if (entry is! Directory || !name.startsWith(_stagingPrefix)) continue;
      try {
        if ((await entry.stat()).modified.isAfter(cutoff)) continue;
        await entry.delete(recursive: true);
      } catch (_) {
        // Not worth failing the installation for.
      }
    }
  }

  Future<void> _checkRuns(String adb) async {
    String problem;
    try {
      final res = await processRunner
          .run(adb, ['version'])
          .timeout(_firstRunTimeout);
      if (res.exitCode == 0) return;
      problem = res.stderr.toString().trim();
      if (problem.isEmpty) problem = 'exit code ${res.exitCode}';
    } on TimeoutException {
      problem = 'it did not answer';
    } on ProcessException catch (e) {
      problem = e.message;
    }
    throw ToolInstallException(
      'adb was downloaded but does not run on this computer: $problem',
    );
  }

  Future<void> _moveIntoPlace(Directory folder, ToolPackage package) async {
    final target = Directory(
      host.join(host.toolsDir, [...package.parent, package.folder]),
    );
    await target.parent.create(recursive: true);
    if (await target.exists()) {
      // Something incomplete, or this would not be running. Goes away with
      // the staging folder.
      await _rename(target, _join(folder.parent.path, 'replaced'));
    }
    await _rename(folder, target.path);
  }

  /// Windows refuses to move a folder while a virus scanner still reads the
  /// new files in it, which takes a moment.
  Future<void> _rename(Directory from, String to) async {
    for (var attempt = 1; ; attempt++) {
      try {
        await from.rename(to);
        return;
      } on FileSystemException {
        if (attempt == 5) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 200 * attempt));
      }
    }
  }
}
