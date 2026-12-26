# Security Policy

## Supported Versions

| Version | Supported          |
| ------- | ------------------ |
| 1.0.x   | :white_check_mark: |
| < 1.0   | :x:                |

---

## Reporting a Vulnerability

The ThruWire team takes the security of our application and its users seriously. If you discover a security vulnerability or suspect an issue that compromises the security of ThruWire or host systems, please report it privately.

**Please DO NOT open a public issue.**

To report a vulnerability:
1. Open a confidential report via **GitHub Security Advisories** on the repository, or
2. Email security concerns directly to the project maintainers.

Please include:
- A description of the vulnerability and its potential impact.
- Steps to reproduce or a proof of concept (PoC).
- The operating system and Flutter / Dart version tested.

We will acknowledge receipt within 48 hours and work with you on a timeline for remediation and public disclosure.

---

## Security Model & Hardening

ThruWire interacts with host operating system tools (`adb`, `scrcpy`) to stream Android system logs, video frames, and inject input events. Because it provides privileged communication with attached physical and virtual devices, ThruWire implements the following layered security controls:

### 1. Loopback-Only Binding
The Dart bridge server strictly binds to the IPv4 loopback address (`127.0.0.1`). It refuses connections from external network interfaces (`0.0.0.0`), preventing unauthorized network-adjacent devices from accessing ADB or log streams.

### 2. Origin, Host & Method Checks (CSWSH, CSRF and DNS Rebinding Protection)
To protect against **Cross-Site WebSocket Hijacking (CSWSH)** and unauthorized browser-based requests, the server checks the HTTP `Origin:` header on WebSocket upgrade (`/ws`) and HTTP API endpoints.
Requests originating from external domains (e.g. `https://malicious-website.com`) are immediately rejected with `403 Forbidden`. Only local loopback origins (`localhost`, `127.0.0.1`, `::1`) and native non-browser clients (which omit `Origin`) are accepted.

Browsers omit `Origin` on simple cross-site GETs (an `<img>` tag, for example), so two more checks back this up:
- Every endpoint that changes something or acts on a device accepts only `POST`, which browsers always send with an `Origin` when it is cross-site. Other methods receive `405 Method Not Allowed`.
- Requests whose `Host:` header is not a loopback name receive `403 Forbidden`. This blocks DNS rebinding, where a website makes its own domain resolve to `127.0.0.1`.

### 3. Session Token Authentication
For multi-user environments or shared workstations, the bridge server can be started with token authentication:
```sh
dart run bin/server.dart --auth
# or with an explicit token:
dart run bin/server.dart --token <your-secret-token>
```
When enabled, all HTTP API and WebSocket requests must supply the authentication token via:
- Query parameter: `?token=<secret>`
- HTTP Header: `X-Auth-Token: <secret>`
- HTTP Header: `Authorization: Bearer <secret>`

Unauthenticated requests receive `401 Unauthorized`. Static web assets (HTML/JS/WASM) remain accessible so the client UI can load and negotiate the session token.

### 4. Device Serial Validation & Flag-Injection Protection
All device serial numbers received via HTTP parameters or WebSocket messages are strictly validated:
- Must match pattern: `^[a-zA-Z0-9._:-]{1,64}$`
- Must **not** start with a dash (`-`), preventing command-line argument/flag injection into subcommands like `adb -s <serial>`.
- Invalid serials are rejected with `400 Bad Request` or dropped before process invocation.
- Format is not enough: the serial must also match a device `adb` currently lists as authorized. Otherwise the request is rejected (`404 Not Found` for an unlisted device, `409 Conflict` for an unauthorized or offline one) and no session or `adb` process is created for it. WebSocket commands for such serials are logged and dropped.

### 5. Shell Command Sanitization for Input Injection
Text sent through the bridge `input` command or `POST /api/input` reaches the device shell via `DeviceSession.sendInputText`. The desktop UI does not currently expose typing into the mirror view.
- All ASCII and unicode control characters (including `\r`, `\n`, `\0`, `\x1B`) are stripped to prevent splitting or injecting additional shell commands.
- Spaces are encoded as `%s` according to Android's `input text` syntax.
- All single quotes are escaped with `'\''`, and the final string is single-quoted for POSIX shell execution.

### 6. Resource Limits & Denial-of-Service Defenses
- Hard cap of 2 concurrent scrcpy mirror sessions (`kMaxConcurrentScrcpyWindows = 2`) to protect host CPU and device battery.
- Logcat buffers are strictly bounded (3,000 lines on bridge server, 8,000 lines on frontend) with automatic FIFO pruning and incremental query evaluation to prevent out-of-memory issues.
- Disconnected devices immediately trigger `DeviceSession.dispose()`, cleanly shutting down child ADB and shell processes.

### 7. In-App Mirroring on macOS (not covered by the bridge controls)

macOS mirroring bypasses the bridge, so the bridge token and `Origin` checks do not apply to it. While a mirror pane is open:

- `adb forward` listens on a random `127.0.0.1` port that carries the device's video and control (touch/key injection) channels. Any process running as a local user can connect to it, and a process that connects first could take the video connection or inject input.
- The port and the `scid` in the socket name are random, and the forward and device server are removed when the pane is closed.
- The device-side server is `scrcpy-server`, pushed to `/data/local/tmp/scrcpy-server.jar` and run with shell privileges, the same as scrcpy does.

Do not run the mirror pane on a shared multi-user machine where other local users are not trusted.

### 8. Downloaded Tools
ThruWire downloads `adb` and `scrcpy` only when the user clicks the button for it.
- Version, size and SHA-256 of each file are part of the app (`tool_packages.dart`). A file that does not match is deleted before it is unpacked or run. This also covers the third-party mirror used when GitHub cannot be reached; `adb` is only ever downloaded from Google.
- Archives with paths that lead outside the target folder are refused, and links in them are skipped.
- Tools go into the user's own ThruWire folder. No admin rights are requested.
- ThruWire does not update these tools by itself. A new version comes with a new version of ThruWire.
