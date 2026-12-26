import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/bridge/server/runners/adb_installer.dart';
import 'package:thruwire/bridge/server/runners/host_platform.dart';
import 'package:thruwire/bridge/server/runners/process_runner.dart';
import 'package:thruwire/bridge/server/runners/tool_download.dart';
import 'package:thruwire/bridge/server/runners/tool_packages.dart';

/// Installs a made-up adb into a temporary folder. Nothing is downloaded and
/// nothing from the archive is run.
void main() {
  late Directory home;
  late HostPlatform host;
  late FakeProcessRunner runner;

  setUp(() {
    home = Directory.systemTemp.createTempSync('thruwire_adb_');
    // Real files are written, so the paths have to be of this system.
    host = HostPlatform(
      os: HostPlatform.current().os,
      environment: {'HOME': home.path, 'LOCALAPPDATA': home.path},
    );
    runner = FakeProcessRunner();
  });

  tearDown(() => home.deleteSync(recursive: true));

  final adbName = Platform.isWindows ? 'adb.exe' : 'adb';

  List<int> zip(Map<String, String> files, {int mode = 0x1ed}) {
    final archive = Archive();
    files.forEach((name, content) {
      archive.add(ArchiveFile.string(name, content)..mode = mode);
    });
    return ZipEncoder().encode(archive);
  }

  ToolPackage packageOf(
    List<int> bytes, {
    String url = 'https://example.test/tools.zip',
    String folder = 'platform-tools',
    List<String> parent = const [],
  }) => ToolPackage(
    version: '1',
    url: url,
    size: bytes.length,
    sha256: '${sha256.convert(bytes)}',
    folder: folder,
    parent: parent,
  );

  AdbInstaller installer(
    ToolPackage? package,
    List<int> served, {
    void Function()? onDownload,
  }) => AdbInstaller(
    host: host,
    processRunner: runner,
    packageFor: (_) => package,
    download: (url, target, {required expectedSize, onProgress}) async {
      onDownload?.call();
      expect('$url', package!.url);
      onProgress?.call(served.length ~/ 2);
      await target.writeAsBytes(served);
      onProgress?.call(served.length);
    },
  );

  /// Everything below the tools folder, as `a/b/c`.
  List<String> installed() {
    final dir = Directory(host.toolsDir);
    if (!dir.existsSync()) return [];
    return [
      for (final f in dir.listSync(recursive: true))
        if (f is File)
          f.path
              .substring(dir.path.length + 1)
              .replaceAll(Platform.pathSeparator, '/'),
    ]..sort();
  }

  Matcher failsWith(String text) => throwsA(
    isA<ToolInstallException>().having(
      (e) => e.message,
      'message',
      contains(text),
    ),
  );

  final good = {
    'platform-tools/$adbName': 'the adb program',
    'platform-tools/NOTICE.txt': 'licences',
  };

  test('installs, reports progress and leaves nothing else behind', () async {
    final bytes = zip(good);
    final progress = <(AdbInstallPhase, double?)>[];

    final path = await installer(
      packageOf(bytes),
      bytes,
    ).install(onProgress: (phase, p) => progress.add((phase, p)));

    expect(File(path).readAsStringSync(), 'the adb program');
    expect(installed(), [
      'platform-tools/NOTICE.txt',
      'platform-tools/$adbName',
    ]);
    expect(progress.first, (AdbInstallPhase.downloading, 0));
    expect(progress, contains((AdbInstallPhase.downloading, 1.0)));
    expect(progress.last, (AdbInstallPhase.installing, null));
    // Tried out before it was put in place.
    expect(runner.calls.single.arguments, ['version']);
    expect(runner.calls.single.executable, isNot(path));
    if (!Platform.isWindows) {
      expect(File(path).statSync().mode & 0x49, isNot(0), reason: 'executable');
    }
  });

  test('a .tar.gz from another folder works too', () async {
    // What macOS 10.15 gets.
    final tar =
        Archive()..add(
          ArchiveFile.string('scrcpy-x/$adbName', 'older adb')..mode = 0x1ed,
        );
    final bytes = GZipEncoder().encodeBytes(TarEncoder().encodeBytes(tar));

    await installer(
      packageOf(
        bytes,
        url: 'https://example.test/scrcpy-x.tar.gz',
        folder: 'scrcpy-x',
        parent: ['scrcpy'],
      ),
      bytes,
    ).install();

    expect(installed(), ['scrcpy/scrcpy-x/$adbName']);
  });

  test('a changed file is neither unpacked nor run', () async {
    final expected = zip(good);
    final served = zip({'platform-tools/$adbName': 'something else'});

    await expectLater(
      installer(packageOf(expected), served).install(),
      failsWith('not the expected one'),
    );
    expect(installed(), isEmpty);
    expect(runner.calls, isEmpty);
  });

  test('an adb that does not run is not installed', () async {
    runner.onRun(
      'version',
      (_) async => ProcessResult(1, 1, '', 'missing library'),
    );
    final bytes = zip(good);

    await expectLater(
      installer(packageOf(bytes), bytes).install(),
      failsWith('does not run on this computer: missing library'),
    );
    expect(installed(), isEmpty);
  });

  test('replaces an incomplete installation', () async {
    File(host.join(host.toolsDir, ['platform-tools', 'half.txt']))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('old');
    final bytes = zip(good);

    await installer(packageOf(bytes), bytes).install();

    expect(installed(), [
      'platform-tools/NOTICE.txt',
      'platform-tools/$adbName',
    ]);
  });

  test('a failed download can be tried again', () async {
    final bytes = zip(good);
    var fail = true;
    final it = installer(
      packageOf(bytes),
      bytes,
      onDownload: () {
        if (fail) throw const ToolInstallException('no network');
      },
    );

    await expectLater(it.install(), failsWith('no network'));
    expect(installed(), isEmpty);

    fail = false;
    await it.install();
    expect(installed(), isNotEmpty);
  });

  test('a folder that cannot be written is explained', () async {
    File(host.toolsDir).parent.createSync(recursive: true);
    File(host.toolsDir).writeAsStringSync('a file is in the way');
    final bytes = zip(good);

    await expectLater(
      installer(packageOf(bytes), bytes).install(),
      failsWith('Could not write to'),
    );
  });

  test('without a package it says how to install adb by hand', () async {
    final it = AdbInstaller(
      host: const HostPlatform(os: HostOs.linux, arch: 'arm64'),
      processRunner: runner,
    );
    expect(it.package, isNull);
    await expectLater(it.install(), failsWith('sudo apt install adb'));
  });

  group('unpackTool', () {
    Future<void> unpack(Archive archive) async {
      final file = File('${home.path}/x.zip')
        ..writeAsBytesSync(ZipEncoder().encode(archive));
      final out = Directory('${home.path}/out')..createSync();
      unpackTool(file.path, out.path);
    }

    for (final name in ['../evil', 'a/../../evil', '/evil', r'..\evil']) {
      test('refuses to write to $name', () async {
        await expectLater(
          unpack(Archive()..add(ArchiveFile.string(name, 'x'))),
          failsWith('Unsafe path'),
        );
        expect(File('${home.path}/evil').existsSync(), isFalse);
      });
    }

    test('skips links', () async {
      await unpack(
        Archive()
          ..add(ArchiveFile.symlink('link', '/etc/passwd'))
          ..add(ArchiveFile.string('file', 'x')),
      );
      expect(Directory('${home.path}/out').listSync(), hasLength(1));
    });
  });

  group('downloadTool', () {
    late HttpServer server;
    late File target;
    late FutureOr<void> Function(HttpResponse response) answer;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        await answer(req.response);
        await req.response.close().catchError((_) {});
      });
      target = File('${home.path}/download');
    });
    tearDown(() => server.close(force: true));

    Uri url() => Uri.parse('http://127.0.0.1:${server.port}/tool.zip');

    test('saves the file and reports progress', () async {
      final body = utf8.encode('x' * 50000);
      answer = (res) => res.add(body);
      final seen = <int>[];

      await downloadTool(
        url(),
        target,
        expectedSize: body.length,
        onProgress: seen.add,
      );

      expect(target.readAsBytesSync(), body);
      expect(seen.last, body.length);
    });

    test('an error page is not taken for the file', () async {
      answer = (res) {
        res.statusCode = HttpStatus.notFound;
        res.write('nope');
      };
      await expectLater(
        downloadTool(url(), target, expectedSize: 10),
        failsWith('HTTP 404'),
      );
    });

    test('stops a download that is too large', () async {
      answer = (res) => res.add(List.filled(5000, 0));
      await expectLater(
        downloadTool(url(), target, expectedSize: 100),
        failsWith('larger than expected'),
      );
    });

    test('no connection is explained', () async {
      final dead = url();
      await server.close(force: true);
      await expectLater(
        downloadTool(dead, target, expectedSize: 10),
        failsWith('Check your internet connection'),
      );
    });

    // The server speaks plain HTTP, so every attempt at TLS fails.
    test('without a secure connection the fallback is used', () async {
      final secure = url().replace(scheme: 'https');
      final calls = <(Uri, String, int)>[];
      await downloadTool(
        secure,
        target,
        expectedSize: 10,
        fallback: (url, file, {required expectedSize, onProgress}) async {
          calls.add((url, file.path, expectedSize));
          onProgress?.call(expectedSize);
        },
      );
      expect(calls, [(secure, target.path, 10)]);
    });

    test('the fallback is not used for other problems', () async {
      answer = (res) => res.statusCode = HttpStatus.notFound;
      await expectLater(
        downloadTool(
          url(),
          target,
          expectedSize: 10,
          fallback:
              (_, _, {required expectedSize, onProgress}) async =>
                  fail('fallback used'),
        ),
        failsWith('HTTP 404'),
      );
    });

    group('with curl', () {
      test('saves the file and reports progress', () async {
        final body = utf8.encode('x' * 50000);
        answer = (res) => res.add(body);
        final seen = <int>[];
        await downloadWithCurl(
          url(),
          target,
          expectedSize: body.length,
          onProgress: seen.add,
        );
        expect(target.readAsBytesSync(), body);
        expect(seen.last, body.length);
      });

      test('an error page is not taken for the file', () async {
        answer = (res) {
          res.statusCode = HttpStatus.notFound;
          res.write('nope');
        };
        await expectLater(
          downloadWithCurl(url(), target, expectedSize: 10),
          failsWith('HTTP 404'),
        );
      });

      test('stops a download that is too large', () async {
        answer = (res) => res.add(List.filled(5000, 0));
        await expectLater(
          downloadWithCurl(url(), target, expectedSize: 100),
          failsWith('larger than expected'),
        );
      });

      test('no connection is explained', () async {
        final dead = url();
        await server.close(force: true);
        await expectLater(
          downloadWithCurl(dead, target, expectedSize: 10),
          failsWith('Check your internet connection'),
        );
      });

      test(
        'a certificate problem is not called a missing connection',
        () async {
          await expectLater(
            downloadTool(
              url().replace(scheme: 'https'),
              target,
              expectedSize: 10,
            ),
            failsWith('secure connection'),
          );
        },
      );
    }, skip: _hasCurl() ? false : 'curl is not installed');
  });
}

bool _hasCurl() {
  try {
    return Process.runSync('curl', ['--version']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}
