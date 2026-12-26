import 'dart:async';
import 'dart:io';

import 'package:archive/archive.dart';

/// Something went wrong that is worth telling the user in these words.
class ToolInstallException implements Exception {
  const ToolInstallException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Fetches [url] into [target], reporting the bytes received so far.
///
/// Gives up on servers that stop sending, and on ones that send more than
/// [expectedSize] bytes.
typedef ToolDownloader =
    Future<void> Function(
      Uri url,
      File target, {
      required int expectedSize,
      void Function(int received)? onProgress,
    });

const Duration _connectTimeout = Duration(seconds: 20);
const Duration _stallTimeout = Duration(seconds: 30);

/// The [ToolDownloader] used outside tests.
///
/// Uses [fallback] when no secure connection can be made. Windows downloads
/// root certificates the first time a program needs them, but Dart only sees
/// the ones that are already there, so on a new computer it may trust nobody.
/// The system's own downloader does not have that problem.
Future<void> downloadTool(
  Uri url,
  File target, {
  required int expectedSize,
  void Function(int received)? onProgress,
  ToolDownloader fallback = downloadWithCurl,
}) async {
  try {
    await _downloadWithDart(
      url,
      target,
      expectedSize: expectedSize,
      onProgress: onProgress,
    );
  } on TlsException {
    await fallback(
      url,
      target,
      expectedSize: expectedSize,
      onProgress: onProgress,
    );
  }
}

/// Throws a [TlsException] when there is no secure connection, and a
/// [ToolInstallException] for everything else.
Future<void> _downloadWithDart(
  Uri url,
  File target, {
  required int expectedSize,
  void Function(int received)? onProgress,
}) async {
  final client =
      HttpClient()
        ..findProxy = HttpClient.findProxyFromEnvironment
        ..connectionTimeout = _connectTimeout;
  IOSink? sink;
  try {
    final request = await client.getUrl(url);
    final response = await request.close().timeout(_stallTimeout);
    if (response.statusCode != HttpStatus.ok) {
      throw _httpError(url, '${response.statusCode}');
    }

    final out = sink = target.openWrite();
    var received = 0;
    await out.addStream(
      response.timeout(_stallTimeout).map((chunk) {
        received += chunk.length;
        if (received > expectedSize) {
          throw _tooLarge;
        }
        onProgress?.call(received);
        return chunk;
      }),
    );
    await out.flush();
  } on TimeoutException {
    throw _stalled(url);
  } on FileSystemException catch (e) {
    throw _notSaved(e.osError?.message ?? e.message);
  } on TlsException {
    rethrow;
  } on IOException {
    // No network, no DNS, a blocked port.
    throw _unreachable(url);
  } finally {
    client.close(force: true);
    try {
      await sink?.close();
    } catch (_) {
      // Already reported above.
    }
  }
}

/// Downloads with the `curl` that comes with Windows 10 and later, macOS and
/// most Linux systems.
///
/// It checks certificates like Dart does, just with the system's own rules.
Future<void> downloadWithCurl(
  Uri url,
  File target, {
  required int expectedSize,
  void Function(int received)? onProgress,
}) async {
  final Process curl;
  try {
    curl = await Process.start(Platform.isWindows ? 'curl.exe' : 'curl', [
      '--disable', // Ignore the user's .curlrc. Has to come first.
      '--silent',
      '--show-error',
      '--fail',
      '--location',
      '--connect-timeout', '${_connectTimeout.inSeconds}',
      // Give up after this long with less than 1 byte per second.
      '--speed-limit', '1',
      '--speed-time', '${_stallTimeout.inSeconds}',
      '--max-filesize', '$expectedSize',
      '--write-out', '%{http_code}',
      '--output', target.path,
      '$url',
    ]);
  } on ProcessException {
    throw _notSecure(url);
  }

  // curl only prints progress for people, so watch the file grow. Old versions
  // also ignore --max-filesize when the server does not announce the size.
  var tooLarge = false;
  void check() {
    final received = target.existsSync() ? target.lengthSync() : 0;
    if (received > expectedSize) {
      tooLarge = true;
      curl.kill();
    } else if (received > 0) {
      onProgress?.call(received);
    }
  }

  final watch = Timer.periodic(const Duration(milliseconds: 200), (_) {
    try {
      check();
    } on FileSystemException {
      // Busy right now; the next look will do.
    }
  });
  try {
    final (status, details, exitCode) =
        await (
          curl.stdout.transform(const SystemEncoding().decoder).join(),
          curl.stderr.transform(const SystemEncoding().decoder).join(),
          curl.exitCode,
        ).wait;
    if (exitCode == 0) check();
    if (tooLarge) throw _tooLarge;
    switch (exitCode) {
      case 0:
        return;
      case 5 || 6 || 7: // Proxy or host not found, no connection.
        throw _unreachable(url);
      case 22:
        throw _httpError(url, status.trim());
      case 23:
        throw _notSaved(details.trim());
      case 28:
        throw _stalled(url);
      case 63:
        throw _tooLarge;
      case 35 || 51 || 53 || 54 || 58 || 59 || 60 || 66 || 77 || 80 || 83 || 91:
        throw _notSecure(url);
      default:
        throw ToolInstallException(
          'The download from ${url.host} failed: ${details.trim()}',
        );
    }
  } on FileSystemException catch (e) {
    throw _notSaved(e.osError?.message ?? e.message);
  } finally {
    watch.cancel();
  }
}

const _tooLarge = ToolInstallException(
  'The download is larger than expected, so it was stopped.',
);

ToolInstallException _httpError(Uri url, String status) => ToolInstallException(
  '${url.host} answered with an error (HTTP $status). Try again later.',
);

ToolInstallException _stalled(Uri url) => ToolInstallException(
  'The connection to ${url.host} stopped responding. Try again.',
);

ToolInstallException _notSaved(String reason) =>
    ToolInstallException('Could not save the download: $reason.');

ToolInstallException _unreachable(Uri url) => ToolInstallException(
  'Could not reach ${url.host}. Check your internet connection and try again.',
);

ToolInstallException _notSecure(Uri url) => ToolInstallException(
  'Could not make a secure connection to ${url.host}. Check the date and time '
  'of this computer, and whether a proxy or virus scanner is in the way.',
);

/// Unpacks a `.zip` or `.tar.gz` into the existing folder [destination].
///
/// Blocks while it works; run it in its own isolate. Only regular files and
/// folders are created: links are skipped, and a name that would end up
/// outside [destination] fails the whole archive.
void unpackTool(String archivePath, String destination) {
  final bytes = File(archivePath).readAsBytesSync();
  final archive =
      archivePath.endsWith('.zip')
          ? ZipDecoder().decodeBytes(bytes)
          : TarDecoder().decodeBytes(GZipDecoder().decodeBytes(bytes));

  final executables = <String>[];
  for (final entry in archive) {
    final parts =
        entry.name.split(RegExp(r'[/\\]')).where((p) => p.isNotEmpty).toList();
    if (entry.name.startsWith('/') ||
        parts.any((p) => p == '..' || p.contains(':'))) {
      throw ToolInstallException('Unsafe path in archive: ${entry.name}');
    }
    if (parts.isEmpty || entry.isSymbolicLink) continue;

    final path = [destination, ...parts].join(Platform.pathSeparator);
    if (entry.isDirectory) {
      Directory(path).createSync(recursive: true);
      continue;
    }
    File(path)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(entry.readBytes() ?? const []);
    if (entry.unixPermissions & 0x49 != 0) executables.add(path); // any x bit
  }

  if (!Platform.isWindows && executables.isNotEmpty) {
    Process.runSync('chmod', ['755', ...executables]);
  }
}
