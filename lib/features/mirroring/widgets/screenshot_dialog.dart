import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/palette.dart';

/// Modal dialog providing preview, disk export, and copy operations for captured screenshots.
class ScreenshotDialog extends StatefulWidget {
  const ScreenshotDialog({
    super.key,
    required this.bytes,
    required this.serial,
    required this.onSave,
    this.onCopy,
  });

  final Uint8List bytes;
  final String? serial;
  final Future<void> Function(Uint8List bytes) onSave;
  final Future<void> Function(Uint8List bytes)? onCopy;

  static Future<void> show({
    required BuildContext context,
    required Uint8List bytes,
    String? serial,
    required Future<void> Function(Uint8List bytes) onSave,
    Future<void> Function(Uint8List bytes)? onCopy,
  }) {
    return showDialog<void>(
      context: context,
      builder:
          (ctx) => ScreenshotDialog(
            bytes: bytes,
            serial: serial,
            onSave: onSave,
            onCopy: onCopy,
          ),
    );
  }

  @override
  State<ScreenshotDialog> createState() => _ScreenshotDialogState();
}

class _ScreenshotDialogState extends State<ScreenshotDialog> {
  bool _isCopying = false;
  bool _copied = false;
  String? _copyError;
  Timer? _copiedResetTimer;

  @override
  void dispose() {
    _copiedResetTimer?.cancel();
    super.dispose();
  }

  Future<void> _handleCopy() async {
    final onCopy = widget.onCopy;
    if (onCopy == null || _isCopying) return;

    setState(() {
      _isCopying = true;
      _copyError = null;
    });

    try {
      await onCopy(widget.bytes);
      if (!mounted) return;
      _copiedResetTimer?.cancel();
      setState(() {
        _isCopying = false;
        _copied = true;
      });
      _copiedResetTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) {
          setState(() => _copied = false);
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isCopying = false;
        _copied = false;
        _copyError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final errorColor =
        palette.levelColor['E'] ?? Theme.of(context).colorScheme.error;

    return CallbackShortcuts(
      bindings:
          widget.onCopy == null
              ? const <ShortcutActivator, VoidCallback>{}
              : <ShortcutActivator, VoidCallback>{
                const SingleActivator(LogicalKeyboardKey.keyC, control: true):
                    _handleCopy,
                const SingleActivator(LogicalKeyboardKey.keyC, meta: true):
                    _handleCopy,
              },
      child: Focus(
        autofocus: true,
        child: Dialog(
          backgroundColor: palette.panel,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: palette.border),
          ),
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 24,
            vertical: 24,
          ),
          child: SizedBox(
            width: 760,
            height: 620,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Header
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
                  child: Row(
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: palette.accent.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: Icon(
                          Icons.photo_camera_outlined,
                          size: 19,
                          color: palette.accent,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Screenshot',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: palette.text,
                              ),
                            ),
                            if (widget.serial != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  widget.serial!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: palette.dim,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: palette.panel,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: palette.border),
                        ),
                        child: Text(
                          '${(widget.bytes.lengthInBytes / 1024).toStringAsFixed(1)} KB',
                          style: TextStyle(fontSize: 11, color: palette.dim),
                        ),
                      ),
                      const SizedBox(width: 10),
                      IconButton(
                        icon: Icon(Icons.close, size: 18, color: palette.dim),
                        tooltip: 'Close',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: palette.border),

                // Preview Image
                Expanded(
                  child: Container(
                    color: Colors.black.withValues(alpha: 0.16),
                    padding: const EdgeInsets.all(20),
                    alignment: Alignment.center,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.black,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: palette.border.withValues(alpha: 0.8),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.25),
                            blurRadius: 18,
                            offset: const Offset(0, 8),
                          ),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(7),
                        child: Image.memory(widget.bytes, fit: BoxFit.contain),
                      ),
                    ),
                  ),
                ),

                if (_copyError != null)
                  Container(
                    margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: errorColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: errorColor.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.error_outline, size: 15, color: errorColor),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _copyError!,
                            style: TextStyle(fontSize: 11, color: errorColor),
                          ),
                        ),
                      ],
                    ),
                  ),

                Divider(height: 1, color: palette.border),

                // Actions
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: Row(
                    children: [
                      const Spacer(),
                      OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: palette.text,
                          side: BorderSide(color: palette.border),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                        ),
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('Close'),
                      ),
                      if (widget.onCopy != null)
                        Padding(
                          padding: const EdgeInsets.only(left: 8),
                          child: Tooltip(
                            message: 'Copy to Clipboard (Ctrl+C)',
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor:
                                    _copied ? palette.accent : palette.text,
                                side: BorderSide(
                                  color:
                                      _copied ? palette.accent : palette.border,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 12,
                                ),
                              ),
                              icon:
                                  _isCopying
                                      ? SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          valueColor:
                                              AlwaysStoppedAnimation<Color>(
                                                palette.accent,
                                              ),
                                        ),
                                      )
                                      : Icon(
                                        _copied ? Icons.check : Icons.copy,
                                        size: 16,
                                      ),
                              label: Text(
                                _isCopying
                                    ? 'Copying...'
                                    : (_copied
                                        ? 'Copied!'
                                        : 'Copy to Clipboard'),
                              ),
                              onPressed: _isCopying ? null : _handleCopy,
                            ),
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: palette.accent,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 12,
                            ),
                          ),
                          icon: const Icon(Icons.download, size: 16),
                          label: const Text('Save to Downloads'),
                          onPressed: () async {
                            Navigator.of(context).pop();
                            await widget.onSave(widget.bytes);
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
