import 'package:flutter/material.dart';

import '../../../core/theme/palette.dart';
import '../../mirroring/capture_service.dart';
import '../../mirroring/widgets/record_button.dart';

AppThemeChoice _nextThemeChoice(AppThemeChoice choice) => switch (choice) {
  AppThemeChoice.system => AppThemeChoice.androidStudio,
  AppThemeChoice.androidStudio => AppThemeChoice.light,
  AppThemeChoice.light => AppThemeChoice.darkModern,
  AppThemeChoice.darkModern => AppThemeChoice.vsDark,
  AppThemeChoice.vsDark => AppThemeChoice.system,
};

IconData _themeChoiceIcon(AppThemeChoice choice) => switch (choice) {
  AppThemeChoice.system => Icons.brightness_auto,
  AppThemeChoice.androidStudio => Icons.android,
  AppThemeChoice.light => Icons.light_mode,
  AppThemeChoice.darkModern => Icons.dark_mode,
  AppThemeChoice.vsDark => Icons.contrast,
};

String _themeChoiceLabel(AppThemeChoice choice) => switch (choice) {
  AppThemeChoice.system => 'Theme: Auto (System)',
  AppThemeChoice.androidStudio => 'Theme: Android Studio Darcula',
  AppThemeChoice.light => 'Theme: Modern Light',
  AppThemeChoice.darkModern => 'Theme: Dark Modern',
  AppThemeChoice.vsDark => 'Theme: VS Dark',
};

/// Global device-level vertical rail for actions outside individual log tabs
/// (screenshot, screen recording, live screen mirroring, and app theme).
class GlobalDeviceRail extends StatelessWidget {
  const GlobalDeviceRail({
    super.key,
    required this.themeChoice,
    required this.onScreenshot,
    required this.onToggleRecord,
    required this.onToggleMirror,
    required this.onThemeChoice,
    this.recording = RecordingStatus.idle,
    this.deviceName,
    this.alsoRecording = const [],
    this.isTakingScreenshot = false,
    this.isMirrorOpen = false,
  });

  final AppThemeChoice themeChoice;
  final VoidCallback onScreenshot;
  final VoidCallback onToggleRecord;
  final VoidCallback onToggleMirror;
  final ValueChanged<AppThemeChoice> onThemeChoice;

  /// The recording of the selected device.
  final RecordingStatus recording;
  final String? deviceName;

  /// Names of other devices being recorded.
  final List<String> alsoRecording;
  final bool isTakingScreenshot;
  final bool isMirrorOpen;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      width: 40,
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
      decoration: BoxDecoration(
        color: palette.panel,
        border: Border(left: BorderSide(color: palette.border)),
      ),
      child: Column(
        children: [
          _railButton(
            icon: Icons.camera_alt_outlined,
            tooltip: 'Take Screenshot (Ctrl+Shift+S)',
            onTap: onScreenshot,
            active: isTakingScreenshot,
            palette: palette,
          ),
          const SizedBox(height: 4),
          RecordButton(
            status: recording,
            deviceName: deviceName,
            alsoRecording: alsoRecording,
            onPressed: onToggleRecord,
          ),
          const SizedBox(height: 4),
          _railButton(
            icon: Icons.screen_share_outlined,
            tooltip: 'Toggle Screen Mirror (Ctrl+Shift+M)',
            onTap: onToggleMirror,
            active: isMirrorOpen,
            palette: palette,
          ),
          const Spacer(),
          _railButton(
            icon: _themeChoiceIcon(themeChoice),
            tooltip: _themeChoiceLabel(themeChoice),
            onTap: () => onThemeChoice(_nextThemeChoice(themeChoice)),
            palette: palette,
          ),
          const SizedBox(height: 2),
        ],
      ),
    );
  }

  Widget _railButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    bool active = false,
    required AppPalette palette,
  }) {
    return Tooltip(
      message: tooltip,
      child: SizedBox(
        width: 32,
        height: 32,
        child: IconButton(
          padding: EdgeInsets.zero,
          icon: Icon(
            icon,
            size: 16,
            color: active ? palette.accent : palette.dim,
          ),
          style: IconButton.styleFrom(
            backgroundColor: active ? palette.accentBg : Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(4),
              side: BorderSide(
                color: active ? palette.accent : Colors.transparent,
              ),
            ),
          ),
          onPressed: onTap,
        ),
      ),
    );
  }
}
