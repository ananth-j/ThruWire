import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/bridge/server/runners/host_platform.dart';
import 'package:thruwire/bridge/server/runners/scrcpy_resolver.dart';
import 'package:thruwire/bridge/server/runners/tool_packages.dart';

void main() {
  group('ScrcpyResolver Unit Tests', () {
    tearDown(() {
      ScrcpyResolver.executableOverride = null;
      ScrcpyResolver.installerOverride = null;
    });

    test('getLocalScrcpyDir resolves platform-specific path', () {
      final dir = ScrcpyResolver.getLocalScrcpyDir();
      expect(dir.path, isNotEmpty);
      expect(
        dir.path,
        anyOf(
          contains('${Platform.pathSeparator}scrcpy'),
          contains('/scrcpy'),
          contains(r'\scrcpy'),
        ),
      );
    });

    test(
      'getDownloadUrl returns official GitHub release asset for host OS',
      () {
        final url = ScrcpyResolver.getDownloadUrl();
        expect(url, isNotNull);
        expect(
          url,
          contains(
            'https://github.com/Genymobile/scrcpy/releases/download/v5.0.1/',
          ),
        );
        if (Platform.isWindows) {
          expect(url, endsWith('.zip'));
          expect(url, contains('win64'));
        } else if (Platform.isMacOS) {
          expect(url, endsWith('.tar.gz'));
          expect(url, contains('macos'));
        } else if (Platform.isLinux) {
          expect(url, endsWith('.tar.gz'));
          expect(url, contains('linux'));
        }
      },
    );

    test('findScrcpyExecutable returns executableOverride when provided', () {
      ScrcpyResolver.executableOverride = r'C:\custom\bin\scrcpy.exe';
      expect(
        ScrcpyResolver.findScrcpyExecutable(),
        r'C:\custom\bin\scrcpy.exe',
      );
    });

    test(
      'installScrcpy uses installerOverride and notifies progress',
      () async {
        final logs = <String>[];
        ScrcpyResolver.installerOverride = ({onStatus}) async {
          onStatus?.call('Downloading package...');
          onStatus?.call('Extracting files...');
          return {
            'status': 'ok',
            'version': 'v5.0.1',
            'path': r'C:\tools\scrcpy\scrcpy.exe',
          };
        };

        final res = await ScrcpyResolver.installScrcpy(
          onStatus: (msg) => logs.add(msg),
        );

        expect(res['status'], 'ok');
        expect(res['path'], r'C:\tools\scrcpy\scrcpy.exe');
        expect(logs, contains('Downloading package...'));
        expect(logs, contains('Extracting files...'));
      },
    );

    test('getDownloadUrl offers nothing for Linux on ARM', () {
      expect(
        ScrcpyResolver.getDownloadUrl(
          const HostPlatform(os: HostOs.linux, arch: 'arm64'),
        ),
        isNull,
      );
    });
  });

  group('downloads are checked', () {
    // SHA-256 of "official".
    const package = ToolPackage(
      version: '1',
      url: 'https://github.com/x/scrcpy.zip',
      size: 8,
      sha256:
          '6896191a14f6c66534bac457f50996b9330cd702cb6dbaae4c08d1d213e93d98',
      folder: 'scrcpy',
    );
    late Directory dir;
    late File target;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('thruwire_scrcpy_');
      target = File('${dir.path}/download');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    /// [served] maps a part of the URL to what that server sends.
    Future<String?> fetch(Map<String, String> served, List<String> asked) =>
        ScrcpyResolver.fetchVerified(
          package,
          target,
          fetch: (url, file) async {
            asked.add(url);
            final host = Uri.parse(url).host;
            if (!served.containsKey(host)) return false;
            file.writeAsStringSync(served[host]!);
            return true;
          },
        );

    test('the official file is accepted without asking the mirror', () async {
      final asked = <String>[];
      expect(await fetch({'github.com': 'official'}, asked), isNull);
      expect(asked, [package.url]);
      expect(target.readAsStringSync(), 'official');
    });

    test('the mirror helps out when GitHub cannot be reached', () async {
      expect(await fetch({'gh-proxy.com': 'official'}, []), isNull);
      expect(target.existsSync(), isTrue);
    });

    test('a file changed by the mirror is deleted', () async {
      expect(
        await fetch({'gh-proxy.com': 'tampered'}, []),
        contains('not the official one'),
      );
      expect(target.existsSync(), isFalse);
    });

    test('no connection at all is a different message', () async {
      expect(await fetch({}, []), contains('check your network'));
    });
  });

  group('scrcpy-server inside the macOS app', () {
    late Directory dir;
    late String executable;
    late File bundled;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('thruwire_app_');
      executable = '${dir.path}/ThruWire.app/Contents/MacOS/ThruWire';
      bundled = File(ScrcpyResolver.bundledServerPath(executable));
    });
    tearDown(() {
      ScrcpyResolver.executableOverride = null;
      dir.deleteSync(recursive: true);
    });

    test('is used first, with its own version', () {
      bundled
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('server');
      // Another scrcpy on this computer must not decide about the version.
      ScrcpyResolver.executableOverride = '/somewhere/else/scrcpy';

      final server = ScrcpyResolver.findScrcpyServer(appExecutable: executable);
      expect(
        bundled.path,
        '${dir.path}/ThruWire.app/Contents/Resources/scrcpy/scrcpy-server',
      );
      expect(server, bundled.path);
      expect(
        ScrcpyResolver.serverVersionFor(server!, appExecutable: executable),
        kScrcpyVersion,
      );
    });

    test('is not claimed when it is not there', () {
      expect(
        ScrcpyResolver.findScrcpyServer(appExecutable: executable),
        isNot(bundled.path),
      );
    });
  });
}
