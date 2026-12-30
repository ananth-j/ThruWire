# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [Unreleased]

---

## [1.0.1] - 2026-12-30

### Fixed
- **Windows embedded screen mirroring**:
  - Fixed `ScreenMirrorView` caching attach bounds even when `ThruWire/scrcpy_embed` returned `false` (before `scrcpy` finished opening its window), which left `scrcpy` running in a separate window.
  - Reused tracked `HWND` handles in `scrcpy_windows_` before falling back to `FindWindowW` so resizing or moving the mirror pane continues to update the already-reparented child window, and cleaned up stale handles if a window is closed.
  - Fixed the black mirror pane on first launch by waiting until the `scrcpy` window is visible and has a non-zero client rect before reparenting, updating window styles (adding `WS_CHILD | WS_CLIPSIBLINGS | WS_CLIPCHILDREN` and stripping top-level frame flags) before `SetParent` with rollback and error reporting on failure, adding `WS_CLIPCHILDREN` to `FLUTTERVIEW`, and requesting an asynchronous redraw on initial attach.
  - Switched `ScreenMirrorView` to a self-rescheduling timer (50 ms while waiting to attach, 250 ms once attached) for faster embedding with low steady-state overhead.
  - Guarded post-`await` embed state updates with `mounted` checks and separated embed-mode reset from in-flight sync gating.

### Added
- Widget tests for `ScreenMirrorView` covering retry-until-attached caching, pane resize and serial switching, `PlatformException` recovery, `MissingPluginException` fallback, and cache reset when embedding is turned off.

---

## [1.0.0] - 2026-12-29

First public release of **ThruWire** for Windows, macOS, and Linux.

### Added
- **Multi-Device Matrix & Per-Device Tabs**:
  - Independent `DeviceTabState` isolating search filters, package filters, per-package PID tracking, and log buffers per serial.
  - Multi-screen grid mode (2–4 devices) with a cap of 2 concurrent real-time mirroring sessions (`kMaxConcurrentScrcpyWindows = 2`).
  - Bulk actions: "Screenshot All" (parallel captures across connected devices) and "Mirror All".
- **Logcat Virtualization & UI**:
  - High-throughput virtualized log table handling 100,000+ log lines at 60 FPS with incremental filtering and `StringPool` deduplication.
  - Horizontal scrolling when line wrap is disabled so long messages remain readable without truncating timestamps.
  - Slim, rounded scrollbars that widen on hover and highlight while dragged.
  - Background mode that buffers logs in memory without rebuilding UI widgets when minimized or inactive.
  - Fresh sessions without persisting previous session logs.
- **Screen Mirroring & Low-Latency Input**:
  - **macOS (in-app rendering)**: `NativeMirrorPlugin.swift` decodes H.264 streams with VideoToolbox into a Flutter `Texture` (`ThruWire/native_mirror`), driven by `NativeMirrorSession` with bundled `scrcpy-server` (supports scrcpy 3.x and 5.x streams, touch, scroll, and Back/Home/Recents input).
  - **Windows & Linux**: Windows native window embedding for `scrcpy`, external `scrcpy` fallback (`POST /api/scrcpy/launch`), persistent `adb shell` input injection (`POST /api/input`), and automated discovery/installation via `ScrcpyResolver` (`POST /api/scrcpy/install`). On Linux ARM, prompts users to install `scrcpy` via their package manager.
- **Screenshot Capture & Copy**:
  - Lossless PNG capture (`GET /api/screenshot`) with a dedicated screenshot preview dialog.
  - Cross-platform copy-to-clipboard support (`copyPngToClipboard`) from both the screenshot dialog and static matrix tiles, plus direct file export.
- **Hardware Screen Recording**:
  - Native Android `screenrecord` lifecycle (`POST /api/record/start`, `POST /api/record/stop`) with clean on-device `SIGINT` (`pkill -2 screenrecord`) finalization before pulling the MP4.
  - Concurrent per-device recording tracking (`recordings` in `status`), 3-minute limit warnings with automatic saving on device-ended recordings, and clear status/error reporting when a phone disconnects or the bridge restarts.
- **ADB Discovery, Setup & Linux USB Diagnostics**:
  - Automatic detection of `adb` (including winget, Scoop, and Chocolatey installs on Windows) and validation that the binary executes.
  - Guided one-click `adb` installation from Google on macOS, Windows (with system `curl` fallback and checksum verification), and Linux (`x86_64`) via `GET /api/adb/status` and `POST /api/adb/install`.
  - Devices blocked by Linux USB permissions are reported as "No USB permission" with the commands to fix it; offline devices are labeled distinctly from unauthorized devices.
- **Bridge Architecture & Reliability**:
  - Push-based `AdbTracker` backed by `adb track-devices`, isolated `DeviceSession` lifecycles, clean shutdown of bridge/`adb`/`scrcpy` child processes on app quit, and protocol version compatibility checking.
  - Modular controller architecture (`BridgeConnection`, `LogTabLayout`, `LogFilter`, `LogFormatter`, `FilterPresetStore`) sharing protocol models between bridge and client.
  - Stale WebSocket reconnect protection, duplicate `logcat` process prevention, non-blocking handling of slow requests, and `ProcessRunner` abstraction for deterministic unit/widget tests.
  - Per-action HTTP semantics: action endpoints return `405` for non-POST requests and `409` when starting a recording while one is already running or uncollected.
- **Release Packaging & CI**:
  - Automated GitHub Actions release pipeline (`.github/workflows/release.yml`) producing:
    - **Windows (`x64`)**: Inno Setup 7 installer (`ThruWire-Setup-1.0.0-x64.exe`) bundling the Visual C++ runtime.
    - **macOS (universal)**: `.dmg` image (`ThruWire-1.0.0-macos.dmg`) with `/Applications` drag shortcut (ad-hoc signed; not notarized).
    - **Linux (`x64` / `amd64`)**: Debian/Ubuntu package (`thruwire_1.0.0_amd64.deb`) and portable archive (`thruwire-linux-x64.tar.gz`).
    - **Checksums**: `SHA256SUMS.txt` attached to every tagged release.
  - Automated GitHub Actions CI for `dart format`, `flutter analyze --fatal-infos`, and `flutter test --coverage`.

### Security
- Loopback-only binding (`127.0.0.1`) with `Origin` and `Host` header validation to mitigate CSWSH and DNS rebinding attacks.
- All side-effecting endpoints (`/api/input`, `/api/record/start`, `/api/record/stop`, `/api/scrcpy/launch`, `/api/scrcpy/stop`, `/api/scrcpy/install`, `/api/adb/install`) require `POST`.
- Optional session token authentication (`--auth`, `--token <secret>`) for shared workstations.
- Strict device serial validation (`^[a-zA-Z0-9._:-]{1,64}$` with dash-prefix rejection), POSIX shell escaping, and control-character sanitization in text input injection.
- SHA-256 verification on `scrcpy` downloads and checksum verification on `adb` downloads.
- Added `SECURITY.md` vulnerability reporting policy and threat model documentation.

---

## [0.1.0] - 2026-09-01
- Initial proof of concept logcat viewer with Dart bridge and WebSocket streaming.

[1.0.1]: https://github.com/ananth-j/thruwire/releases/tag/v1.0.1
[1.0.0]: https://github.com/ananth-j/thruwire/releases/tag/v1.0.0
[0.1.0]: https://github.com/ananth-j/thruwire/releases/tag/v0.1.0
