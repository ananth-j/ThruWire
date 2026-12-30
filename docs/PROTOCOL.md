# ThruWire Communication Protocol Specification

**Current Protocol Version**: `1`

The ThruWire protocol defines the communication contract between the Flutter UI client and the Dart Bridge Server.

---

## 1. Transport Layers & Endpoints

All communication takes place over loopback (`127.0.0.1`).

| Endpoint | Method / Protocol | Description | Authentication |
|---|---|---|---|
| `/ws` | WebSocket | Bidirectional JSON for log streaming and device commands. | Optional token via query parameter or header. |
| `/api/health` | HTTP GET | Identifies the server as a ThruWire bridge (`app`, `protocolVersion`, `serverVersion`) so clients can tell it from any other program on the port. | Optional token. Same Origin check as every endpoint. |
| `/api/screenshot` | HTTP GET | Returns raw `image/png` bytes directly from `screencap -p`. | Optional token. |
| `/api/record/start` | HTTP POST | Initiates native hardware `screenrecord` on the device. | Optional token. |
| `/api/record/stop` | HTTP POST | Sends SIGINT to screenrecord on device, pulls MP4, cleans up temp file. | Optional token. |
| `/api/adb/status` | HTTP GET | Tells whether the bridge has an `adb`, and whether it can download one (§6.9). | Optional token. |
| `/api/adb/install` | HTTP POST | Downloads `adb` from Google after the user accepted the terms (§6.9). | Optional token. |
| `/api/scrcpy/launch`| HTTP POST | Launches the native `scrcpy` client for the selected device. | Optional token. Windows/Linux only; macOS mirrors in-app (§8). |
| `/api/scrcpy/stop` | HTTP POST | Stops the scrcpy process for the selected device. | Optional token. |
| `/api/scrcpy/status` | HTTP GET | Queries whether scrcpy binary is installed on host with version info. | Optional token. |
| `/api/scrcpy/install` | HTTP POST | Automatically downloads and installs scrcpy to local user tools directory. | Optional token. |
| `/api/input` | HTTP POST | Injects tap, swipe, keyevent, or text into the persistent device shell. | Optional token. |

---

## 2. Authentication & Origin Security

When token authentication is enabled (`--auth` or `--token <secret>`):
1. **Query Parameter**: `?token=<secret>`
2. **HTTP Header**: `X-Auth-Token: <secret>`
3. **HTTP Header**: `Authorization: Bearer <secret>`

Requests from external web browsers with an untrusted `Origin:` header receive `403 Forbidden`. Requests without valid tokens receive `401 Unauthorized`.

Two further rules apply whether or not tokens are enabled:

- **Host**: requests whose `Host:` header is not `localhost`, `127.0.0.1` or `::1` receive `403 Forbidden`. This stops DNS rebinding, where a website points its own domain at loopback.
- **Method**: each endpoint accepts only the method listed above; anything else receives `405 Method Not Allowed` with an `Allow` header. Everything with a side effect is POST-only, because browsers can send a cross-site GET without an `Origin` header but never a cross-site POST.

---

## 3. Handshake & Version Negotiation

Upon connecting to `/ws`, the bridge server immediately emits:
```json
{
  "type": "handshake",
  "protocolVersion": 1,
  "serverVersion": "1.0.1"
}
```

Clients may transmit a `hello` handshake command to negotiate capabilities:
```json
{
  "cmd": "hello",
  "protocolVersion": 1,
  "client": "ThruWire-flutter-v1"
}
```

The client enforces the version: the ThruWire app disconnects from a bridge whose `protocolVersion` differs from its own and says so in the status bar. The bridge only logs a mismatch reported in `hello`.

---

## 4. Server to Client Messages (`BridgeMessage`)

The classes in `lib/protocol/` define this format for both sides. Adding an optional field or a new message type keeps the version at `1`: clients should ignore what they do not know.

Every message optionally contains a `serial` field to identify the origin device session during multi-device operation.

### A. `status`
Broadcast when server state, active device, package PID, connected devices, or a recording changes. Also sent to each client when it connects.
```json
{
  "type": "status",
  "status": "connected",
  "protocolVersion": 1,
  "serial": "emulator-5554",
  "package": "com.example.app",
  "pid": 12345,
  "pids": {
    "emulator-5554": { "com.example.app": 12345, "com.example.other": null }
  },
  "device": "emulator-5554",
  "isRecording": true,
  "devices": [
    {
      "serial": "emulator-5554",
      "model": "sdk_gphone64_arm64",
      "authorized": true,
      "state": "device"
    }
  ],
  "adb": { "state": "ready", "canInstall": false },
  "recordings": [
    {
      "serial": "emulator-5554",
      "state": "recording",
      "startedAt": "2026-12-24T12:00:00.000",
      "limitSeconds": 180
    }
  ]
}
```

`pids` holds the PID of every package any client asked to track (see the `filter` command), by device serial. A package that is not running is `null`. `package` and `pid` describe the single package last set through `"package"` on the active device, for clients that follow only one.

`recordings` lists every device whose recording is not idle. The list is always complete, so a recording that is missing from it has ended. That is also how a client finds out what changed while it was not connected. `isRecording` covers only the active device.

| `state` | Meaning |
|---|---|
| `starting` | Requested, but the recorder has not proven that it runs yet. Takes a second or two, longer when the bridge falls back to scrcpy. |
| `recording` | In progress. |
| `stopping` | Being finalized and pulled after a stop request. |
| `finished` | Ended by the device itself. The video is kept until `POST /api/record/stop` collects it. |

`startedAt` is the bridge host's local time, without a UTC offset. `limitSeconds` is how long the device lets the recording run: Android stops `screenrecord` after 3 minutes. It is left out when there is no limit, as with the scrcpy fallback. Both are left out when they are not known.

`state` of a device is what `adb devices` calls it: `device`, `unauthorized`, `offline`, or `no permissions` when Linux does not let `adb` open the phone. Only a device in state `device` is `authorized`.

`adb` tells whether the bridge has an `adb` to work with. While it does not, `status` is `adb not installed` and `devices` is empty.

| `adb` field | Meaning |
|---|---|
| `state` | `ready`, `missing` or `installing`. |
| `canInstall` | Whether `POST /api/adb/install` can download it on this computer. |
| `downloadSize` | Size of that download in bytes. |
| `progress` | From 0 to 1 while downloading. Left out while the file is checked and unpacked. |
| `message` | With `missing`: why the last installation failed, or how to install `adb` by hand. |

The bridge looks for `adb` every 5 seconds while it is missing, so one the user installs is picked up without a restart.

### B. `lines` (Batch Ingestion)
Batched log lines flushed periodically (every 100ms) to avoid single-line WebSocket overhead.
```json
{
  "type": "lines",
  "serial": "emulator-5554",
  "lines": [
    {
      "seq": 1042,
      "time": "10-18 12:45:00.123",
      "pid": 12345,
      "tid": 12345,
      "level": "I",
      "tag": "MainActivity",
      "msg": "Application initialized",
      "pkg": "com.example.app"
    }
  ]
}
```

Entries do not repeat the device serial; it is on the message. The same applies to `history`.

### C. `history`
Recent log lines of the active device (up to 3,000). Sent to each client when it connects, and to all clients when a `device` command selects a device.
```json
{
  "type": "history",
  "serial": "emulator-5554",
  "lines": [ ... ]
}
```

### D. `clear`
Instructs the client to reset its log view for a given device.
```json
{
  "type": "clear",
  "serial": "emulator-5554"
}
```

---

## 5. Client to Server Commands (`BridgeCommand`)

Commands may include an optional `"serial"` field to target a specific connected device. If omitted, the command applies to the currently active device.

A command that cannot be parsed, or has a field of the wrong type, is logged and dropped. The connection stays open.

### A. `filter`
Tells the bridge which application packages to track PIDs for on a device. `packages` replaces the set this client sent before for that device (an empty list clears it). Clients do not affect each other's sets, and a client's sets are dropped when it disconnects.

```json
{
  "cmd": "filter",
  "packages": ["com.example.app", "com.example.other"],
  "serial": "emulator-5554"
}
```

The single-package form is equivalent to a list of one, or to an empty list when `package` is `null`:
```json
{
  "cmd": "filter",
  "package": "com.example.app",
  "serial": "emulator-5554"
}
```

### B. `device`
Selects the active device. An empty or missing `serial` clears the selection, and the bridge goes back to the first available device.
```json
{
  "cmd": "device",
  "serial": "emulator-5554"
}
```

### C. `clear`
Clears device logcat buffer (`adb logcat -c`) and server in-memory ring buffer.
```json
{
  "cmd": "clear",
  "serial": "emulator-5554"
}
```

### D. `restart`
Restarts the underlying `adb logcat` process for the specified device.
```json
{
  "cmd": "restart",
  "serial": "emulator-5554"
}
```

### E. `scrcpy`
Launches scrcpy for the device. The desktop frontend embeds its native window on Windows. Not used on macOS, where mirroring is in-app (see §8).
```json
{
  "cmd": "scrcpy",
  "serial": "emulator-5554"
}
```

### F. `input`
Injects user input events into the device shell via stdin.

- **Tap**:
  ```json
  {
    "cmd": "input",
    "action": "tap",
    "x": 540,
    "y": 960,
    "serial": "emulator-5554"
  }
  ```

- **Swipe / Drag**:
  ```json
  {
    "cmd": "input",
    "action": "swipe",
    "x1": 540,
    "y1": 1500,
    "x2": 540,
    "y2": 500,
    "durationMs": 300,
    "serial": "emulator-5554"
  }
  ```

- **Key Event**:
  ```json
  {
    "cmd": "input",
    "action": "key",
    "keyCode": 4,
    "serial": "emulator-5554"
  }
  ```
  *(4 = Back, 3 = Home, 187 = App Switcher, 24 = Vol+, 25 = Vol-, 26 = Power)*

- **Text**:
  ```json
  {
    "cmd": "input",
    "action": "text",
    "text": "Hello Android",
    "serial": "emulator-5554"
  }
  ```

---

## 6. HTTP Media, Control & Capture Endpoints

All HTTP endpoints support optional token authentication via query parameter `?token=<secret>` or HTTP header `X-Auth-Token: <secret>`.

Requests are served independently: a slow or failing one does not hold up or stop the others.

### 6.1 Screenshots: `GET /api/screenshot`
Captures an uncompressed, lossless screenshot directly from the device via `adb exec-out screencap -p`.

- **Query Parameters**:
  - `serial` *(optional)*: Target device serial. Defaults to the active device.
- **Success Response**: HTTP `200 OK`
  - `Content-Type: image/png`
  - Body: Binary PNG image bytes.
- **Error Responses**:
  - `400 Bad Request`: Device serial missing or invalid format.
  - `404 Not Found`: The serial is well-formed but is not a device `adb` currently lists.
  - `409 Conflict`: The device is listed but not usable (`unauthorized` or `offline`).
  - `500 Internal Server Error`: `screencap` command failed on device.

---

### 6.2 Hardware Video Recording: `POST /api/record/start`
Starts native hardware-accelerated H.264 recording directly on the Android device via `screenrecord` without host CPU re-encoding overhead.

- **Query Parameters**:
  - `serial` *(optional)*: Target device serial.
  - `bitRate` *(optional)*: Video bit rate in bits per second (default: `6000000` = 6 Mbps).
- **Success Response**: HTTP `200 OK`
  ```json
  {
    "status": "recording",
    "serial": "emulator-5554",
    "startedAt": "2026-11-14T12:00:00.000"
  }
  ```
- **Error Responses**:
  - `409 Conflict`: The device is already recording, has a finished recording that was not collected yet, or is listed but not usable.
  - `500 Internal Server Error`: Neither `screenrecord` nor the scrcpy fallback could start.

---

### 6.3 Video Finalization & Pull: `POST /api/record/stop`
Stops an in-progress hardware screen recording by sending `SIGINT` (`pkill -2 screenrecord`) on the device. Waits for the MP4 `moov` atom container to finalize cleanly, pulls the completed MP4 to the host via `adb pull`, deletes the temporary file on `/sdcard/`, and streams the video bytes to the client.

It also collects a recording the device already ended by itself (state `finished`). Concurrent calls share one stop and all receive the video.

**Known limits.** The file on the device is deleted even when `adb pull` fails, so that recording is lost. Unplugging the device while it is recording loses the video too.

- **Query Parameters**:
  - `serial` *(optional)*: Target device serial.
- **Success Response**: HTTP `200 OK`
  - `Content-Type: video/mp4`
  - `Content-Disposition: attachment; filename="thruwire_<serial>_<timestamp>.mp4"`
  - Body: Complete MP4 video bytes.
- **Error Responses**:
  - `400 Bad Request`: Device serial missing, invalid format, or no active recording session for the specified device.
  - `500 Internal Server Error`: Failed to pull or finalize MP4 file.

---

### 6.4 External Scrcpy Launch: `POST /api/scrcpy/launch`
Launches the native `scrcpy` client for the target device. On Windows, ThruWire embeds the native scrcpy window directly into the mirror pane; on Linux, it launches as a standalone window. macOS does not use this endpoint: the app mirrors in-app by talking to `scrcpy-server` directly (see ARCHITECTURE.md §2.2).

- **Query Parameters**:
  - `serial` *(optional)*: Target device serial.
- **Success Response**: HTTP `200 OK`
  ```json
  {
    "status": "launched",
    "serial": "emulator-5554",
    "pid": 12345
  }
  ```
- **Not Installed Response**: HTTP `200 OK`
  ```json
  {
    "status": "not_installed",
    "message": "scrcpy is not installed on this system. You can install it automatically in ThruWire."
  }
  ```
- **Error Responses**:
  - `400 Bad Request`: Device serial missing or invalid format.
  - `404 Not Found`: The serial is well-formed but is not a device `adb` currently lists.
  - `409 Conflict`: The device is listed but not usable (`unauthorized` or `offline`).
  - `500 Internal Server Error`: Process execution failure when launching scrcpy.

---

### 6.5 Scrcpy Process Stop: `POST /api/scrcpy/stop`
Terminates an active scrcpy process instance for the given device.

- **Query Parameters**:
  - `serial` *(optional)*: Target device serial.
- **Success Response**: HTTP `200 OK`
  ```json
  {
    "status": "stopped"  // or "not_running" if no session was active
  }
  ```

---

### 6.6 Scrcpy Binary Status: `GET /api/scrcpy/status`
Queries the host system to determine if `scrcpy` is available on the `PATH` or in local app cache directories.

- **Success Response**: HTTP `200 OK`
  ```json
  {
    "installed": true,
    "path": "C:\\Users\\User\\AppData\\Local\\ThruWire\\tools\\scrcpy\\scrcpy.exe",
    "version": "v5.0.1"  // the release the installer targets, not a detected version
  }
  ```

---

### 6.7 Scrcpy Auto-Installer: `POST /api/scrcpy/install`
Automatically downloads the official pre-built `scrcpy` binary release archive from GitHub, checks its SHA-256, and configures the executable in the local tools cache. Calls made while an install is running wait for it and get its result. The cache is `%LOCALAPPDATA%\ThruWire\tools\scrcpy` on Windows, `~/Library/Application Support/ThruWire/tools/scrcpy` on macOS, `~/.local/share/ThruWire/tools/scrcpy` on Linux.

- **Success Response**: HTTP `200 OK`
  ```json
  {
    "status": "ok",
    "path": "C:\\Users\\User\\AppData\\Local\\ThruWire\\tools\\scrcpy\\scrcpy.exe",
    "version": "v5.0.1"
  }
  ```

---

### 6.8 Shell Input Forwarding: `POST /api/input`
Injects interactive touch, swipe, key, or text events into the persistent `adb shell` process. The response is sent after the command has run on the device, which takes about a second per command because Android starts a new process for each `input` call. Commands for one device run one at a time, in the order received. The desktop UI does not call this endpoint: input is handled by the scrcpy window (Windows/Linux) or the in-app scrcpy control channel (macOS).

- **Payload** (JSON body or query parameters):
  - **Tap**: `{"action": "tap", "x": 540, "y": 960, "serial": "emulator-5554"}`
  - **Swipe**: `{"action": "swipe", "x1": 540, "y1": 1500, "x2": 540, "y2": 500, "durationMs": 300, "serial": "emulator-5554"}`
  - **Key**: `{"action": "key", "keyCode": 4, "serial": "emulator-5554"}`
  - **Text**: `{"action": "text", "text": "Hello", "serial": "emulator-5554"}`
- **Success Response**: HTTP `200 OK`
  ```json
  {
    "status": "ok",
    "action": "tap"
  }
  ```
  `"status": "ok"` means the command **ran to completion in the device shell and exited 0**. The bridge appends an `echo` of the exit status to each command and waits for it, so a write that was merely queued, or a shell that died, is never reported as success. It does not prove the app received the event: Android's `input` tool exits 0 for some rejected arguments. A command that has not finished within 5 seconds of being sent (plus the swipe duration) counts as failed and the shell is restarted.
- **Error Responses** (body is JSON `{"status": "error", "action": "...", "message": "..."}`):
  - `400 Bad Request`: Serial missing or malformed, unknown `action`, or missing/invalid parameters for the action.
  - `404 Not Found` / `409 Conflict`: Unknown or unusable device (see below).
  - `500 Internal Server Error`: The command was sent but failed on the device, the shell died, or it timed out.

---

### 6.9 ADB Installation: `GET /api/adb/status`, `POST /api/adb/install`
`status` returns the `adb` object described in §4 A, plus `path` when there is an `adb`.

`install` downloads a fixed version of Google's platform-tools, checks its SHA-256, tries it out and puts it into ThruWire's tools folder. The bridge then uses it without a restart. On macOS 10.15, where Google's current `adb` does not run, it uses the one from the scrcpy release. Progress is reported through `status` messages. Calls made while an installation is running wait for it and get the same result.

- **Query Parameters**:
  - `acceptLicense=true` *(required)*: The user accepted the [Android SDK License Agreement](https://developer.android.com/studio/terms). Do not send it without asking them.
- **Success Response**: HTTP `200 OK`, also when there already was an `adb`
  ```json
  { "status": "ok", "path": "/home/me/.local/share/ThruWire/tools/platform-tools/adb" }
  ```
- **Error Responses**, with a `message` for the user:
  - `400 Bad Request`: `acceptLicense=true` is missing.
  - `500 Internal Server Error`: The download failed, was not the expected file or does not run, or there is none for this computer.

---

## 7. HTTP Status & Error Codes

| Status Code | Meaning | Cause |
|---|---|---|
| `200 OK` | Success | Request succeeded and returned expected data. |
| `400 Bad Request` | Invalid Arguments | Missing or malformed device serial, unparseable input coordinates, a malformed query string, or stopping a recording when there is none. |
| `401 Unauthorized` | Auth Required | Server started with `--auth` / `--token`, but request lacked valid token credentials. |
| `403 Forbidden` | Origin / Host Rejected | Browser `Origin:` header check failed (CSWSH defense), or the `Host:` header is not a loopback name. |
| `404 Not Found` | Unknown Endpoint / Device | Requested URI path is not registered, **or** the device serial is well-formed but not listed by `adb`. |
| `405 Method Not Allowed` | Wrong Method | The endpoint exists but does not accept this HTTP method. |
| `409 Conflict` | Device Not Ready | The device is listed by `adb` but `unauthorized` or `offline`, it is already recording, or its last recording has not been collected. |
| `500 Internal Error` | Execution Failure | Subprocess failure, ADB communication error, or an unexpected error in the bridge. It affects only that request. |
| `503 Service Unavailable` | Shutting Down | The bridge is stopping. |

**Device whitelist.** A serial must pass the format check (400) *and* match a device `adb` currently lists as authorized, otherwise nothing is run for it (404/409) and no session or `adb` process is created. This applies to the HTTP endpoints above that act on a device and to the WebSocket commands `filter`, `clear`, `restart`, `scrcpy` and `input` (those are logged and dropped, since a WebSocket command has no reply). `POST /api/record/stop` and `POST /api/scrcpy/stop` only wind down an existing session, so they skip the device check and keep working just after a device is unplugged.

---

## 8. In-App Mirroring (macOS): `scrcpy-server` Direct Channel

On macOS the app does not use `/api/scrcpy/*` or the bridge for video. `NativeMirrorSession` talks to `scrcpy-server` itself.

### 8.1 Session setup

1. `adb -s <serial> push <scrcpy-server> /data/local/tmp/scrcpy-server.jar`

2. `adb -s <serial> forward tcp:0 localabstract:scrcpy_<scid>` (`scid` is a random 31-bit value; adb prints the chosen local port).

3. `adb -s <serial> shell CLASSPATH=/data/local/tmp/scrcpy-server.jar app_process / com.genymobile.scrcpy.Server <version> scid=<scid> tunnel_forward=true audio=false control=true video_codec=h264 max_size=1920 video_bit_rate=8000000 send_dummy_byte=true log_level=info`

4. Connect to the forwarded port twice: the first connection is the video socket (the server sends one dummy byte on it), the second is the control socket. `<version>` must equal the server build. For the `scrcpy-server` inside the macOS app it is known; for any other copy it is read from `scrcpy --version`, the install folder name (`...-vX.Y.Z`), or `SCRCPY_SERVER_VERSION`.

The server file is found via `SCRCPY_SERVER_PATH`, the resolved scrcpy binary's folder, or the ThruWire tools directory.

### 8.2 Video stream (big-endian)

After the dummy byte: 64-byte device name, then a stream header, then packets. The layout differs by scrcpy version and is detected from the stream:

| | scrcpy 3.x | scrcpy 5.x |
|---|---|---|
| Header | codec(4) width(4) height(4) | codec(4) `0x80000000`(4) width(4) height(4) |
| Packet header | flags+pts(8) size(4) | flags+pts(8) size(4) |
| Config flag | bit 63 | bit 62 |
| Key-frame flag | bit 62 | bit 61 |
| Resize | not sent | packet with bit 63 set: width(4) height(4), no payload (inferred from the initial header; not observed on a device) |

Payloads are Annex-B H.264 and are forwarded unchanged to the native decoder.

### 8.3 Control messages (client to server)

| Message | Type | Layout |
|---|---|---|
| Inject keycode | `0` | action(1) keycode(4) repeat(4) metastate(4) |
| Inject touch | `2` | action(1) pointerId(8) x(4) y(4) width(2) height(2) pressure(2) actionButton(4) buttons(4) |
| Inject scroll | `3` | x(4) y(4) width(2) height(2) hscroll(2) vscroll(2) buttons(4) |

Touch and keycode messages were verified against scrcpy 3.3.4 and 5.0.1 on a device; scroll was not. Touch actions: `0` down, `1` up, `2` move. The UI sends Back (4), Home (3) and App Switch (187).
