/// [DeviceInfo.state] of a phone Linux does not let adb open.
const String kNoPermissionsState = 'no permissions';

/// Representation of an attached Android device or emulator.
class DeviceInfo {
  const DeviceInfo({
    required this.serial,
    this.model,
    this.authorized = true,
    this.state,
  });

  final String serial;
  final String? model;
  final bool authorized;

  /// What adb calls the state of the device (`device`, `unauthorized`,
  /// `offline`, [kNoPermissionsState]); null when the bridge does not say.
  final String? state;

  bool get lacksUsbPermission => state == kNoPermissionsState;

  factory DeviceInfo.fromJson(Map<String, dynamic> j) => DeviceInfo(
    serial: j['serial'] as String,
    model: j['model'] as String?,
    authorized: j['authorized'] as bool? ?? true,
    state: j['state'] as String?,
  );

  Map<String, dynamic> toJson() => {
    'serial': serial,
    'model': model,
    'authorized': authorized,
    if (state != null) 'state': state,
  };

  String get label {
    if (lacksUsbPermission) return '$serial [No USB permission]';
    if (state == 'offline') return '$serial [Offline]';
    if (!authorized) return '$serial [Unauthorized]';
    return model == null ? serial : '$model ($serial)';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DeviceInfo &&
          runtimeType == other.runtimeType &&
          serial == other.serial &&
          model == other.model &&
          authorized == other.authorized &&
          state == other.state;

  @override
  int get hashCode => Object.hash(serial, model, authorized, state);
}
