import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/bridge/server/runners/host_platform.dart';
import 'package:thruwire/bridge/server/runners/tool_packages.dart';

void main() {
  const linux = HostPlatform(os: HostOs.linux);
  const linuxArm = HostPlatform(os: HostOs.linux, arch: 'arm64');
  const windows = HostPlatform(os: HostOs.windows);
  const windowsArm = HostPlatform(os: HostOs.windows, arch: 'arm64');
  const macIntel = HostPlatform(os: HostOs.macos, macosMajor: 11);
  const macArm = HostPlatform(os: HostOs.macos, arch: 'arm64', macosMajor: 26);
  const catalina = HostPlatform(os: HostOs.macos, macosMajor: 10);

  group('adb', () {
    test('comes from Google for each system', () {
      String? file(HostPlatform host) => adbPackageFor(host)?.fileName;
      expect(file(macIntel), 'platform-tools_r37.0.3-darwin.zip');
      expect(file(macArm), 'platform-tools_r37.0.3-darwin.zip');
      expect(file(windows), 'platform-tools_r37.0.3-win.zip');
      expect(file(windowsArm), 'platform-tools_r37.0.3-win.zip');
      expect(file(linux), 'platform-tools_r37.0.3-linux.zip');
    });

    test('macOS 10.15 gets the older one from the scrcpy package', () {
      expect(adbPackageFor(catalina), same(scrcpyPackageFor(catalina)));
    });

    test('there is none for Linux on ARM', () {
      expect(adbPackageFor(linuxArm), isNull);
      expect(adbPackageFor(const HostPlatform(os: HostOs.other)), isNull);
    });
  });

  group('scrcpy', () {
    test('matches the processor on macOS', () {
      expect(scrcpyPackageFor(macArm)!.url, contains('macos-aarch64'));
      expect(scrcpyPackageFor(macIntel)!.url, contains('macos-x86_64'));
    });

    test('has no build for Linux on ARM', () {
      // The app used to offer a link that does not exist.
      expect(scrcpyPackageFor(linuxArm), isNull);
      expect(scrcpyPackageFor(linux), isNotNull);
    });
  });

  test('every package is official, over TLS, and has a full checksum', () {
    final all = {
      for (final host in [linux, windows, macIntel, macArm, catalina]) ...[
        adbPackageFor(host)!,
        scrcpyPackageFor(host)!,
      ],
    };
    expect(all.length, 7);
    expect({for (final p in all) p.sha256}.length, all.length);
    for (final p in all) {
      expect(
        p.url,
        anyOf(
          startsWith('https://dl.google.com/android/repository/'),
          startsWith('https://github.com/Genymobile/scrcpy/releases/download/'),
        ),
      );
      expect(p.sha256, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(p.size, greaterThan(1000000));
    }
  });

  test('the scrcpy-server in the macOS app is the official one', () async {
    final file = File('macos/Runner/scrcpy/scrcpy-server');
    final digest = await sha256.bind(file.openRead()).first;
    expect('$digest', kScrcpyServerSha256);
    expect(File('macos/Runner/scrcpy/LICENSE').existsSync(), isTrue);
    expect(
      File('macos/Runner/scrcpy/README.md').readAsStringSync(),
      allOf(contains(kScrcpyVersion), contains(kScrcpyServerSha256)),
    );
  });

  group('HostPlatform', () {
    test('tools folder', () {
      String dir(HostOs os, Map<String, String> env) =>
          HostPlatform(os: os, environment: env).toolsDir;

      expect(
        dir(HostOs.windows, {'LOCALAPPDATA': r'C:\L', 'USERPROFILE': r'C:\U'}),
        r'C:\L\ThruWire\tools',
      );
      expect(
        dir(HostOs.windows, {'LOCALAPPDATA': '', 'USERPROFILE': r'C:\U'}),
        r'C:\U\.ThruWire\tools',
      );
      expect(
        dir(HostOs.macos, {'HOME': '/Users/me'}),
        '/Users/me/Library/Application Support/ThruWire/tools',
      );
      expect(
        dir(HostOs.linux, {'HOME': '/home/me'}),
        '/home/me/.local/share/ThruWire/tools',
      );
    });

    test('processor names', () {
      expect(HostPlatform.normalizeArch('aarch64\n'), 'arm64');
      expect(HostPlatform.normalizeArch('ARM64'), 'arm64');
      expect(HostPlatform.normalizeArch('AMD64'), 'x86_64');
      expect(HostPlatform.normalizeArch('armv7l'), 'armv7l');
    });

    test('macOS versions', () {
      expect(HostPlatform.parseMacosMajor('Version 10.15.7 (Build 19H2)'), 10);
      expect(HostPlatform.parseMacosMajor('Version 26.0 (Build 25A362)'), 26);
      expect(HostPlatform.parseMacosMajor('unknown'), isNull);
    });

    test('describes this computer', () {
      final host = HostPlatform.current();
      expect(host.os.name, Platform.operatingSystem);
      expect(host.separator, Platform.pathSeparator);
      expect(host.macosMajor, Platform.isMacOS ? greaterThan(9) : isNull);
    });
  });
}
