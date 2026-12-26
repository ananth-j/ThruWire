import 'package:flutter/material.dart';

import '../../../core/theme/palette.dart';
import '../capture_service.dart';

/// Starts and stops the screen recording of the selected device and shows
/// where it stands. Does not react to clicks while starting or saving.
class RecordButton extends StatelessWidget {
  const RecordButton({
    super.key,
    required this.status,
    required this.onPressed,
    this.deviceName,
    this.alsoRecording = const [],
  });

  final RecordingStatus status;
  final VoidCallback onPressed;

  /// The selected device, which [status] is about.
  final String? deviceName;

  /// Other devices being recorded at the moment.
  final List<String> alsoRecording;

  /// How long before the device ends the recording the tooltip says so.
  static const Duration limitWarning = Duration(seconds: 20);

  static const Color _red = Color(0xFFE53935);

  String get _tooltip {
    final on = deviceName == null ? '' : ' on $deviceName';
    final text = switch (status.phase) {
      RecordingPhase.idle => 'Record Screen$on (Ctrl+Shift+R)',
      RecordingPhase.starting => 'Starting the recording$on...',
      RecordingPhase.recording =>
        '● REC ${_clock(status.elapsed)}$on$_limitNote — '
            'Click to Stop (Ctrl+Shift+R)',
      RecordingPhase.saving => 'Saving the recording$on...',
    };
    return alsoRecording.isEmpty
        ? text
        : '$text\nAlso recording: ${alsoRecording.join(', ')}';
  }

  String get _limitNote {
    final limit = status.limit;
    if (limit == null) return '';
    final left = limit - status.elapsed;
    if (left > limitWarning) return ' (Max ${limit.inMinutes}m)';
    return ' (ends by itself in ${left.isNegative ? 0 : left.inSeconds}s)';
  }

  static String _clock(Duration d) =>
      '${d.inMinutes.toString().padLeft(2, '0')}:'
      '${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final phase = status.phase;
    final isRecording = phase == RecordingPhase.recording;
    final isBusy =
        phase == RecordingPhase.starting || phase == RecordingPhase.saving;

    return Tooltip(
      message: _tooltip,
      child: SizedBox(
        width: 32,
        height: 32,
        child: IconButton(
          padding: EdgeInsets.zero,
          icon:
              isBusy
                  ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: _red,
                    ),
                  )
                  : Icon(
                    isRecording ? Icons.stop_circle : Icons.fiber_manual_record,
                    size: 16,
                    color: isRecording ? _red : context.palette.dim,
                  ),
          style: IconButton.styleFrom(
            backgroundColor:
                isRecording ? _red.withValues(alpha: 0.15) : Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(4),
              side: BorderSide(color: isRecording ? _red : Colors.transparent),
            ),
          ),
          onPressed: isBusy ? null : onPressed,
        ),
      ),
    );
  }
}
