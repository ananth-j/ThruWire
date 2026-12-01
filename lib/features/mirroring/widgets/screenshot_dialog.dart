import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../src/palette.dart';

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
            horizontal: 40,
            vertical: 24,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 800, maxHeight: 700),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Header
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.photo_camera, size: 18, color: palette.accent),
                      const SizedBox(width: 8),
                      Text(
                        'Screenshot ${widget.serial != null ? '(${widget.serial})' : ''}',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: palette.text,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '${(widget.bytes.lengthInBytes / 1024).toStringAsFixed(1)} KB',
                        style: TextStyle(fontSize: 11, color: palette.dim),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        icon: Icon(Icons.close, size: 18, color: palette.dim),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: palette.border),

                // Preview Image
                Flexible(
                  child: Container(
                    color: Colors.black.withValues(alpha: 0.2),
                    padding: const EdgeInsets.all(16),
                    alignment: Alignment.center,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Image.memory(widget.bytes, fit: BoxFit.contain),
                    ),
                  ),
                ),

                if (_copyError != null)
                  Container(
                    margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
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
                  padding: const EdgeInsets.all(12),
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: palette.text,
                          side: BorderSide(color: palette.border),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                        ),
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('Close'),
                      ),
                      if (widget.onCopy != null)
                        Tooltip(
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
                                vertical: 10,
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
                                  : (_copied ? 'Copied!' : 'Copy to Clipboard'),
                            ),
                            onPressed: _isCopying ? null : _handleCopy,
                          ),
                        ),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: palette.accent,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                        ),
                        icon: const Icon(Icons.download, size: 16),
                        label: const Text('Save to Downloads'),
                        onPressed: () async {
                          Navigator.of(context).pop();
                          await widget.onSave(widget.bytes);
                        },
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
