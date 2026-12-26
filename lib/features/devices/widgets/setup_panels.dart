import 'package:flutter/material.dart';

import '../../../core/theme/palette.dart';
import '../../../protocol/models/adb_status.dart';

/// Shown instead of the log while the computer has no adb.
class AdbSetupPanel extends StatelessWidget {
  const AdbSetupPanel({
    super.key,
    required this.status,
    required this.onInstall,
    required this.onOpenTerms,
  });

  final AdbStatus status;

  /// Called when the user accepts the terms and wants adb installed.
  final VoidCallback onInstall;
  final VoidCallback onOpenTerms;

  static String _megabytes(num bytes) => '${(bytes / 1000000).round()} MB';

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final body = TextStyle(fontSize: 12.5, color: palette.text, height: 1.45);
    final small = TextStyle(fontSize: 11, color: palette.dim, height: 1.4);
    final size = status.downloadSize;

    if (status.state == AdbState.installing) {
      final progress = status.progress;
      return _SetupCard(
        icon: Icons.download,
        title: 'Installing ADB',
        children: [
          LinearProgressIndicator(
            value: progress,
            minHeight: 4,
            backgroundColor: palette.border,
            valueColor: AlwaysStoppedAnimation<Color>(palette.accent),
          ),
          const SizedBox(height: 10),
          Text(
            progress == null
                ? 'Checking and unpacking...'
                : size == null
                ? 'Downloading... ${(progress * 100).round()}%'
                : 'Downloading... ${_megabytes(size * progress)} of '
                    '${_megabytes(size)}',
            style: body,
          ),
        ],
      );
    }

    if (!status.canInstall) {
      return _SetupCard(
        icon: Icons.usb_off,
        title: 'ADB is not installed',
        children: [
          Text(
            'ThruWire needs adb, the Android Debug Bridge, to talk to your '
            'phone.',
            style: body,
          ),
          const SizedBox(height: 10),
          if (status.message != null)
            SelectableText(status.message!, style: body),
          const SizedBox(height: 10),
          Text('ThruWire continues as soon as it finds adb.', style: small),
        ],
      );
    }

    final error = status.message;
    return _SetupCard(
      icon: Icons.usb_off,
      title: 'ADB is not installed',
      children: [
        Text(
          'ThruWire needs adb, the Android Debug Bridge, to talk to your '
          'phone. It can download it from Google'
          '${size == null ? '' : ' (${_megabytes(size)})'}. '
          'No admin password is needed.',
          style: body,
        ),
        if (error != null) ...[const SizedBox(height: 12), _ErrorBox(error)],
        const SizedBox(height: 14),
        Text(
          'By installing it you accept the Android SDK License Agreement:',
          style: small,
        ),
        SelectableText(
          kAndroidSdkTermsUrl,
          style: small.copyWith(color: palette.text),
        ),
        const SizedBox(height: 16),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 8,
          children: [
            TextButton(
              onPressed: onOpenTerms,
              style: TextButton.styleFrom(foregroundColor: palette.dim),
              child: const Text('Read the terms'),
            ),
            ElevatedButton.icon(
              onPressed: onInstall,
              icon: Icon(
                error == null ? Icons.download : Icons.refresh,
                size: 15,
              ),
              label: Text(error == null ? 'Accept & Install' : 'Retry'),
              style: ElevatedButton.styleFrom(
                backgroundColor: palette.accent,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          'Already have adb, or installing it yourself? ThruWire continues as '
          'soon as it finds it.',
          style: small,
        ),
      ],
    );
  }
}

/// Shown instead of an empty log when Linux does not let adb open the phone.
class UsbPermissionPanel extends StatelessWidget {
  const UsbPermissionPanel({super.key, required this.onCopy});

  /// Called with the command whose copy button was clicked.
  final ValueChanged<String> onCopy;

  static const String debianCommand =
      'sudo apt install android-sdk-platform-tools-common';
  static const String archCommand = 'sudo pacman -S android-udev';

  static const String groupCommand = r'sudo usermod -aG plugdev $LOGNAME';

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final body = TextStyle(fontSize: 12.5, color: palette.text, height: 1.45);
    final small = TextStyle(fontSize: 11, color: palette.dim, height: 1.4);

    return _SetupCard(
      icon: Icons.lock_outline,
      title: 'Linux is blocking access to your phone',
      children: [
        Text(
          'Your phone is connected, but your user may not open it over USB. '
          'Install the USB rules for Android once, in a terminal:',
          style: body,
        ),
        const SizedBox(height: 12),
        Text('Ubuntu, Debian, Mint', style: small),
        _Command(debianCommand, onCopy: onCopy),
        const SizedBox(height: 8),
        Text('Arch, Manjaro', style: small),
        _Command(archCommand, onCopy: onCopy),
        const SizedBox(height: 12),
        Text(
          'Then unplug the phone and connect it again. If it is still blocked '
          'on Ubuntu or Debian, add yourself to the plugdev group, then log '
          'out and back in:',
          style: body,
        ),
        const SizedBox(height: 8),
        _Command(groupCommand, onCopy: onCopy),
      ],
    );
  }
}

class _Command extends StatelessWidget {
  const _Command(this.command, {required this.onCopy});

  final String command;
  final ValueChanged<String> onCopy;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.only(left: 10),
      decoration: BoxDecoration(
        color: palette.bg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: SelectableText(
              command,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                color: palette.text,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Copy',
            icon: Icon(Icons.copy, size: 14, color: palette.dim),
            visualDensity: VisualDensity.compact,
            onPressed: () => onCopy(command),
          ),
        ],
      ),
    );
  }
}

class _ErrorBox extends StatelessWidget {
  const _ErrorBox(this.message);

  final String message;

  @override
  Widget build(BuildContext context) {
    final color =
        context.palette.levelColor['E'] ?? Theme.of(context).colorScheme.error;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: SelectableText(
              message,
              style: TextStyle(fontSize: 11.5, color: color),
            ),
          ),
        ],
      ),
    );
  }
}

class _SetupCard extends StatelessWidget {
  const _SetupCard({
    required this.icon,
    required this.title,
    required this.children,
  });

  final IconData icon;
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Center(
      // The window can be smaller than the card.
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 480),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: palette.panel,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: palette.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(icon, size: 20, color: palette.accent),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: palette.text,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              ...children,
            ],
          ),
        ),
      ),
    );
  }
}
