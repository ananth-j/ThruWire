/// Terms people have to accept before they may use adb.
const String kAndroidSdkTermsUrl = 'https://developer.android.com/studio/terms';

enum AdbState { ready, missing, installing }

/// Whether the bridge has an `adb` to work with, and what can be done if not.
class AdbStatus {
  const AdbStatus(
    this.state, {
    this.canInstall = false,
    this.downloadSize,
    this.progress,
    this.message,
  });

  static const AdbStatus ready = AdbStatus(AdbState.ready);

  final AdbState state;

  /// Whether the bridge can download adb itself (`POST /api/adb/install`).
  final bool canInstall;

  /// Size of that download in bytes.
  final int? downloadSize;

  /// Fraction downloaded, from 0 to 1. Null while unpacking and checking.
  final double? progress;

  /// Why the last installation failed, or how to install adb by hand when
  /// [canInstall] is false.
  final String? message;

  factory AdbStatus.fromJson(Map<String, dynamic> json) => AdbStatus(
    // A state this version does not know must not block the app.
    AdbState.values.asNameMap()[json['state']] ?? AdbState.ready,
    canInstall: json['canInstall'] as bool? ?? false,
    downloadSize: json['downloadSize'] as int?,
    progress: (json['progress'] as num?)?.toDouble(),
    message: json['message'] as String?,
  );

  Map<String, dynamic> toJson() => {
    'state': state.name,
    'canInstall': canInstall,
    if (downloadSize != null) 'downloadSize': downloadSize,
    if (progress != null) 'progress': progress,
    if (message != null) 'message': message,
  };

  @override
  bool operator ==(Object other) =>
      other is AdbStatus &&
      state == other.state &&
      canInstall == other.canInstall &&
      downloadSize == other.downloadSize &&
      progress == other.progress &&
      message == other.message;

  @override
  int get hashCode =>
      Object.hash(state, canInstall, downloadSize, progress, message);
}
