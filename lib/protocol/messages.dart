import 'models/adb_status.dart';
import 'models/device_info.dart';
import 'models/log_entry.dart';
import 'models/recording_info.dart';

const int kProtocolVersion = 1;

/// Base class for all messages from the bridge server to its clients.
///
/// Both sides use these classes: the bridge sends [toJson], clients read
/// [BridgeMessage.fromJson]. The wire format is defined here and nowhere else.
sealed class BridgeMessage {
  const BridgeMessage({this.serial});

  /// Device serial this message pertains to, if multiplexed or session-scoped.
  final String? serial;

  Map<String, dynamic> toJson();

  factory BridgeMessage.fromJson(Map<String, dynamic> json) {
    final type = json['type'] as String?;
    final serial = json['serial'] as String? ?? json['device'] as String?;

    switch (type) {
      case 'handshake':
        return HandshakeMessage(
          protocolVersion:
              json['protocolVersion'] as int? ?? json['version'] as int? ?? 1,
          serverVersion: json['serverVersion'] as String?,
          serial: serial,
        );
      case 'history':
        final rawLines = json['lines'] as List? ?? const [];
        return HistoryMessage(
          List<LogEntry>.generate(
            rawLines.length,
            (i) => LogEntry.fromJson(rawLines[i] as Map<String, dynamic>),
            growable: false,
          ),
          serial: serial,
        );
      case 'lines':
        final rawLines = json['lines'] as List? ?? const [];
        return LogBatchMessage(
          List<LogEntry>.generate(
            rawLines.length,
            (i) => LogEntry.fromJson(rawLines[i] as Map<String, dynamic>),
            growable: false,
          ),
          serial: serial,
        );
      case 'clear':
        return ClearMessage(serial: serial);
      case 'status':
        return StatusMessage(
          status: json['status'] as String? ?? '',
          package: json['package'] as String?,
          pid: json['pid'] as int?,
          devices:
              (json['devices'] as List? ?? [])
                  .map((e) => DeviceInfo.fromJson(e as Map<String, dynamic>))
                  .toList(),
          activeDevice: json['device'] as String? ?? serial,
          protocolVersion: json['protocolVersion'] as int? ?? kProtocolVersion,
          isRecording: json['isRecording'] as bool? ?? false,
          packagePids: (json['pids'] as Map<String, dynamic>?)?.map(
            (serial, pids) => MapEntry(
              serial,
              Map<String, int?>.from(pids as Map<String, dynamic>),
            ),
          ),
          recordings:
              (json['recordings'] as List?)
                  ?.map(
                    (e) => RecordingInfo.fromJson(e as Map<String, dynamic>),
                  )
                  .toList(),
          adb: switch (json['adb']) {
            final Map<String, dynamic> adb => AdbStatus.fromJson(adb),
            _ => null,
          },
          serial: serial,
        );
      default:
        return UnknownMessage(json, serial: serial);
    }
  }
}

class HandshakeMessage extends BridgeMessage {
  const HandshakeMessage({
    required this.protocolVersion,
    this.serverVersion,
    super.serial,
  });

  final int protocolVersion;
  final String? serverVersion;

  @override
  Map<String, dynamic> toJson() => {
    'type': 'handshake',
    'protocolVersion': protocolVersion,
    if (serverVersion != null) 'serverVersion': serverVersion,
    if (serial != null) 'serial': serial,
  };
}

class HistoryMessage extends BridgeMessage {
  const HistoryMessage(this.lines, {super.serial});
  final List<LogEntry> lines;

  @override
  Map<String, dynamic> toJson() => {
    'type': 'history',
    if (serial != null) 'serial': serial,
    'lines': [for (final l in lines) l.toJson()],
  };
}

class LogBatchMessage extends BridgeMessage {
  const LogBatchMessage(this.lines, {super.serial});
  final List<LogEntry> lines;

  @override
  Map<String, dynamic> toJson() => {
    'type': 'lines',
    if (serial != null) 'serial': serial,
    'lines': [for (final l in lines) l.toJson()],
  };
}

class ClearMessage extends BridgeMessage {
  const ClearMessage({super.serial});

  @override
  Map<String, dynamic> toJson() => {
    'type': 'clear',
    if (serial != null) 'serial': serial,
  };
}

class StatusMessage extends BridgeMessage {
  const StatusMessage({
    required this.status,
    this.package,
    this.pid,
    required this.devices,
    this.activeDevice,
    this.protocolVersion = kProtocolVersion,
    this.isRecording = false,
    this.packagePids,
    this.recordings,
    this.adb,
    super.serial,
  });

  final String status;
  final String? package;
  final int? pid;
  final List<DeviceInfo> devices;
  final String? activeDevice;
  final int protocolVersion;
  final bool isRecording;

  /// PIDs of all tracked packages by device serial, with null for a package
  /// that is not running. Null as a whole when the bridge does not report it.
  final Map<String, Map<String, int?>>? packagePids;

  /// Every recording that is not idle, on any device. Always complete, so one
  /// that is missing has ended. Null when the bridge does not report them.
  final List<RecordingInfo>? recordings;

  /// Whether the bridge has adb. Null when the bridge does not report it.
  final AdbStatus? adb;

  @override
  Map<String, dynamic> toJson() => {
    'type': 'status',
    'protocolVersion': protocolVersion,
    'status': status,
    'package': package,
    'pid': pid,
    if (packagePids != null) 'pids': packagePids,
    'devices': [for (final d in devices) d.toJson()],
    'device': activeDevice,
    if (serial != null) 'serial': serial,
    'isRecording': isRecording,
    if (recordings != null)
      'recordings': [for (final r in recordings!) r.toJson()],
    if (adb != null) 'adb': adb!.toJson(),
  };
}

class UnknownMessage extends BridgeMessage {
  const UnknownMessage(this.raw, {super.serial});
  final Map<String, dynamic> raw;

  @override
  Map<String, dynamic> toJson() => raw;
}
