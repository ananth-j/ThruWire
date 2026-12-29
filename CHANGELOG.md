# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [Unreleased]

### Changed
- Scrollbars are slimmer and rounded, widen on hover and are highlighted while dragged.

### Added
- With line wrap off, the log table scrolls sideways to show long messages.

### Fixed
- Timestamps in log rows are no longer cut off.

### Added
- **ADB installation**: when a computer has no `adb`, the app says so and offers to download it from Google, on macOS, Windows and Linux (x86_64). Phones connect without a restart, also when the user installs `adb` another way.
  - `GET /api/adb/status`, `POST /api/adb/install` and `adb` in `status` (see `docs/PROTOCOL.md`).
- A phone that Linux blocks is listed as "No USB permission", with the commands that fix it. It used to look like no phone was connected.
- The macOS app contains `scrcpy-server`, so mirroring needs no extra download.
- **In-app screen mirroring on macOS**: the device screen now renders inside the mirror pane instead of opening a separate scrcpy window.
  - `NativeMirrorPlugin.swift` decodes the H.264 stream with VideoToolbox and exposes frames as a Flutter `Texture` (channel `ThruWire/native_mirror`).
  - `NativeMirrorSession` pushes `scrcpy-server` to the device, opens an adb tunnel, reads the stream and sends touch, scroll and Back/Home/Recents input over scrcpy's control socket. It works with both scrcpy 3.x and 5.x streams (detected automatically).
  - `ScrcpyResolver.findScrcpyServer()` / `serverVersionFor()` locate the server file and its version (`SCRCPY_SERVER_PATH`, `SCRCPY_SERVER_VERSION` override).

- `recordings` (state of every device's recording) and per-package `pids` in `status`, and a `packages` list in the `filter` command (see `docs/PROTOCOL.md`).
- The app refuses a bridge that speaks another protocol version, and says so in the status bar.

### Changed
- On macOS the external scrcpy window is no longer used; failures show an error with Retry. Windows and Linux are unchanged.
- **Actions are POST-only.** `/api/input`, `/api/record/*`, `/api/scrcpy/launch`, `/api/scrcpy/stop` and `/api/scrcpy/install` answer other methods with `405`. Scripts that used GET need to switch.
- Starting a recording while one is running or uncollected returns `409` instead of `500`.
- Entries in `lines` and `history` no longer repeat the device `serial`; it is on the message itself.
- `LogcatController` was split into `BridgeConnection`, `LogTabLayout`, `LogFilter`, `LogFormatter` and `FilterPresetStore`. The bridge now uses the same protocol classes as the client. The `lib/src/` forwarding files are gone.
- Tests no longer reach the real `adb` through an embedded bridge, and no longer write to the Downloads folder.

### Fixed
- Windows: the app did not start on computers without the Visual C++ runtime. It is now included.
- Windows: downloading `adb` could fail on a new computer, because Dart did not know the certificate of Google's server yet, and was reported as a missing internet connection. The app then uses the system's `curl`. The checksum is still checked, and certificate problems have their own message.
- An `adb` that exists but does not run was used anyway, so the app neither looked further nor offered to install one.
- Windows: `adb` from winget, Scoop or Chocolatey was not noticed until ThruWire was restarted.
- "Install scrcpy" on Linux on ARM used a link that does not exist. It now says to use the package manager.
- An offline phone was labelled "Unauthorized".
- macOS release: the zip lost the links inside the frameworks, which made the signature invalid, and was not where the upload step looked for it. The app is no longer built with the debugging entitlement.
- One malformed request or WebSocket command could stop the bridge until the app was restarted, as could plugging a device in or out at the wrong moment.
- A slow request (screenshot, scrcpy download) blocked all others.
- Recordings longer than Android's 3-minute limit were lost; they are now saved automatically. Selecting another device while recording no longer loses the video either.
- The bridge used ever more memory while no client was connected.
- Tabs filtering by different packages overwrote each other's PID. The first lines of a restarted app now show up in its tab.
- Selecting "no device" was rejected by the bridge instead of returning to the first device.
- Opening the mirror on macOS briefly froze the UI while looking for adb and scrcpy.
- The record button:
  - It shows a spinner while a recording is starting or being saved, and ignores clicks meanwhile. A second click used to report an error, and the time kept running after a stop.
  - It no longer keeps counting after the bridge crashed.
  - A recording lost because the phone was unplugged or the bridge crashed is reported instead of silently disappearing.
  - It follows the selected device, so several can be recorded at once, and its tooltip names the devices.
  - The 3-minute warning only appears for recordings that have that limit.
- Quitting the app now stops the bridge and its adb and scrcpy processes.

### Security
- Downloads of scrcpy are checked against a known SHA-256. They were not checked, not even when they came from the third-party mirror.
- Requests a website can make without an `Origin` header could control the device. Actions now require POST, and requests with a non-loopback `Host` are refused.

---

## [1.0.0] - 2026-11-14

### Added
- **Multi-Device Matrix & Per-Device Tabs**:
  - Independent `DeviceTabState` isolating search filters, package filters, and log buffers per serial.
  - Multi-screen grid mode (2–4 devices) with a strict hard cap of 2 concurrent real-time streams (`kMaxConcurrentScrcpyWindows = 2`).
  - Bulk actions: "Screenshot All" (parallel captures across all connected devices) and "Mirror All".
- **Security Hardening**:
  - Origin validation on WebSocket upgrades and HTTP endpoints protecting against Cross-Site WebSocket Hijacking (CSWSH).
  - Cryptographically secure session token authentication (`--auth`, `--token <secret>`) for shared workstation safety.
  - Device serial format validation (`^[a-zA-Z0-9._:-]{1,64}$`) with dash-prefix rejection preventing command/flag injection.
  - POSIX shell escaping and control character sanitization in `sendInputText`.
  - Added comprehensive `SECURITY.md` vulnerability reporting policy and threat model documentation.
- **Real-Time Screen Mirroring & Low-Latency Input**:
  - Persistent `adb shell` process behind the bridge `/api/input` endpoint for low-latency input injection.
  - External hardware-accelerated `scrcpy` fallback button (`POST /api/scrcpy/launch`).
  - Automated `scrcpy` discovery via `ScrcpyResolver` with single-click downloading and local runtime configuration (`/api/scrcpy/install`).
  - Windows native window embedding for seamless scrcpy mirror pane integration.
- **Screenshot & Hardware Screen Recording**:
  - Native lossless PNG capture (`GET /api/screenshot`) with cross-platform download/saving.
  - Native hardware recording (`POST /api/record/start`, `POST /api/record/stop`) utilizing Android `screenrecord`.
  - Safe recording finalization via on-device `SIGINT` (`pkill -2 screenrecord`), waiting for MP4 container write before pulling.
  - Toolbar REC timer badge with 3-minute recording duration warning and auto-stop.
- **Logcat Virtualization & Ingestion Optimization**:
  - High-throughput virtualized table handling 100,000+ log lines at 60 FPS.
  - Incremental filtering with pre-calculated lower-case search tokens and regex evaluation.
  - Background mode: buffers logs in memory without rebuilding UI widgets when window is minimized or inactive.
  - `StringPool` deduplication for log tags and package identifiers.
- **Architecture & Infrastructure**:
  - Push-based `AdbTracker` listening to `adb track-devices` stream instead of polling timers.
  - Per-device `DeviceSession` isolation with automatic child process cleanup and orphan killer on startup.
  - `ProcessRunner` interface enabling 100% deterministic unit testing via `FakeProcessRunner`.
  - Loopback-only binding (`127.0.0.1`).
  - GitHub Actions CI workflow for format, analyze, and test.

---

## [0.1.0] - 2026-09-01
- Initial proof of concept logcat viewer with Dart bridge and WebSocket streaming.

[1.0.0]: https://github.com/ananth-j/thruwire/releases/tag/v1.0.0
[0.1.0]: https://github.com/ananth-j/thruwire/releases/tag/v0.1.0
