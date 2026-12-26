import 'messages.dart';

/// Base class for all commands sent by clients to the bridge server.
///
/// Both sides use these classes: clients send [toJson], the bridge reads
/// [BridgeCommand.fromJson].
sealed class BridgeCommand {
  const BridgeCommand({this.serial});

  /// Parses a command, or returns null if its `cmd` is not known.
  /// Throws a [TypeError] if a field has the wrong type.
  static BridgeCommand? fromJson(Map<String, dynamic> json) {
    final serial = (json['serial'] as String?)?.trim();
    switch (json['cmd']) {
      case 'hello':
        return HelloCommand(
          protocolVersion:
              json['protocolVersion'] as int? ?? json['version'] as int? ?? 1,
          clientInfo: json['client'] as String?,
          serial: serial,
        );
      case 'filter':
        final packages = json['packages'] as List?;
        return packages != null
            ? FilterCommand.all(List<String>.from(packages), serial: serial)
            : FilterCommand(json['package'] as String?, serial: serial);
      case 'clear':
        return ClearCommand(serial: serial);
      case 'restart':
        return RestartCommand(serial: serial);
      case 'device':
        return DeviceCommand(serial == null || serial.isEmpty ? null : serial);
      case 'scrcpy':
        return ScrcpyCommand(serial: serial);
      case 'input':
        return InputCommand.fromJson(json);
      default:
        return null;
    }
  }

  /// Optional device serial target for this command.
  final String? serial;

  Map<String, dynamic> toJson();
}

/// Command to initialize the handshake and verify protocol version compatibility.
class HelloCommand extends BridgeCommand {
  const HelloCommand({
    this.protocolVersion = kProtocolVersion,
    this.clientInfo,
    super.serial,
  });

  final int protocolVersion;
  final String? clientInfo;

  @override
  Map<String, dynamic> toJson() => {
    'cmd': 'hello',
    'protocolVersion': protocolVersion,
    if (clientInfo != null) 'client': clientInfo,
    if (serial != null) 'serial': serial,
  };
}

/// Command telling the bridge which application packages to track PIDs for.
class FilterCommand extends BridgeCommand {
  /// Follows a single package, or none if [package] is null.
  const FilterCommand(this.package, {super.serial}) : packages = null;

  /// Follows every package in [packages], replacing this client's previous
  /// set for the device.
  const FilterCommand.all(List<String> this.packages, {super.serial})
    : package = null;

  final String? package;
  final List<String>? packages;

  @override
  Map<String, dynamic> toJson() => {
    'cmd': 'filter',
    if (packages != null) 'packages': packages else 'package': package,
    if (serial != null) 'serial': serial,
  };
}

/// Command to clear the logcat buffer on the device and server.
class ClearCommand extends BridgeCommand {
  const ClearCommand({super.serial});

  @override
  Map<String, dynamic> toJson() => {
    'cmd': 'clear',
    if (serial != null) 'serial': serial,
  };
}

/// Command to restart the adb logcat process on the bridge.
class RestartCommand extends BridgeCommand {
  const RestartCommand({super.serial});

  @override
  Map<String, dynamic> toJson() => {
    'cmd': 'restart',
    if (serial != null) 'serial': serial,
  };
}

/// Command to select an active device serial on the bridge. A null
/// [targetSerial] returns to following the first available device.
class DeviceCommand extends BridgeCommand {
  const DeviceCommand(this.targetSerial, {super.serial});

  final String? targetSerial;

  @override
  Map<String, dynamic> toJson() => {
    'cmd': 'device',
    'serial': targetSerial ?? '',
  };
}

/// Command to launch external scrcpy window.
class ScrcpyCommand extends BridgeCommand {
  const ScrcpyCommand({super.serial});

  @override
  Map<String, dynamic> toJson() => {
    'cmd': 'scrcpy',
    if (serial != null) 'serial': serial,
  };
}

/// Command to send interactive touch/key input to the device.
///
/// The same fields are accepted as the body or query of `POST /api/input`.
class InputCommand extends BridgeCommand {
  const InputCommand.tap({required this.x, required this.y, super.serial})
    : action = 'tap',
      x1 = null,
      y1 = null,
      x2 = null,
      y2 = null,
      durationMs = null,
      keyCode = null,
      text = null;

  const InputCommand.swipe({
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
    this.durationMs = kDefaultSwipeMs,
    super.serial,
  }) : action = 'swipe',
       x = null,
       y = null,
       keyCode = null,
       text = null;

  const InputCommand.key({required this.keyCode, super.serial})
    : action = 'key',
      x = null,
      y = null,
      x1 = null,
      y1 = null,
      x2 = null,
      y2 = null,
      durationMs = null,
      text = null;

  const InputCommand.text({required this.text, super.serial})
    : action = 'text',
      x = null,
      y = null,
      x1 = null,
      y1 = null,
      x2 = null,
      y2 = null,
      durationMs = null,
      keyCode = null;

  /// Reads a command that may be incomplete; check [isComplete] before use.
  /// Numbers may also be given as strings, as they are in a query string.
  InputCommand.fromJson(Map<String, dynamic> json)
    : action = json['action']?.toString(),
      x = _toInt(json['x']),
      y = _toInt(json['y']),
      x1 = _toInt(json['x1']),
      y1 = _toInt(json['y1']),
      x2 = _toInt(json['x2']),
      y2 = _toInt(json['y2']),
      durationMs = _toInt(json['durationMs']),
      keyCode = _toInt(json['keyCode']),
      text = json['text']?.toString(),
      super(serial: json['serial']?.toString().trim());

  static const int kDefaultSwipeMs = 300;

  static int? _toInt(Object? value) =>
      value is num ? value.toInt() : int.tryParse('$value');

  final String? action;
  final int? x;
  final int? y;
  final int? x1;
  final int? y1;
  final int? x2;
  final int? y2;
  final int? durationMs;
  final int? keyCode;
  final String? text;

  /// Whether [action] is one the bridge can perform.
  bool get isKnownAction =>
      const {'tap', 'swipe', 'key', 'text'}.contains(action);

  /// Whether every parameter [action] needs is present.
  bool get isComplete => switch (action) {
    'tap' => x != null && y != null,
    'swipe' => x1 != null && y1 != null && x2 != null && y2 != null,
    'key' => keyCode != null,
    'text' => text != null,
    _ => false,
  };

  @override
  Map<String, dynamic> toJson() => {
    'cmd': 'input',
    'action': action,
    if (serial != null) 'serial': serial,
    if (x != null) 'x': x,
    if (y != null) 'y': y,
    if (x1 != null) 'x1': x1,
    if (y1 != null) 'y1': y1,
    if (x2 != null) 'x2': x2,
    if (y2 != null) 'y2': y2,
    if (durationMs != null) 'durationMs': durationMs,
    if (keyCode != null) 'keyCode': keyCode,
    if (text != null) 'text': text,
  };
}
