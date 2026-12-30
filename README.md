# ThruWire 🐱

[![Release](https://img.shields.io/github/v/release/ananth-j/thruwire?color=02569B&label=Release)](https://github.com/ananth-j/thruwire/releases)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)
[![Flutter](https://img.shields.io/badge/Flutter-3.29%2B-02569B?logo=flutter)](https://flutter.dev)
[![Dart](https://img.shields.io/badge/Dart-3.7%2B-0175C2?logo=dart)](https://dart.dev)
[![Buy Me A Coffee](https://img.shields.io/badge/Buy%20Me%20A%20Coffee-Donate-FFDD00?logo=buy-me-a-coffee&logoColor=black)](https://buymeacoffee.com/anantharaj)

A modern, performance-first Android companion and `adb logcat` desktop viewer. Built with Flutter and a lightweight Dart bridge server. No Android Studio or heavy IDE required — just `adb`, your device, and `ThruWire`.

```text
Android device(s) ───adb───▶ ThruWire bridge (127.0.0.1:8080) ───WebSocket/HTTP───▶ Flutter UI
```

<p align="center">
  <img src="docs/screenshots/screen_shot.webp" alt="ThruWire Desktop UI — Logcat + Screen Mirror" width="100%" />
</p>


---

## 📥 Download & Releases

Pre-compiled standalone binaries for the latest release are available on [**GitHub Releases**](https://github.com/ananth-j/thruwire/releases):

| Platform | Package | Architecture | Description |
|---|---|---|---|
| **Windows** | [`ThruWire-Setup-1.0.0-x64.exe`](https://github.com/ananth-j/thruwire/releases/download/v1.0.0/ThruWire-Setup-1.0.0-x64.exe) | x86_64 | Inno Setup installer with embedded bridge & VC++ runtime |
| **macOS** | [`ThruWire-1.0.0-macos.dmg`](https://github.com/ananth-j/thruwire/releases/download/v1.0.0/ThruWire-1.0.0-macos.dmg) | Universal (x86_64 / arm64) | macOS disk image with `/Applications` drag shortcut & background bridge manager |
| **Linux (`.deb`)** | [`thruwire_1.0.0_amd64.deb`](https://github.com/ananth-j/thruwire/releases/download/v1.0.0/thruwire_1.0.0_amd64.deb) | x86_64 | Debian/Ubuntu package |
| **Linux (`.tar.gz`)** | [`thruwire-linux-x64.tar.gz`](https://github.com/ananth-j/thruwire/releases/download/v1.0.0/thruwire-linux-x64.tar.gz) | x86_64 | Portable Linux GTK release bundle |

👉 **[Download the Latest Release (v1.0.0)](https://github.com/ananth-j/thruwire/releases/latest)**

---

## 💻 Supported Platforms

| Platform | Will Run On | Architecture | Notes |
|---|---|---|---|
| **Windows** | Windows 10 (64-bit), Windows 11 (64-bit), Windows 11 on ARM *(emulated)* | `x86_64` | Distributed as an `.exe` bundle with VC++ runtime DLLs included — no separate redistributable install needed. |
| **macOS** | macOS 12+ *(repo targets 10.15+; Flutter 3.47.5+ migrates CI builds to 12.0)* | `x86_64` / `arm64` *(Universal)* | Ad-hoc signed, not notarized. Bundles `scrcpy-server` for in-app VideoToolbox mirroring. |
| **Linux** | Modern 64-bit desktop Linux with GTK 3 & X11/Wayland *(glibc ≥ CI `ubuntu-latest`)* | `x86_64` | Relocatable bundle (`$ORIGIN/lib`). Keep `ThruWire`, `lib/`, and `data/` together. |

### Windows

**Supported**
- Windows 10 (64-bit) and Windows 11 (64-bit) — standard desktop editions.
- Windows 11 on ARM (via x64 emulation; not a native ARM64 build).
- No Visual C++ Redistributable or admin privileges required; the MSVC runtime is bundled in the release folder and downloaded tools (`adb`, `scrcpy`) go to `%LOCALAPPDATA%\ThruWire\tools`.

**Not supported**
- 32-bit (x86) Windows.
- Windows 7, Windows 8, and Windows 8.1 (the Flutter engine targets Windows 10+ and the Universal CRT is not bundled).
- Windows 10 on ARM (x64 emulation requires Windows 11).
- Stripped-down editions without the desktop/graphics stack (e.g., Windows Server Core).

**Running the Windows release**
- Download and run [`ThruWire-Setup-1.0.0-x64.exe`](https://github.com/ananth-j/thruwire/releases/download/v1.0.0/ThruWire-Setup-1.0.0-x64.exe). It installs `ThruWire.exe`, `flutter_windows.dll`, VC++ runtime DLLs, and `data\` together (per-user by default, no admin privileges required).
- The executable is currently unsigned, so Windows Defender SmartScreen may warn on first launch; click **More info** → **Run anyway**.

### macOS

**Supported**
- **macOS 12 (Monterey) or later** on Intel (`x86_64`) and Apple Silicon (`arm64`) Macs *(Universal app bundle)*.
  - The project files currently set `MACOSX_DEPLOYMENT_TARGET = 10.15` (Catalina), but Flutter 3.47.5's `MacOSDeploymentTargetMigration` automatically bumps builds to **12.0** when built with the stable channel in CI. If built with an older Flutter version that keeps `10.15`, Catalina (10.15) and Big Sur (11) are also targeted.
- In-app mirroring uses `VideoToolbox` with Metal-compatible buffers and bundles `scrcpy-server` (`v5.0.1`) inside `ThruWire.app` — no separate `scrcpy` install needed.
- Runs unsandboxed (`com.apple.security.app-sandbox = false`) with outgoing network access enabled; downloaded tools (`adb`) go to `~/Library/Application Support/ThruWire/tools`.
- Google's current `platform-tools` `adb` (`37.0.3`) requires macOS 11+; on a macOS 10.15 build, ThruWire falls back to downloading the `scrcpy` archive for a Catalina-compatible `adb`.

**Not supported**
- macOS 11 (Big Sur) and earlier when built with Flutter 3.47.5+ *(or macOS 10.14 Mojave and earlier under the checked-in `10.15` config)*.
- 32-bit Macs.

**Running the macOS release**
- Open [`ThruWire-1.0.0-macos.dmg`](https://github.com/ananth-j/thruwire/releases/download/v1.0.0/ThruWire-1.0.0-macos.dmg) and drag `ThruWire.app` into **Applications**.
- The app is ad-hoc signed and not notarized by Apple, so Gatekeeper blocks the first launch — see [Opening the macOS app the first time](#opening-the-macos-app-the-first-time).

### Linux

**Supported**
- **64-bit (`x86_64`) desktop Linux** distributions with **GTK 3**, OpenGL, and a `glibc` version at least as new as the GitHub Actions `ubuntu-latest` runner that builds the release (for example, recent Ubuntu or Debian desktops).
- Supports both **X11** and **Wayland** sessions (uses a GTK header bar on Wayland and GNOME Shell on X11, and a standard title bar on other X11 window managers).
- No extra native plugin `.so` files are required (`path_provider_linux` and `shared_preferences_linux` are Dart-only). Downloaded tools (`adb`, `scrcpy`) go to `~/.local/share/ThruWire/tools`.
- Auto-download for both `adb` and `scrcpy` is available on `x86_64`. On Ubuntu/Debian, install `android-sdk-platform-tools-common` (or equivalent udev rules) so USB devices are accessible.

**Not supported (prebuilt release)**
- 32-bit Linux (`x86` / `i686`).
- ARM / ARM64 Linux (`aarch64` / `armv7`) — the release tarball is `x86_64`-only, and neither Google (`adb`) nor `scrcpy` publishes prebuilt Linux ARM binaries.
- Headless environments without GTK 3 and an X11 or Wayland display server.
- Non-`glibc` distributions (e.g., `musl`-based Alpine) or distributions with an older `glibc` than the `ubuntu-latest` build runner.

**Running the Linux release**
- Extract **all** files from `thruwire-linux-x64.tar.gz` and run `./ThruWire` from the extracted folder. The binary resolves libraries via `$ORIGIN/lib`, so `ThruWire`, `lib/`, and `data/` must stay together.

> **Note:** Windows details were verified directly against the built `Release` binaries; macOS and Linux details are based on the repository's build configuration and CI workflow (`.github/workflows/release.yml`).

---

## ⚡ Highlights

- **Ultra-Low Host Footprint**: Under 2% idle CPU, under 5% during live screen mirroring, and under 100 MB RAM usage.
- **High-Throughput Logcat**: Virtualized 60 FPS table with fixed row extents, incremental search, regex matching, PID tracking, and bounded log buffers (3,000 lines on the bridge and 8,000 lines in the UI).
- **Hardware-Accelerated Screen Mirroring**: Touch-interactive mirror of the device screen. macOS decodes in-app with VideoToolbox and supports tap, drag, scroll and Back/Home/Recents; Windows and Linux use the scrcpy window, which handles its own input.
- **In-App Screen Mirroring (macOS)**: The device screen renders inside the app window. ThruWire runs `scrcpy-server` on the device and decodes the H.264 stream with VideoToolbox (hardware) into a Flutter texture. Windows hosts scrcpy's window inside the mirror pane, and Linux opens scrcpy in its own window.
- **Native MP4 Screen Recording**: Initiates on-device hardware `screenrecord`, terminates cleanly with `SIGINT` (`pkill -2 screenrecord`) for fully playable MP4 containers, and pulls directly to disk. A recording that reaches Android's 3-minute limit is saved automatically.
- **One-Click Screenshots**: Captures lossless PNG screenshots from `screencap -p` and triggers native file saving.
- **Multi-Device Matrix & Tabs**: Connect 2–4 devices simultaneously with per-device tab isolation, side-by-side grid view, and a strict 2-window concurrency hard cap (`kMaxConcurrentScrcpyWindows = 2`) to prevent host saturation.
- **Security-Hardened**: Loopback-only binding (`127.0.0.1`), `Origin` and `Host` checks against Cross-Site WebSocket Hijacking (CSWSH) and DNS rebinding, POST-only actions, device serial whitelisting, and optional token-based authentication.

---

## 🚀 Performance Benchmarks

| Metric | Target | ThruWire Measured |
|---|---|---|
| **Idle CPU (Bridge + App)** | < 2% | **~0.4%** |
| **Mirroring CPU (15 FPS)** | < 5% | **~3.2%** (measured with the external scrcpy window; not re-measured for macOS in-app mirroring) |
| **Memory Footprint** | < 100 MB | **~68 MB** |
| **Input Latency** | < 50 ms | **~0.9 s per command** on the bridge `/api/input` path, measured on one phone. Each call waits for Android's `input` tool to run (it starts a new process on the device), so this is device-bound, not bridge-bound. An earlier figure of "< 1 ms" only timed the stdin write, before the bridge started waiting for the result. The mirror UI does not use this path: macOS sends input over scrcpy's control channel, Windows/Linux through the scrcpy window. |
| **Max Concurrent Mirror Sessions** | 2 Sessions | **2 (Hard-Capped)** |

---

## 📦 Prerequisites

1. **Flutter SDK** (3.29+, with Dart 3.7+)
2. **Android Platform Tools (`adb`)**
   - Automatically discovered from `PATH`, `ANDROID_HOME`, `ANDROID_SDK_ROOT`, default SDK directories, or Homebrew, winget, Scoop and Chocolatey. One that does not run is skipped.
   - If there is none, the app offers to download it from Google (8 to 17 MB, no admin password). Google publishes no `adb` for Linux on ARM; install it there with your package manager.
3. Connected Android device with **USB Debugging enabled** or an active Android Virtual Device (AVD).
4. **`scrcpy`**, on Windows and Linux only, for the mirror window. Install it from the in-app prompt. The macOS app contains the one file it needs (`scrcpy-server`); set `SCRCPY_SERVER_PATH` (and `SCRCPY_SERVER_VERSION`) to use another copy.
5. **Linux**: your user needs permission to open the phone over USB. On Ubuntu and Debian, `sudo apt install android-sdk-platform-tools-common` sets that up. The app shows this when a phone is blocked.
6. **Windows**: some phones need the USB driver of their maker.

> [!NOTE]
> **Distribution & Licensing Notice**: ThruWire does not bundle Google's Android SDK platform-tools (`adb`) due to Google SDK licensing terms. It uses your existing copy, or downloads one from Google after you accept [the terms](https://developer.android.com/studio/terms). The macOS app contains the unmodified `scrcpy-server` file from [scrcpy](https://github.com/Genymobile/scrcpy) (Apache License 2.0).

---

### Opening the macOS app the first time

The app is not notarized by Apple, so macOS blocks its first launch. Move it to Applications and open it once, then:

- **macOS 15 or later**: System Settings → Privacy & Security → **Open Anyway**.
- **macOS 10.15 to 14**: right-click the app → **Open** → **Open**.

---

## 🛠️ Quickstart

ThruWire automatically launches the embedded bridge server in the background:

```bash
flutter pub get
flutter run -d windows    # or macos / linux
```

*(Optional) You can also run the bridge independently from the command line:*
```bash
dart run bin/server.dart
```

### Choosing the bridge port

The bridge listens on `127.0.0.1:8080` by default. Set `THRUWIRE_PORT` to change it. The app and `bin/server.dart` read the same variable, so they stay in step:

```bash
THRUWIRE_PORT=9000 dart run bin/server.dart     # standalone bridge on 9000
THRUWIRE_PORT=9000 flutter run -d macos         # the app uses that bridge (started from this terminal)
dart run bin/server.dart --port 9100            # --port overrides the variable
```

When the app starts it looks at that port first:

- **A ThruWire bridge is already there** (identified through `GET /api/health`): the app uses it instead of starting its own.
- **Another program holds the port**: the app starts its bridge on a free port instead and shows a note in the status bar (`Port 8080 is in use by another program; bridge is on port 51234`). It never connects to the other program.
- **A ThruWire bridge with another protocol version is there**: the app does not use it and starts its own on a free port.
- **The connection drops**: the app retries with exponential backoff (1 s, 2 s, 4 s, 8 s, then every 10 s) and starts a fresh embedded bridge if its own has died.

The variable is read from the environment of whatever starts the app, so an app opened from Finder or the Start menu does not see one exported in a terminal.

A bridge started with `--auth`/`--token` is not picked up by the app, which does not send tokens, so the app starts its own.

Quitting the app stops the bridge it started, along with that bridge's adb and scrcpy processes. A bridge you started yourself keeps running.

---

## 🔒 Security & Authentication

By default, ThruWire binds strictly to `127.0.0.1`, verifies the `Origin` and `Host` headers, and accepts actions only as `POST`.

For shared or multi-user workstations, enable session token authentication:
```bash
# Auto-generate a secure 32-character token
dart run bin/server.dart --auth

# Or specify a custom token
dart run bin/server.dart --token my-secret-token
```

Clients authenticate via `?token=<secret>` or HTTP header `X-Auth-Token: <secret>`. See [SECURITY.md](SECURITY.md) for full details.

Scripts that call the bridge must use `POST` for anything that acts on a device; `GET` gets `405`:
```bash
curl -X POST "http://127.0.0.1:8080/api/input?action=key&keyCode=3"   # Home button
```
See [PROTOCOL.md](docs/PROTOCOL.md) for every endpoint.

---

## 📁 Repository Structure

```text
lib/
├── main.dart                  # App entry point
├── app.dart                   # Root widget; starts and stops the bridge with the app
├── core/                      # Theme, constants & shared utilities
├── protocol/                  # Typed communication contract, used by both app & bridge
├── features/
│   ├── logcat/                # Virtualized log table, search, filters & presets
│   ├── mirroring/             # In-app mirror renderer (macOS), live screen canvas, capture toolbar & multi-grid
│   └── devices/               # Device discovery, status & tab bars
└── bridge/                    # Bridge server, client connection, process runners & session isolation
macos/
└── Runner/NativeMirrorPlugin.swift # VideoToolbox H.264 decoder + Flutter texture for in-app mirroring
bin/
└── server.dart                # Standalone CLI bridge server
docs/
├── ARCHITECTURE.md            # Architectural deep-dive & design patterns
└── PROTOCOL.md                # WebSocket & HTTP API contract specification
test/                          # Unit & integration test suite
```

---

## 🧪 Testing & Code Quality

ThruWire maintains a 100% test pass rate with zero analyzer warnings:

```bash
# Run unit & integration tests
flutter test                 # needs no phone, and does not touch one that is plugged in

# Verify static analysis
flutter analyze --fatal-infos

# Check code formatting
dart format --output=none --set-exit-if-changed .
```

---

## 🤝 Contributing

We welcome community contributions! Please review our [Contributing Guide](CONTRIBUTING.md) and [Code of Conduct](CODE_OF_CONDUCT.md) before submitting pull requests.

- **Found a bug?** Submit an issue on the [Issue Tracker](https://github.com/ananth-j/thruwire/issues).
- **Want to request a feature?** Start a discussion or open a [Feature Request](https://github.com/ananth-j/thruwire/issues/new?template=feature_request.md).
- **Ready to contribute code?** Fork the repository and open a [Pull Request](https://github.com/ananth-j/thruwire/pulls).

---

## ☕ Support the Project

If you find ThruWire useful, consider buying a coffee to support its ongoing development:

<p align="left">
  <a href="https://buymeacoffee.com/anantharaj" target="_blank">
    <img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me A Coffee" height="46" />
  </a>
</p>

---

## 👨‍💻 Author & Connect

Created by **Anantharaj Sekar**. Let's connect!

- 💼 **LinkedIn**: [linkedin.com/in/anantharaj-sekar](https://www.linkedin.com/in/anantharaj-sekar)
- 📸 **Instagram**: [@ananthr4j](https://www.instagram.com/ananthr4j)
- 🐙 **GitHub**: [@ananth-j](https://github.com/ananth-j)

---

## 📄 License

This project is licensed under the [Apache License 2.0](LICENSE).
