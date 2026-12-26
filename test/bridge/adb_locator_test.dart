import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/bridge/server/runners/adb_locator.dart';
import 'package:thruwire/bridge/server/runners/host_platform.dart';

/// Where adb is looked for on each system. The systems are described, not
/// detected, so all of this runs anywhere.
void main() {
  const mac = HostPlatform(
    os: HostOs.macos,
    arch: 'arm64',
    macosMajor: 15,
    environment: {'HOME': '/Users/me'},
  );
  const windows = HostPlatform(
    os: HostOs.windows,
    environment: {'LOCALAPPDATA': r'C:\Users\me\AppData\Local'},
  );
  const linux = HostPlatform(
    os: HostOs.linux,
    environment: {'HOME': '/home/me'},
  );

  String? find(
    HostPlatform host, {
    Set<String> files = const {},
    Set<String> broken = const {},
    bool onPath = false,
  }) => locateAdb(
    host,
    exists: {...files, ...broken}.contains,
    runs: (command) => command == 'adb' ? onPath : files.contains(command),
  );

  test('nothing installed is null, not a guess', () {
    for (final host in [mac, windows, linux]) {
      expect(find(host), isNull, reason: '${host.os}');
    }
  });

  test('ADB wins, but only when that file exists', () {
    const host = HostPlatform(
      os: HostOs.linux,
      environment: {'HOME': '/home/me', 'ADB': '/opt/adb'},
    );
    expect(find(host, files: {'/opt/adb'}, onPath: true), '/opt/adb');
    expect(find(host, onPath: true), 'adb');
  });

  test('an adb that does not run is passed over', () {
    const host = HostPlatform(
      os: HostOs.linux,
      environment: {'HOME': '/home/me', 'ADB': '/opt/adb'},
    );
    const sdk = '/home/me/Android/Sdk/platform-tools/adb';
    const own = '/home/me/.local/share/ThruWire/tools/platform-tools/adb';

    expect(find(host, broken: {'/opt/adb'}, onPath: true), 'adb');
    expect(find(host, broken: {'/opt/adb', sdk}, files: {own}), own);
    // Null is what makes the app offer to install one.
    expect(find(host, broken: {'/opt/adb', sdk, own}), isNull);
  });

  group('rememberBroken', () {
    test('starts a broken file again only after it changed', () {
      final started = <String>[];
      var works = false;
      Object state = 1;
      final runs = rememberBroken((command) {
        started.add(command);
        return works;
      }, stateOf: (_) => state);

      expect(runs('/a/adb'), isFalse);
      expect(runs('/a/adb'), isFalse);
      expect(started, ['/a/adb']);

      works = true;
      state = 2;
      expect(runs('/a/adb'), isTrue);
      expect(started, ['/a/adb', '/a/adb']);
    });

    test('keeps files apart', () {
      final runs = rememberBroken((c) => c == '/good', stateOf: (_) => 1);
      expect(runs('/bad'), isFalse);
      expect(runs('/good'), isTrue);
    });

    test('always tries a command on the PATH, which may turn up later', () {
      var installed = false;
      final runs = rememberBroken((_) => installed, stateOf: (_) => null);
      expect(runs('adb'), isFalse);
      installed = true;
      expect(runs('adb'), isTrue);
    });
  });

  test('ANDROID_HOME and ANDROID_SDK_ROOT are used', () {
    const win = HostPlatform(
      os: HostOs.windows,
      environment: {'ANDROID_HOME': r'D:\sdk'},
    );
    const lin = HostPlatform(
      os: HostOs.linux,
      environment: {'ANDROID_HOME': '', 'ANDROID_SDK_ROOT': '/sdk'},
    );
    const winAdb = r'D:\sdk\platform-tools\adb.exe';
    expect(find(win, files: {winAdb}), winAdb);
    expect(
      find(lin, files: {'/sdk/platform-tools/adb'}),
      '/sdk/platform-tools/adb',
    );
  });

  final cases = <(String, HostPlatform, String sdk, String own, String scrcpy)>[
    (
      'macOS',
      mac,
      '/Users/me/Library/Android/sdk/platform-tools/adb',
      '/Users/me/Library/Application Support/ThruWire/tools/platform-tools/adb',
      '/Users/me/Library/Application Support/ThruWire/tools/scrcpy/'
          'scrcpy-macos-aarch64-v5.0.1/adb',
    ),
    (
      'Windows',
      windows,
      r'C:\Users\me\AppData\Local\Android\sdk\platform-tools\adb.exe',
      r'C:\Users\me\AppData\Local\ThruWire\tools\platform-tools\adb.exe',
      r'C:\Users\me\AppData\Local\ThruWire\tools\scrcpy'
          r'\scrcpy-win64-v5.0.1\adb.exe',
    ),
    (
      'Linux',
      linux,
      '/home/me/Android/Sdk/platform-tools/adb',
      '/home/me/.local/share/ThruWire/tools/platform-tools/adb',
      '/home/me/.local/share/ThruWire/tools/scrcpy/'
          'scrcpy-linux-x86_64-v5.0.1/adb',
    ),
  ];
  for (final (name, host, sdk, own, scrcpy) in cases) {
    test('$name: the user\'s adb, then ThruWire\'s, then scrcpy\'s', () {
      expect(find(host, files: {sdk, own, scrcpy}, onPath: true), 'adb');
      expect(find(host, files: {sdk, own, scrcpy}), sdk);
      expect(find(host, files: {own, scrcpy}), own);
      expect(find(host, files: {scrcpy}), scrcpy);
    });
  }

  test('macOS finds Homebrew, which Finder leaves off the PATH', () {
    expect(
      find(mac, files: {'/opt/homebrew/bin/adb'}),
      '/opt/homebrew/bin/adb',
    );
  });

  group('Windows package managers', () {
    const plain = {
      'LOCALAPPDATA': r'C:\Users\me\AppData\Local',
      'USERPROFILE': r'C:\Users\me',
      'ProgramData': r'C:\ProgramData',
      'ProgramFiles': r'C:\Program Files',
    };
    const winget =
        r'WinGet\Packages'
        r'\Google.PlatformTools_Microsoft.Winget.Source_8wekyb3d8bbwe'
        r'\platform-tools\adb.exe';
    const scoop = r'apps\adb\current\platform-tools\adb.exe';
    const choco = r'lib\adb\tools\platform-tools\adb.exe';

    final cases = <(String, Map<String, String> extra, String path)>[
      ('winget', {}, 'C:\\Users\\me\\AppData\\Local\\Microsoft\\$winget'),
      ('winget for all users', {}, 'C:\\Program Files\\$winget'),
      ('Scoop', {}, 'C:\\Users\\me\\scoop\\$scoop'),
      ('Scoop, moved', {'SCOOP': r'D:\scoop'}, 'D:\\scoop\\$scoop'),
      ('Scoop for all users', {}, 'C:\\ProgramData\\scoop\\$scoop'),
      (
        'Scoop for all users, moved',
        {'SCOOP_GLOBAL': r'D:\all'},
        'D:\\all\\$scoop',
      ),
      ('Chocolatey', {}, 'C:\\ProgramData\\chocolatey\\$choco'),
      (
        'Chocolatey, moved',
        {'ChocolateyInstall': r'D:\choco'},
        'D:\\choco\\$choco',
      ),
    ];
    for (final (name, extra, path) in cases) {
      test('$name is found although the PATH is still the old one', () {
        final host = HostPlatform(
          os: HostOs.windows,
          environment: {...plain, ...extra},
        );
        const own =
            r'C:\Users\me\AppData\Local\ThruWire\tools\platform-tools\adb.exe';
        expect(find(host, files: {path, own}), path);
      });
    }
  });

  test('Linux on ARM still finds an adb from the package manager', () {
    const host = HostPlatform(
      os: HostOs.linux,
      arch: 'arm64',
      environment: {'HOME': '/home/pi'},
    );
    expect(find(host, files: {'/usr/bin/adb'}), '/usr/bin/adb');
    expect(find(host), isNull);
  });
}
