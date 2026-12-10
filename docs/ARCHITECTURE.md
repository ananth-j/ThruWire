# ThruWire Architecture Specification

`ThruWire` is a high-performance, low-overhead Android companion tool designed for streaming and filtering `adb logcat`, capturing screenshots, mirroring screens with scrcpy, and recording device video across multiple devices.

---

## 1. High-Level System Overview

```mermaid
flowchart TD
    subgraph Frontend["Flutter Frontend (Desktop: Windows / macOS / Linux)"]
        UI["LogTable View & DeviceTabBar"]
        MC["MirrorController & CaptureService"]
        LC["LogcatController (Virtualized 60 FPS State)"]
        CC["CaptureClient (HTTP & Native Media)"]
    end

    subgraph Bridge["Dart Bridge Server (127.0.0.1:8080)"]
        WS["WebSocket /ws (Flushed batches / 100ms)"]
        HTTP["HTTP API (/api/screenshot, /api/record/*, /api/scrcpy/*, /api/input)"]
        DS["DeviceSession (Per-Device Serial Isolation)"]
        TR["AdbTracker (track-devices Push Stream)"]
        SR["ScrcpyResolver (Auto Discovery & Bootstrapping)"]
    end

    subgraph Hardware["Android Device / Emulator"]
        LOGCAT["adb logcat -v threadtime"]
        SHELL["adb shell (Persistent stdin, acked per command)"]
        REC["screenrecord (Hardware H.264 + SIGINT)"]
        CAP["screencap -p (Lossless PNG)"]
        SC["scrcpy-server (H.264 encode on device)"]
    end

    UI -->|Commands & Filters| WS
    WS -->|Batched Log Lines| LC
    MC -->|HTTP Controls| HTTP
    CC -->|Binary Media| HTTP
    HTTP --> DS
    WS --> DS
    TR -->|Plug/Unplug Events| WS
    DS --> LOGCAT
    DS --> SHELL
    DS --> REC
    DS --> CAP
    SR -.->|Launch & Embed| SC
    MC -.->|"macOS: adb tunnel, VideoToolbox decode"| SC
```

```text
┌────────────────────────────────────────────────────────┐
│                   Flutter Frontend                     │
│        (Desktop: Windows / macOS / Linux)              │
└───────────────▲────────────────────────▲───────────────┘
         Control & Logs (WS)         scrcpy (Win/Linux) or      
         JSON Batches / 100ms        in-app decode (macOS)
                │                                │
┌───────────────▼────────────────────────────────▼───────┐
│                  Dart Bridge Server                    │
│   (Loopback 127.0.0.1 : 8080 | Embedded or Standalone) │
│                                                        │
│  ┌──────────────────────────────────────────────────┐  │
│  │           AdbTracker (Push-based)                │  │
│  │  Streams `adb track-devices` for real-time plug  │  │
│  └──────────────────────────────────────────────────┘  │
│                                                        │
│  ┌──────────────────────────────────────────────────┐  │
│  │         DeviceSession (Per-Device Serial)        │  │
│  │  - Isolated ring buffer (3,000 lines bridge)     │  │
│  │  - Dedicated `adb logcat -v threadtime` process  │  │
│  │  - Persistent `adb shell` for input, acked       │  │
│  │  - Native `screenrecord` with SIGINT finalizer   │  │
│  │  - On-demand single screenshots                  │  │
│  └──────────────────────────────────────────────────┘  │
│                                                        │
│  ┌──────────────────────────────────────────────────┐  │
│  │       ScrcpyResolver (Auto Bootstrap)            │  │
│  │  Discovers system scrcpy or auto-downloads       │  │
│  └──────────────────────────────────────────────────┘  │
└───────────────────────────▲────────────────────────────┘
                            │
               Native Subprocesses (ADB CLI)
                            │
┌───────────────────────────▼────────────────────────────┐
│               Android Device / Emulator                │
└────────────────────────────────────────────────────────┘
```

---

## 2. Core Architectural Principles

### 2.1 The "Dumb Pipe" Host Principle
Video transcoding on the host CPU is computationally expensive. ThruWire treats the Dart bridge as a **dumb pipe**:
- The bridge never runs ffmpeg, OpenCV, or software video re-encoding on the host.
- Video recording uses the device's native hardware encoder (`screenrecord`). The bridge sends `SIGINT` (`pkill -2 screenrecord`) on the device, waits for MP4 container finalization, and pulls the completed MP4.
- Live mirroring uses scrcpy's device-side H.264 encoding. On macOS, ThruWire decodes the stream itself with VideoToolbox (hardware) and renders it in a Flutter texture inside the mirror pane; the scrcpy client is not used. On Windows, the native scrcpy window is hosted inside the mirror pane; on Linux, scrcpy opens in its own window.
- The bridge itself never decodes video. On macOS the Flutter app decodes the device stream with the OS hardware decoder (VideoToolbox); there is no software decoding or transcoding anywhere.

### 2.2 Transport Separation
Text logs and scrcpy video use independent transports:
- **Logcat & Control**: Batched JSON messages over `ws://127.0.0.1:<port>/ws` (port 8080 by default; see `THRUWIRE_PORT` in the README) flushed every 100ms.
- **Screen Mirror (macOS)**: the app talks to `scrcpy-server` directly over an `adb forward` tunnel (video and control sockets). Video packets go from Dart to the native decoder over the `ThruWire/native_mirror` method channel. The HTTP bridge is not involved.
- **Screen Mirror (Windows/Linux)**: scrcpy manages its own video transport and decoding. The bridge does not capture or forward repeating screenshots.

### 2.3 Strict Session Isolation
All device state is encapsulated in `DeviceSession`:
- No global device assumptions.
- Each device maintains its own process handles, PID resolution, package filters, log buffer, and recording state.
- Disconnecting a device automatically cancels all associated streams and kills child processes.

---

## 3. Layer Breakdown

### 3.1 Presentation Layer (`lib/features/`)
- **`logcat/`**: Virtualized, high-throughput log viewer (`LogTableView`, `LogRow`). Built with fixed row extents and incremental batch filtering to handle high-throughput streaming (up to 8,000 lines in the UI buffer) at 60 FPS without memory bloat. Includes `TopFilterBar`, `ColumnConfigDialog`, `PresetsDialog`, and `LeftVerticalToolbar`.
- **`mirroring/`**: Touch-interactive screen canvas (`ScreenMirrorView`), screenshot preview dialog (`ScreenshotDialog`), and automated scrcpy installation sheet (`ScrcpyInstallDialog`). On macOS it shows the decoded texture and forwards pointer input; on Windows it embeds the native scrcpy window via the Windows runner MethodChannel.
- **`devices/`**: Multi-device tab bar (`DeviceTabBar`) and multi-screen grid layout (`MultiScreenGrid`) enforcing the 2-window concurrency hard cap (`kMaxConcurrentScrcpyWindows = 2`).

### 3.2 State & Controller Layer
- **`LogcatController`**: Manages view state, search queries, severity filters, column configuration, and per-device tab state (`DeviceTabState`). When the app is minimized or hidden, it enters **Background Mode**, buffering logs in memory without rebuilding the UI widget tree.
- **`MirrorController`**: Starts mirroring on demand and tracks mirror pane lifecycles. On macOS it owns a `NativeMirrorSession` (in-app renderer, no fallback); elsewhere it asks the bridge to launch scrcpy.
- **`NativeMirrorSession`** (`mirroring/services/`): Pushes `scrcpy-server`, sets up the adb tunnel, parses the video stream (`scrcpy_protocol.dart`), feeds packets to `NativeMirrorPlugin.swift`, and sends touch/scroll/key control messages.
- **`CaptureService`**: Coordinates single-shot screenshots and hardware video recording with toolbar badge countdowns.
- **`CaptureClient`**: Service handling HTTP media streaming and triggering native file download dialogs.

### 3.3 Bridge Management (`lib/bridge/`)
- Automatically spawns and manages `LogcatBridgeServer` in the background within the desktop application process. Can also run as a standalone CLI bridge (`dart run bin/server.dart`).

### 3.4 Process & ADB Runner Layer (`lib/bridge/server/runners/`)
- **`ProcessRunner` Interface**: Abstraction over `dart:io Process` allowing complete unit and integration testing without requiring real hardware or ADB binaries via `FakeProcessRunner`.
- **`AdbTracker`**: Listens to `adb track-devices` stdout rather than polling `adb devices` on a timer, eliminating idle process fork overhead.
- **`ScrcpyResolver`**: Also locates the `scrcpy-server` file and its version (`SCRCPY_SERVER_PATH`, `SCRCPY_SERVER_VERSION`). Detects local `scrcpy` executables across system `PATH`, standard package manager locations (Chocolatey, Scoop, Homebrew), and `%LOCALAPPDATA%\ThruWire\tools\scrcpy`. Provides automatic on-demand archive downloading and unpacking.

---

### 3.5 Native macOS layer (`macos/Runner/`)
- **`NativeMirrorPlugin.swift`**: Decodes Annex-B H.264 with VideoToolbox (`VTDecompressionSession`, BGRA output) and exposes each session as a Flutter `Texture`. Registered in `MainFlutterWindow.swift`.
- Channel `ThruWire/native_mirror`: `create` returns a texture id; `push {id, data, config}` sends one H.264 access unit; `dispose {id}` frees it. The plugin calls back `size {id, width, height}` when the decoded frame size is known.
- Decoding runs on a private serial queue; the plugin rebuilds the decoder whenever the SPS/PPS change.

---

## 4. Performance & Memory Engineering

| Constraint | Strategy |
|---|---|
| **< 2% Idle CPU** | Push-based `track-devices`, periodic flush timer (100ms), no busy loops or polling. |
| **Low mirror overhead** | Video is encoded on-device. It is decoded by scrcpy (Windows/Linux) or by VideoToolbox in the app (macOS). The bridge does not capture or decode a frame loop. CPU use of the macOS path has not been measured. |
| **< 100MB RAM** | Strict buffer bounds (`kHistorySize = 3000` on bridge, `kMaxLines = 8000` on frontend). Incremental batch filter evaluation only on newly arrived lines via `LogQuery`. |
| **Multi-Device Hard Cap** | Strict 2-session scrcpy cap. Other grid tiles display static screenshot thumbnails. |

---

## 5. Security Architecture

1. **Loopback Only**: Server binds exclusively to `InternetAddress.loopbackIPv4` (`127.0.0.1`).
2. **CSWSH Defense**: Checks the HTTP `Origin:` header to block cross-origin browser requests from external websites.
3. **Serial Whitelisting**: Strict regex `^[a-zA-Z0-9._:-]{1,64}$` disallowing dash prefixes (`-`) prevents shell flag injection.
4. **Shell Sanitization**: Control characters are stripped and single quotes are escaped for POSIX shell execution before passing text to `input text`.
5. **Token Authentication**: Optional cryptographically secure random session token (`--auth` / `--token`) prevents unauthorized local processes from interacting with the bridge.
