import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

/// Where exports are written instead of the Downloads folder, so that tests
/// never leave files in it.
@visibleForTesting
String? exportDirectoryOverride;

/// Writes [content] to the platform Downloads folder and returns the path
/// written to, falling back to the home directory if Downloads doesn't exist.
Future<String> exportLog(String content, String filename) async {
  final file = File('${_downloadsDir()}${Platform.pathSeparator}$filename');
  await file.writeAsString(content);
  return file.path;
}

/// Writes binary [bytes] to the platform Downloads folder and returns the path.
Future<String> exportBinary(List<int> bytes, String filename) async {
  final file = File('${_downloadsDir()}${Platform.pathSeparator}$filename');
  await file.writeAsBytes(bytes);
  return file.path;
}

/// Copies PNG image [bytes] to the system clipboard on desktop platforms.
Future<void> copyPngToClipboard(List<int> bytes) async {
  if (bytes.isEmpty) {
    throw ArgumentError.value(bytes, 'bytes', 'Image data is empty');
  }

  if (Platform.isLinux) {
    await _copyPngOnLinux(bytes);
    return;
  }

  final tempFile = File(
    '${Directory.systemTemp.path}${Platform.pathSeparator}thruwire_clip_${DateTime.now().microsecondsSinceEpoch}.png',
  );
  await tempFile.writeAsBytes(bytes, flush: true);

  try {
    if (Platform.isWindows) {
      await _runClipboardCommand(
        'powershell.exe',
        const [
          '-NoProfile',
          '-NonInteractive',
          '-STA',
          '-Command',
          r'''
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$bytes = [System.IO.File]::ReadAllBytes($env:THRUWIRE_CLIPBOARD_IMG)
$ms = New-Object System.IO.MemoryStream(,$bytes)
try {
  $img = [System.Drawing.Image]::FromStream($ms)
  try {
    [System.Windows.Forms.Clipboard]::SetImage($img)
  } finally {
    $img.Dispose()
  }
} finally {
  $ms.Dispose()
}
''',
        ],
        environment: {'THRUWIRE_CLIPBOARD_IMG': tempFile.path},
      );
      return;
    }

    if (Platform.isMacOS) {
      await _runClipboardCommand('osascript', [
        '-e',
        'on run argv',
        '-e',
        'set the clipboard to (read (POSIX file (item 1 of argv)) as «class PNGf»)',
        '-e',
        'end run',
        tempFile.path,
      ]);
      return;
    }

    throw UnsupportedError(
      'Image clipboard copy is only supported on Windows, macOS, and Linux.',
    );
  } finally {
    if (await tempFile.exists()) {
      try {
        await tempFile.delete();
      } catch (_) {}
    }
  }
}

Future<void> _copyPngOnLinux(List<int> bytes) async {
  final isWayland = Platform.environment['WAYLAND_DISPLAY']?.isNotEmpty == true;
  if (isWayland) {
    try {
      final process = await Process.start('wl-copy', ['--type', 'image/png']);
      process.stdin.add(bytes);
      await process.stdin.close();
      final exitCode = await process.exitCode;
      if (exitCode == 0) return;
    } catch (_) {
      // Fall back to xclip if wl-copy is unavailable or fails.
    }
  }

  final tempFile = File(
    '${Directory.systemTemp.path}${Platform.pathSeparator}thruwire_clip_${DateTime.now().microsecondsSinceEpoch}.png',
  );
  await tempFile.writeAsBytes(bytes, flush: true);
  try {
    final result = await Process.run('xclip', [
      '-selection',
      'clipboard',
      '-t',
      'image/png',
      '-i',
      tempFile.path,
    ]);
    if (result.exitCode == 0) return;
    throw Exception(
      'Failed to copy image to clipboard (xclip exit ${result.exitCode}): ${result.stderr}',
    );
  } on ProcessException {
    throw Exception(
      'Failed to copy image to clipboard. On Linux, install xclip (X11) or wl-copy (Wayland).',
    );
  } finally {
    if (await tempFile.exists()) {
      try {
        await tempFile.delete();
      } catch (_) {}
    }
  }
}

Future<void> _runClipboardCommand(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
}) async {
  final result = await Process.run(
    executable,
    arguments,
    environment: environment,
  );
  if (result.exitCode != 0) {
    final err = result.stderr.toString().trim();
    throw Exception(
      err.isNotEmpty
          ? 'Clipboard copy failed: $err'
          : 'Clipboard copy failed (exit code ${result.exitCode})',
    );
  }
}

String _downloadsDir() {
  final override = exportDirectoryOverride;
  if (override != null) return override;

  final home =
      Platform.isWindows
          ? (Platform.environment['USERPROFILE'] ?? '.')
          : (Platform.environment['HOME'] ?? '.');
  final downloads = '$home${Platform.pathSeparator}Downloads';
  return Directory(downloads).existsSync() ? downloads : home;
}
