import 'dart:async';
import 'dart:io';

/// Resolves, downloads, and manages standalone scrcpy installations.
class ScrcpyResolver {
  static const String version = 'v5.0.1';

  /// Resolves the local tools directory for ThruWire dependencies.
  static Directory getLocalScrcpyDir() {
    String basePath;
    if (Platform.isWindows) {
      final localApp = Platform.environment['LOCALAPPDATA'];
      basePath =
          localApp != null && localApp.isNotEmpty
              ? '$localApp\\ThruWire\\tools\\scrcpy'
              : '${Platform.environment['USERPROFILE'] ?? '.'}\\.ThruWire\\tools\\scrcpy';
    } else if (Platform.isMacOS) {
      final home = Platform.environment['HOME'] ?? '.';
      basePath = '$home/Library/Application Support/ThruWire/tools/scrcpy';
    } else {
      final home = Platform.environment['HOME'] ?? '.';
      basePath = '$home/.local/share/ThruWire/tools/scrcpy';
    }
    return Directory(basePath);
  }

  /// Optional override for testing or custom binary path.
  static String? executableOverride;

  /// Optional hook for overriding installer during tests.
  static Future<Map<String, dynamic>> Function({
    void Function(String msg)? onStatus,
  })?
  installerOverride;

  /// Locates the scrcpy binary on the host system.
  /// Checks SCRCPY env var, ThruWire local tools directory, system PATH,
  /// and common package manager locations (WinGet, Scoop, Homebrew, etc.).
  static String? findScrcpyExecutable() {
    if (executableOverride != null) {
      return executableOverride!.isEmpty ? null : executableOverride;
    }

    // 1. Environment variable override
    final env = Platform.environment['SCRCPY'];
    if (env != null && env.isNotEmpty && File(env).existsSync()) {
      return env;
    }

    // 2. Local ThruWire tools directory
    final localDir = getLocalScrcpyDir();
    if (localDir.existsSync()) {
      final binaryName = Platform.isWindows ? 'scrcpy.exe' : 'scrcpy';
      // Check direct child
      final direct = File(
        '${localDir.path}${Platform.pathSeparator}$binaryName',
      );
      if (direct.existsSync()) return direct.path;

      // Check subdirectories (e.g. scrcpy-win64-v5.0.1/scrcpy.exe)
      try {
        for (final ent in localDir.listSync(recursive: true)) {
          if (ent is File &&
              ent.path.toLowerCase().endsWith(
                Platform.pathSeparator + binaryName,
              )) {
            return ent.path;
          }
        }
      } catch (_) {}
    }

    // 3. System PATH check
    try {
      final cmd = Platform.isWindows ? 'where.exe' : 'which';
      final res = Process.runSync(cmd, ['scrcpy']);
      if (res.exitCode == 0) {
        final lines = res.stdout.toString().split(RegExp(r'[\r\n]+'));
        final valid = lines.firstWhere(
          (l) => l.trim().isNotEmpty,
          orElse: () => '',
        );
        if (valid.isNotEmpty && File(valid).existsSync()) {
          return valid;
        }
        return 'scrcpy';
      }
    } catch (_) {}

    // 4. Platform-specific standard locations
    if (Platform.isWindows) {
      for (final p in [
        r'C:\scrcpy\scrcpy.exe',
        r'C:\Program Files\scrcpy\scrcpy.exe',
        r'C:\ProgramData\chocolatey\bin\scrcpy.exe',
      ]) {
        if (File(p).existsSync()) return p;
      }

      // Check WinGet packages directory
      final localApp = Platform.environment['LOCALAPPDATA'];
      if (localApp != null && localApp.isNotEmpty) {
        final wingetDir = Directory('$localApp\\Microsoft\\WinGet\\Packages');
        if (wingetDir.existsSync()) {
          try {
            for (final ent in wingetDir.listSync(recursive: true)) {
              if (ent is File &&
                  ent.path.toLowerCase().endsWith(r'\scrcpy.exe')) {
                return ent.path;
              }
            }
          } catch (_) {}
        }
      }

      // Check Scoop directory
      final userProfile = Platform.environment['USERPROFILE'];
      if (userProfile != null) {
        final scoopPath =
            '$userProfile\\scoop\\apps\\scrcpy\\current\\scrcpy.exe';
        if (File(scoopPath).existsSync()) return scoopPath;
      }
    } else if (Platform.isMacOS) {
      for (final p in ['/opt/homebrew/bin/scrcpy', '/usr/local/bin/scrcpy']) {
        if (File(p).existsSync()) return p;
      }
    } else if (Platform.isLinux) {
      final home = Platform.environment['HOME'] ?? '';
      for (final p in [
        '/usr/bin/scrcpy',
        '/usr/local/bin/scrcpy',
        '/snap/bin/scrcpy',
        '/var/lib/flatpak/exports/bin/scrcpy',
        if (home.isNotEmpty)
          '$home/.local/share/flatpak/exports/bin/scrcpy',
      ]) {
        if (File(p).existsSync()) return p;
      }
    }

    return null;
  }

  /// Locates the `scrcpy-server` file shipped with scrcpy. It is pushed to the
  /// device so ThruWire can render the stream itself, without the scrcpy client.
  ///
  /// Checks `SCRCPY_SERVER_PATH`, the directory of the resolved scrcpy binary,
  /// the ThruWire tools directory and common package-manager share folders.
  static String? findScrcpyServer() {
    final env = Platform.environment['SCRCPY_SERVER_PATH'];
    if (env != null && env.isNotEmpty && File(env).existsSync()) return env;

    final exe = findScrcpyExecutable();
    if (exe != null && exe.contains(Platform.pathSeparator)) {
      final sibling = File(
        '${File(exe).parent.path}${Platform.pathSeparator}scrcpy-server',
      );
      if (sibling.existsSync()) return sibling.path;
    }

    final localDir = getLocalScrcpyDir();
    if (localDir.existsSync()) {
      try {
        for (final ent in localDir.listSync(recursive: true)) {
          if (ent is File &&
              ent.path.endsWith('${Platform.pathSeparator}scrcpy-server')) {
            return ent.path;
          }
        }
      } catch (_) {}
    }

    for (final p in [
      '/opt/homebrew/share/scrcpy/scrcpy-server',
      '/usr/local/share/scrcpy/scrcpy-server',
      '/usr/share/scrcpy/scrcpy-server',
    ]) {
      if (File(p).existsSync()) return p;
    }
    return null;
  }

  /// Version string (e.g. `3.3.4`) the given `scrcpy-server` must be launched
  /// with. The server refuses to start when this does not match its own build.
  static String serverVersionFor(String serverPath) {
    final env = Platform.environment['SCRCPY_SERVER_VERSION'];
    if (env != null && env.isNotEmpty) return env;

    final versionPattern = RegExp(r'(\d+\.\d+(?:\.\d+)?)');

    final exe = findScrcpyExecutable();
    if (exe != null) {
      try {
        final res = Process.runSync(exe, ['--version']);
        final match = versionPattern.firstMatch(
          res.stdout.toString().split('\n').first,
        );
        if (res.exitCode == 0 && match != null) return match.group(1)!;
      } catch (_) {}
    }

    // Release archives extract to e.g. scrcpy-macos-aarch64-v3.3.4/.
    for (final dir in [File(serverPath).parent.path]) {
      final name = dir.split(Platform.pathSeparator).last;
      final match = RegExp(r'v(\d+\.\d+(?:\.\d+)?)').firstMatch(name);
      if (match != null) return match.group(1)!;
    }

    return version.startsWith('v') ? version.substring(1) : version;
  }

  /// Detects whether the current macOS host is running on Apple Silicon (ARM64).
  ///
  /// Uses `uname -m` for a reliable hardware check, with a fallback to
  /// [Platform.version] in case the subprocess cannot be spawned.
  static bool _isMacArm64() {
    try {
      final res = Process.runSync('uname', ['-m']);
      if (res.exitCode == 0) {
        final arch = res.stdout.toString().trim().toLowerCase();
        return arch == 'arm64' || arch == 'aarch64';
      }
    } catch (_) {}
    // Fallback: Dart VM version string contains the target arch on Apple Silicon
    return Platform.version.contains('arm64') ||
        Platform.version.contains('aarch64');
  }

  /// Detects the CPU architecture on Linux using `uname -m`.
  ///
  /// Returns the raw machine string (e.g. `x86_64`, `aarch64`, `armv7l`).
  static String _linuxArch() {
    try {
      final res = Process.runSync('uname', ['-m']);
      if (res.exitCode == 0) {
        return res.stdout.toString().trim().toLowerCase();
      }
    } catch (_) {}
    return 'x86_64'; // safe default for desktop Linux
  }

  /// Returns the official download URL for the host operating system,
  /// or `null` when no prebuilt binary is available for the current platform.
  static String? getDownloadUrl() {
    const base =
        'https://github.com/Genymobile/scrcpy/releases/download/$version';
    if (Platform.isWindows) {
      // No native Windows ARM64 scrcpy binary exists upstream.
      // The win64 (x86_64) release runs transparently via x64 emulation on
      // Windows 11 ARM — this is the correct and only option for ARM Windows.
      return '$base/scrcpy-win64-$version.zip';
    } else if (Platform.isMacOS) {
      // Use uname -m for reliable Apple Silicon vs Intel detection
      return _isMacArm64()
          ? '$base/scrcpy-macos-aarch64-$version.tar.gz'
          : '$base/scrcpy-macos-x86_64-$version.tar.gz';
    } else if (Platform.isLinux) {
      final arch = _linuxArch();
      if (arch == 'aarch64' || arch == 'arm64') {
        // 64-bit ARM Linux (Raspberry Pi 4/5 64-bit, Asahi Linux, etc.)
        return '$base/scrcpy-linux-aarch64-$version.tar.gz';
      }
      if (arch == 'x86_64' || arch == 'amd64') {
        return '$base/scrcpy-linux-x86_64-$version.tar.gz';
      }
      // 32-bit ARM (armv7l, armhf) and other architectures have no official
      // upstream binary — the user must install scrcpy via their system
      // package manager (apt, pacman, etc.). Return null so the caller
      // surfaces an appropriate message instead of downloading a broken binary.
      return null;
    }
    return null;
  }

  /// Downloads and extracts the official scrcpy standalone release.
  static Future<Map<String, dynamic>> installScrcpy({
    void Function(String msg)? onStatus,
  }) async {
    if (installerOverride != null) {
      return installerOverride!(onStatus: onStatus);
    }

    final downloadUrl = getDownloadUrl();
    if (downloadUrl == null) {
      // Build a helpful message: on Linux unsupported arch (e.g. armv7l) the
      // user must install scrcpy via their system package manager.
      final hint = Platform.isLinux
          ? 'No prebuilt scrcpy binary is available for this CPU architecture '
              '(${_linuxArch()}). Install scrcpy via your system package '
              'manager (e.g. `apt install scrcpy`, `pacman -S scrcpy`).'
          : 'No prebuilt scrcpy binary is available for this operating system.';
      return {'status': 'error', 'message': hint};
    }

    final destDir = getLocalScrcpyDir();
    if (!destDir.existsSync()) {
      destDir.createSync(recursive: true);
    }

    final ext = downloadUrl.endsWith('.zip') ? '.zip' : '.tar.gz';
    final tempFile = File(
      '${destDir.path}${Platform.pathSeparator}download_temp$ext',
    );

    try {
      onStatus?.call('Downloading scrcpy ($version)...');

      final candidateUrls = [downloadUrl, 'https://gh-proxy.com/$downloadUrl'];

      bool downloaded = false;
      for (final url in candidateUrls) {
        downloaded = await _downloadFile(url, tempFile, onStatus: onStatus);
        if (downloaded) break;
      }

      if (!downloaded) {
        return {
          'status': 'error',
          'message':
              'Failed to download scrcpy from official releases or mirrors. Please check your network connection.',
        };
      }

      onStatus?.call('Extracting scrcpy archive...');
      // Extract using native tar or powershell Expand-Archive
      bool extracted = false;
      try {
        final tarRes = await Process.run('tar', [
          '-xf',
          tempFile.path,
          '-C',
          destDir.path,
        ]);
        if (tarRes.exitCode == 0) {
          extracted = true;
        }
      } catch (_) {}

      if (!extracted && Platform.isWindows) {
        // Fallback to PowerShell Expand-Archive
        final psRes = await Process.run('powershell', [
          '-NoProfile',
          '-Command',
          'Expand-Archive -Path "${tempFile.path}" -DestinationPath "${destDir.path}" -Force',
        ]);
        if (psRes.exitCode == 0) {
          extracted = true;
        }
      }

      // Cleanup downloaded archive
      try {
        if (tempFile.existsSync()) tempFile.deleteSync();
      } catch (_) {}

      if (!extracted) {
        return {
          'status': 'error',
          'message': 'Failed to extract scrcpy archive',
        };
      }

      // Verify and resolve extracted binary
      final resolved = findScrcpyExecutable();
      if (resolved != null) {
        // Set execute permissions on POSIX
        if (!Platform.isWindows) {
          try {
            await Process.run('chmod', ['+x', resolved]);
          } catch (_) {}
        }

        onStatus?.call('scrcpy installed successfully.');
        return {'status': 'ok', 'version': version, 'path': resolved};
      } else {
        return {
          'status': 'error',
          'message': 'scrcpy was extracted but binary could not be found',
        };
      }
    } catch (e) {
      try {
        if (tempFile.existsSync()) tempFile.deleteSync();
      } catch (_) {}
      return {'status': 'error', 'message': 'Installation failed: $e'};
    }
  }

  /// Downloads a file with multi-tier fallback: curl -> PowerShell (Windows) -> HttpClient.
  static Future<bool> _downloadFile(
    String url,
    File destination, {
    void Function(String msg)? onStatus,
  }) async {
    // 1. Primary: Native curl (standard on Windows 10/11, macOS, and Linux)
    try {
      final curlCmd = Platform.isWindows ? 'curl.exe' : 'curl';
      final res = await Process.run(curlCmd, [
        '-fSL',
        '--retry',
        '2',
        '-o',
        destination.path,
        url,
      ]);
      if (res.exitCode == 0 &&
          destination.existsSync() &&
          destination.lengthSync() > 1024 * 1024) {
        return true;
      }
    } catch (_) {}

    // 2. Secondary (Windows): PowerShell Invoke-WebRequest
    if (Platform.isWindows) {
      try {
        final psRes = await Process.run('powershell', [
          '-NoProfile',
          '-Command',
          '[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; '
              'Invoke-WebRequest -Uri "$url" -OutFile "${destination.path}" -UseBasicParsing',
        ]);
        if (psRes.exitCode == 0 &&
            destination.existsSync() &&
            destination.lengthSync() > 1024 * 1024) {
          return true;
        }
      } catch (_) {}
    }

    // 3. Fallback: Dart HttpClient with environment proxy support
    try {
      final client = HttpClient();
      client.findProxy = HttpClient.findProxyFromEnvironment;
      client.connectionTimeout = const Duration(seconds: 20);
      final uri = Uri.parse(url);
      final req = await client.getUrl(uri);
      req.followRedirects = true;
      final res = await req.close();
      if (res.statusCode == HttpStatus.ok) {
        final sink = destination.openWrite();
        await res.pipe(sink);
        client.close();
        if (destination.existsSync() &&
            destination.lengthSync() > 1024 * 1024) {
          return true;
        }
      } else {
        client.close();
      }
    } catch (_) {}

    return false;
  }
}
