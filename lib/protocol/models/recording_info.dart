/// Where a device's screen recording stands on the bridge.
enum RecordingState {
  /// Nothing recorded, nothing to collect.
  idle,

  /// Requested, but the recorder has not proven that it runs yet.
  starting,

  recording,

  /// Being finalised and pulled after a stop request.
  stopping,

  /// Ended by the device itself (Android stops after 3 minutes). The video is
  /// kept until `POST /api/record/stop` collects it.
  finished,
}

/// The recording of one device, as reported in a status message.
class RecordingInfo {
  const RecordingInfo({
    required this.serial,
    required this.state,
    this.startedAt,
    this.limit,
  });

  final String serial;
  final RecordingState state;
  final DateTime? startedAt;

  /// How long the device lets this recording run before ending it by itself,
  /// or null if it does not.
  final Duration? limit;

  factory RecordingInfo.fromJson(Map<String, dynamic> json) {
    final limitSeconds = json['limitSeconds'] as int?;
    return RecordingInfo(
      serial: json['serial'] as String,
      state:
          RecordingState.values.asNameMap()[json['state']] ??
          RecordingState.idle,
      startedAt: DateTime.tryParse(json['startedAt'] as String? ?? ''),
      limit: limitSeconds == null ? null : Duration(seconds: limitSeconds),
    );
  }

  Map<String, dynamic> toJson() => {
    'serial': serial,
    'state': state.name,
    if (startedAt != null) 'startedAt': startedAt!.toIso8601String(),
    if (limit != null) 'limitSeconds': limit!.inSeconds,
  };
}
