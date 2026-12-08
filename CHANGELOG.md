# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [Unreleased]

### Added
- **In-app screen mirroring on macOS**: the device screen now renders inside the mirror pane instead of opening a separate scrcpy window.
  - `NativeMirrorPlugin.swift` decodes the H.264 stream with VideoToolbox and exposes frames as a Flutter `Texture` (channel `ThruWire/native_mirror`).
  - `NativeMirrorSession` pushes `scrcpy-server` to the device, opens an adb tunnel, reads the stream and sends touch, scroll and Back/Home/Recents input over scrcpy's control socket. It works with both scrcpy 3.x and 5.x streams (detected automatically).
  - `ScrcpyResolver.findScrcpyServer()` / `serverVersionFor()` locate the server file and its version (`SCRCPY_SERVER_PATH`, `SCRCPY_SERVER_VERSION` override).

### Changed
- On macOS the external scrcpy window is no longer used; failures show an error with Retry. Windows and Linux are unchanged.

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

[1.0.0]: https://github.com/ananth-j/ThruWire/releases/tag/v1.0.0
[0.1.0]: https://github.com/ananth-j/ThruWire/releases/tag/v0.1.0
