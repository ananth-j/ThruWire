import 'dart:io';

import 'package:crypto/crypto.dart';

import 'host_platform.dart';

/// One exact file ThruWire may download.
///
/// The checksum is part of the app, so a file that was changed on the server,
/// on a mirror or on the way is never unpacked or run. To move to another
/// version, change the URL, size and checksum together.
class ToolPackage {
  const ToolPackage({
    required this.version,
    required this.url,
    required this.size,
    required this.sha256,
    required this.folder,
    this.parent = const [],
  });

  final String version;
  final String url;

  /// Size of the download in bytes.
  final int size;
  final String sha256;

  /// The one top-level folder inside the archive.
  final String folder;

  /// Where [folder] goes, below [HostPlatform.toolsDir].
  final List<String> parent;

  String get fileName => url.split('/').last;

  /// Full path of [file] once this package is installed on [host].
  String installedPath(HostPlatform host, String file) =>
      host.join(host.toolsDir, [...parent, folder, file]);
}

/// Whether [file] is exactly the one [package] describes.
Future<bool> matchesChecksum(File file, ToolPackage package) async =>
    (await sha256.bind(file.openRead()).first).toString() == package.sha256;

String adbFileName(HostPlatform host) => host.isWindows ? 'adb.exe' : 'adb';

// ------------------------------------------------------------ platform-tools

const String kPlatformToolsVersion = '37.0.3';
const String _googleBase =
    'https://dl.google.com/android/repository/platform-tools_r$kPlatformToolsVersion';

/// Google's platform-tools, which contain adb.
const Map<HostOs, ToolPackage> kPlatformTools = {
  HostOs.macos: ToolPackage(
    version: kPlatformToolsVersion,
    url: '$_googleBase-darwin.zip',
    size: 16597626,
    sha256: 'df21339b9371fef9b19264404338dc686f59a88a1dce634b963da344909001d6',
    folder: 'platform-tools',
  ),
  HostOs.windows: ToolPackage(
    version: kPlatformToolsVersion,
    url: '$_googleBase-win.zip',
    size: 8188601,
    sha256: '89d108360a3bf2924d3bea837239edaccc22fd6ff5befd3787c4348a9fe4f09d',
    folder: 'platform-tools',
  ),
  HostOs.linux: ToolPackage(
    version: kPlatformToolsVersion,
    url: '$_googleBase-linux.zip',
    size: 9571024,
    sha256: '214548146cadb2ca3508143d8a1d4be4c59de5bb837253e3ede89ed74cf450d1',
    folder: 'platform-tools',
  ),
};

/// What to download to get adb on [host], or null when nobody publishes one.
ToolPackage? adbPackageFor(HostPlatform host) {
  switch (host.os) {
    case HostOs.macos:
      // Google's current adb needs macOS 11. The scrcpy package contains one
      // that still runs on Catalina.
      final major = host.macosMajor;
      if (major != null && major < 11) return scrcpyPackageFor(host);
      return kPlatformTools[HostOs.macos];
    case HostOs.windows:
      return kPlatformTools[HostOs.windows]; // also runs on ARM, emulated
    case HostOs.linux:
      return host.arch == 'x86_64' ? kPlatformTools[HostOs.linux] : null;
    case HostOs.other:
      return null;
  }
}

// -------------------------------------------------------------------- scrcpy

const String kScrcpyVersion = '5.0.1';
const String _scrcpyBase =
    'https://github.com/Genymobile/scrcpy/releases/download/v$kScrcpyVersion';

/// Checksum of the `scrcpy-server` file inside the macOS app, as published
/// with scrcpy [kScrcpyVersion].
const String kScrcpyServerSha256 =
    '764eb6f79811d5211fe9df341120882ba9994c7a61b897d7bf3fb662e53bc536';

const ToolPackage _scrcpyWindows = ToolPackage(
  version: kScrcpyVersion,
  url: '$_scrcpyBase/scrcpy-win64-v$kScrcpyVersion.zip',
  size: 11264634,
  sha256: 'b12a2c4ee8be317422451fc7dcf8ee20a71b5ea7ef9ad73ddd825a25316227a5',
  folder: 'scrcpy-win64-v$kScrcpyVersion',
  parent: ['scrcpy'],
);

const ToolPackage _scrcpyLinux = ToolPackage(
  version: kScrcpyVersion,
  url: '$_scrcpyBase/scrcpy-linux-x86_64-v$kScrcpyVersion.tar.gz',
  size: 17883742,
  sha256: '9f969d30cc574816077edecda65719c1c70b0aee1df1ba5fa00779ac07b8fd6e',
  folder: 'scrcpy-linux-x86_64-v$kScrcpyVersion',
  parent: ['scrcpy'],
);

const ToolPackage _scrcpyMacArm = ToolPackage(
  version: kScrcpyVersion,
  url: '$_scrcpyBase/scrcpy-macos-aarch64-v$kScrcpyVersion.tar.gz',
  size: 12565912,
  sha256: '33611e51977a8289e2e124b220f727895181ef2eb9060e0987a4dc2db9cf0d6b',
  folder: 'scrcpy-macos-aarch64-v$kScrcpyVersion',
  parent: ['scrcpy'],
);

const ToolPackage _scrcpyMacIntel = ToolPackage(
  version: kScrcpyVersion,
  url: '$_scrcpyBase/scrcpy-macos-x86_64-v$kScrcpyVersion.tar.gz',
  size: 13478118,
  sha256: '31a5467a9e907f162b093267cbbab1276b15c6e709c2ea8159566a8d165beb50',
  folder: 'scrcpy-macos-x86_64-v$kScrcpyVersion',
  parent: ['scrcpy'],
);

/// The official scrcpy release for [host], or null when there is none (scrcpy
/// publishes no Linux build for anything but x86_64).
ToolPackage? scrcpyPackageFor(HostPlatform host) => switch (host.os) {
  HostOs.windows => _scrcpyWindows, // also runs on ARM, emulated
  HostOs.macos => host.arch == 'arm64' ? _scrcpyMacArm : _scrcpyMacIntel,
  HostOs.linux => host.arch == 'x86_64' ? _scrcpyLinux : null,
  HostOs.other => null,
};
