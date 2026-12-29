# Contributing to ThruWire

Thank you for your interest in contributing to ThruWire! We welcome bug reports, feature requests, documentation improvements, and pull requests.

---

## 1. Code of Conduct

All contributors and participants are expected to adhere to our [Code of Conduct](CODE_OF_CONDUCT.md). Please treat all members of the community with respect and kindness.

---

## 2. Prerequisites & Setup

To build and contribute to ThruWire, you need:
- [Flutter SDK](https://docs.flutter.dev/get-started/install) (3.7 or higher, 3.24+ recommended)
- [Dart SDK](https://dart.dev/get-started) (included with Flutter)
- Android platform-tools (`adb`) installed on your `PATH` or configured via `ANDROID_HOME` or `ADB`.
- Optional: `scrcpy` for mirroring on Windows and Linux. The macOS app contains the `scrcpy-server` file it needs. The test suite does not need it.

### Clone and initialize:
```bash
git clone https://github.com/ananth-j/thruwire.git
cd ThruWire
flutter pub get
```

---

## 3. Architecture & Guidelines

Before making significant changes, please review:
- [Architecture Guide](docs/ARCHITECTURE.md)
- [Communication Protocol](docs/PROTOCOL.md)
- [Security Policy](SECURITY.md)

### Core Rules:
1. **Dumb Pipe Host**: Never introduce host-side video transcoding (e.g., ffmpeg or OpenCV). Keep host CPU below 2% at idle and below 5% during screen mirroring. The bridge never decodes video. The one exception is the macOS app, which decodes the device's H.264 stream with the OS hardware decoder (VideoToolbox) for in-app mirroring. Do not add software decoding or transcoding.
2. **Device Isolation**: All state on the bridge and frontend must be isolated by device serial (`DeviceSession`). Never assume a single global device.
3. **Loopback Only**: Network services must only bind to `127.0.0.1`.
4. **POST for Actions**: A bridge endpoint that changes state or acts on a device must be `POST`. Add it to `_routes` in `bridge_server.dart` with its method; websites can trigger a `GET` without being detected.
5. **One Protocol Definition**: Messages and commands are defined in `lib/protocol/`, and both app and bridge use those classes. Do not build or parse the JSON by hand elsewhere. Raise `kProtocolVersion` only for changes that break existing clients.
6. **Clean Code & Zero Warnings**: Code must produce 0 analyzer issues (`flutter analyze --fatal-infos`).
7. **Desktop Platform Compatibility**: Ensure changes work seamlessly across Windows, macOS, and Linux desktop runners.

---

## 4. Development Workflow

1. **Fork & Branch**: Create a feature branch off `main`:
   ```bash
   git checkout -b feature/my-cool-feature
   ```

2. **Run Tests**:
   Ensure all existing tests pass:
   ```bash
   flutter test
   ```

3. **Verify Formatting & Static Analysis**:
   ```bash
   dart format --output=none --set-exit-if-changed .
   flutter analyze --fatal-infos
   ```

4. **Add Unit Tests**:
   - Write tests for new logic, controllers, and bridge handlers in `test/`.
   - Use `FakeProcessRunner` for bridge process testing to keep tests fast and deterministic without requiring physical devices.
   - Tests must not touch the developer's machine. `test/flutter_test_config.dart` already gives bridges started in tests a missing `adb` and sends exports to a temporary folder. Pass a fake `processRunner` when you create a `LogcatBridgeServer` yourself, since that guard does not cover it.

---

## 5. Pull Request Checklist

Before opening a pull request, ensure:
- [ ] `flutter test` passes 100%.
- [ ] `flutter analyze --fatal-infos` reports 0 issues.
- [ ] `dart format` has been applied to all modified files.
- [ ] New functionality includes unit tests.
- [ ] Documentation has been updated (if protocol, endpoints, or architecture changed).
- [ ] Commit messages are clear and descriptive.
