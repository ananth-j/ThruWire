import 'dart:io';

enum HostOs { macos, windows, linux, other }

/// The computer ThruWire runs on, as far as finding and installing tools is
/// concerned.
///
/// Passed in instead of read from [Platform] so that the rules for every
/// system can be tested on any of them.
class HostPlatform {
  const HostPlatform({
    required this.os,
    this.arch = 'x86_64',
    this.environment = const {},
    this.macosMajor,
  });

  final HostOs os;

  /// `x86_64`, `arm64`, or whatever else `uname -m` prints.
  final String arch;
  final Map<String, String> environment;

  /// First number of the macOS version (10 for Catalina); null elsewhere.
  final int? macosMajor;

  static HostPlatform? _current;

  /// Describes this computer. Runs `uname` the first time and waits for it, so
  /// never call it on the UI isolate.
  static HostPlatform current() =>
      _current ??= HostPlatform(
        os:
            Platform.isMacOS
                ? HostOs.macos
                : Platform.isWindows
                ? HostOs.windows
                : Platform.isLinux
                ? HostOs.linux
                : HostOs.other,
        arch: _currentArch(),
        environment: Platform.environment,
        macosMajor:
            Platform.isMacOS
                ? parseMacosMajor(Platform.operatingSystemVersion)
                : null,
      );

  static String _currentArch() {
    if (Platform.isWindows) {
      return normalizeArch(
        Platform.environment['PROCESSOR_ARCHITECTURE'] ?? '',
      );
    }
    try {
      final res = Process.runSync('uname', ['-m']);
      if (res.exitCode == 0) return normalizeArch(res.stdout.toString());
    } catch (_) {}
    return 'x86_64';
  }

  /// Folds the different names of the two common CPU types into one each.
  static String normalizeArch(String raw) {
    final arch = raw.trim().toLowerCase();
    return switch (arch) {
      '' || 'x86_64' || 'amd64' || 'x64' => 'x86_64',
      'arm64' || 'aarch64' => 'arm64',
      _ => arch,
    };
  }

  /// `Version 10.15.7 (Build 19H2)` -> 10.
  static int? parseMacosMajor(String version) =>
      int.tryParse(RegExp(r'\d+').firstMatch(version)?.group(0) ?? '');

  bool get isWindows => os == HostOs.windows;

  String get separator => isWindows ? r'\' : '/';

  String join(String base, List<String> parts) =>
      [base, ...parts].join(separator);

  /// A non-empty environment variable, or null.
  String? env(String name) {
    final value = environment[name];
    return value == null || value.isEmpty ? null : value;
  }

  /// The user's folder for tools ThruWire downloads. Needs no admin rights.
  String get toolsDir {
    switch (os) {
      case HostOs.windows:
        final localApp = env('LOCALAPPDATA');
        return localApp != null
            ? '$localApp\\ThruWire\\tools'
            : '${env('USERPROFILE') ?? '.'}\\.ThruWire\\tools';
      case HostOs.macos:
        return '${env('HOME') ?? '.'}/Library/Application Support/ThruWire/tools';
      case HostOs.linux:
      case HostOs.other:
        return '${env('HOME') ?? '.'}/.local/share/ThruWire/tools';
    }
  }
}
