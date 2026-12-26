import 'dart:io';

import 'host_platform.dart';
import 'tool_packages.dart';

/// Resolves the adb binary path by checking environment variables, the system
/// PATH, standard SDK directories and the copies ThruWire installed itself.
///
/// Returns plain `adb` when there is none. Blocks while it runs `adb version`,
/// so never call it on the UI isolate.
String findAdbPath() => findInstalledAdb() ?? 'adb';

/// Like [findAdbPath], but null when this computer has no adb.
///
/// An adb the user installed always wins over ThruWire's own copy.
String? findInstalledAdb() =>
    locateAdb(HostPlatform.current(), exists: _isFile, runs: _runsUnlessBroken);

bool _isFile(String path) => File(path).existsSync();

final _runsUnlessBroken = rememberBroken(_runs, stateOf: _fileState);

/// Wraps [runs] so that a file that did not run is not started again until it
/// changes, that is until [stateOf] returns something else.
///
/// The bridge repeats the search every few seconds, and Windows may show an
/// error box each time a broken program is started. Commands without a state
/// (null) are always tried.
bool Function(String command) rememberBroken(
  bool Function(String command) runs, {
  required Object? Function(String command) stateOf,
}) {
  final broken = <String, Object>{};
  return (command) {
    final state = stateOf(command);
    if (state != null && broken[command] == state) return false;
    if (runs(command)) return true;
    if (state != null) broken[command] = state;
    return false;
  };
}

/// Changes when the file is replaced or gets other permissions. Null for a
/// bare command, which may be a different file each time.
Object? _fileState(String command) {
  if (!File(command).isAbsolute) return null;
  final stat = File(command).statSync();
  return (stat.changed, stat.modified, stat.size, stat.mode);
}

bool _runs(String command) {
  try {
    return Process.runSync(command, ['version']).exitCode == 0;
  } catch (_) {
    return false;
  }
}

/// The lookup rules behind [findInstalledAdb]. [exists] tells whether a file
/// is there, [runs] whether a file or a command on the PATH works.
///
/// One that is there but does not run (made for another processor, incomplete,
/// blocked) is passed over, or it would hide a working one and the offer to
/// install adb.
String? locateAdb(
  HostPlatform host, {
  required bool Function(String path) exists,
  required bool Function(String command) runs,
}) {
  bool works(String path) => exists(path) && runs(path);

  final override = host.env('ADB');
  if (override != null && works(override)) return override;

  if (runs('adb')) return 'adb';

  for (final path in adbCandidates(host)) {
    if (works(path)) return path;
  }
  return null;
}

/// Where adb may be on [host] besides the PATH, best first.
List<String> adbCandidates(HostPlatform host) {
  final home = host.env('HOME');
  final sdk = host.env('ANDROID_HOME') ?? host.env('ANDROID_SDK_ROOT');
  final adb = adbFileName(host);
  final google = adbPackageFor(host);
  final scrcpy = scrcpyPackageFor(host);

  return [
    if (host.isWindows)
      if (host.env('LOCALAPPDATA') case final localAppData?)
        '$localAppData\\Android\\sdk\\platform-tools\\adb.exe',
    if (host.os == HostOs.macos && home != null)
      '$home/Library/Android/sdk/platform-tools/adb',
    if (host.os == HostOs.linux && home != null)
      '$home/Android/Sdk/platform-tools/adb',

    // ANDROID_HOME / ANDROID_SDK_ROOT are common on CI and developer machines
    if (sdk != null) host.join(sdk, ['platform-tools', adb]),

    ...switch (host.os) {
      HostOs.windows => [
        r'C:\Android\platform-tools\adb.exe',
        ..._windowsPackageManagers(host),
      ],
      HostOs.macos => ['/opt/homebrew/bin/adb', '/usr/local/bin/adb'],
      HostOs.linux => ['/usr/bin/adb', '/usr/local/bin/adb', '/snap/bin/adb'],
      HostOs.other => const <String>[],
    },

    // Installed by ThruWire: its own download, then the one that comes with
    // the scrcpy package.
    if (google != null) google.installedPath(host, adb),
    if (scrcpy != null && scrcpy != google) scrcpy.installedPath(host, adb),
  ];
}

/// Where winget, Scoop and Chocolatey unpack adb.
///
/// They add it to the PATH, but a program that is already running keeps the
/// old PATH until it is restarted. These are the real files and not the
/// launchers Scoop and Chocolatey put on the PATH: those start adb as a second
/// process, which could stay behind when ThruWire stops the first.
List<String> _windowsPackageManagers(HostPlatform host) {
  const wingetAdb =
      r'WinGet\Packages'
      r'\Google.PlatformTools_Microsoft.Winget.Source_8wekyb3d8bbwe'
      r'\platform-tools\adb.exe';
  const scoopAdb = r'apps\adb\current\platform-tools\adb.exe';
  const chocolateyAdb = r'lib\adb\tools\platform-tools\adb.exe';

  final localAppData = host.env('LOCALAPPDATA');
  final programFiles = host.env('ProgramFiles');
  final programData = host.env('ProgramData');
  final profile = host.env('USERPROFILE');

  final scoop =
      host.env('SCOOP') ?? (profile == null ? null : '$profile\\scoop');
  final scoopGlobal =
      host.env('SCOOP_GLOBAL') ??
      (programData == null ? null : '$programData\\scoop');
  final chocolatey =
      host.env('ChocolateyInstall') ??
      (programData == null ? null : '$programData\\chocolatey');

  return [
    if (localAppData != null) '$localAppData\\Microsoft\\$wingetAdb',
    if (programFiles != null) '$programFiles\\$wingetAdb',
    if (scoop != null) '$scoop\\$scoopAdb',
    if (scoopGlobal != null) '$scoopGlobal\\$scoopAdb',
    if (chocolatey != null) '$chocolatey\\$chocolateyAdb',
  ];
}
