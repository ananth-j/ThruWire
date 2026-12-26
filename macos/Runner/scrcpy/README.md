# scrcpy-server

`scrcpy-server` is the unmodified file from the official
[scrcpy v5.0.1 release](https://github.com/Genymobile/scrcpy/releases/tag/v5.0.1).
ThruWire copies it to the phone to mirror the screen. It is licensed under the
Apache License 2.0; see `LICENSE`.

SHA-256: `764eb6f79811d5211fe9df341120882ba9994c7a61b897d7bf3fb662e53bc536`

To update it, replace the file and change `kScrcpyVersion` and
`kScrcpyServerSha256` in `lib/bridge/server/runners/tool_packages.dart`. The
server only starts when that version is right.
