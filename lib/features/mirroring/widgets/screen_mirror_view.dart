import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/palette.dart';
import '../mirror_controller.dart';
import '../services/native_mirror_session.dart';
import '../services/scrcpy_protocol.dart';
import 'scrcpy_install_dialog.dart';

/// Hosts scrcpy's native window in the mirror pane when the platform supports it.
class ScreenMirrorView extends StatefulWidget {
  const ScreenMirrorView({super.key, required this.controller, this.onClose});

  final MirrorController controller;
  final VoidCallback? onClose;

  @override
  State<ScreenMirrorView> createState() => _ScreenMirrorViewState();
}

class _ScreenMirrorViewState extends State<ScreenMirrorView> {
  static const _embedChannel = MethodChannel('ThruWire/scrcpy_embed');
  static const _attachRetryInterval = Duration(milliseconds: 50);
  static const _boundsSyncInterval = Duration(milliseconds: 250);
  final GlobalKey _canvasKey = GlobalKey();
  Timer? _embedTimer;
  bool _syncingEmbedBounds = false;
  String? _lastAttachedSerial;
  int? _lastX;
  int? _lastY;
  int? _lastW;
  int? _lastH;

  @override
  void initState() {
    super.initState();
    _scheduleNextSync(_attachRetryInterval);
  }

  void _scheduleNextSync(Duration delay) {
    _embedTimer?.cancel();
    if (!mounted) return;
    _embedTimer = Timer(delay, () {
      unawaited(_syncScrcpyBounds());
    });
  }

  Future<void> _syncScrcpyBounds() async {
    final controller = widget.controller;
    if (!controller.isScrcpyEmbedded.value) {
      _lastAttachedSerial = null;
      _scheduleNextSync(_boundsSyncInterval);
      return;
    }
    if (_syncingEmbedBounds) return;

    final box = _canvasKey.currentContext?.findRenderObject() as RenderBox?;
    final serial = controller.activeSerial;
    if (box == null || !box.hasSize || serial == null) {
      _scheduleNextSync(_attachRetryInterval);
      return;
    }

    final dpr = MediaQuery.devicePixelRatioOf(context);
    final origin = box.localToGlobal(Offset.zero);
    final x = (origin.dx * dpr).round();
    final y = (origin.dy * dpr).round();
    final w = (box.size.width * dpr).round();
    final h = (box.size.height * dpr).round();

    if (_lastAttachedSerial == serial &&
        _lastX == x &&
        _lastY == y &&
        _lastW == w &&
        _lastH == h) {
      _scheduleNextSync(_boundsSyncInterval);
      return;
    }

    _syncingEmbedBounds = true;
    try {
      final attached = await _embedChannel.invokeMethod<bool>('attach', {
        'title': 'ThruWire mirror - $serial',
        'x': x,
        'y': y,
        'width': w,
        'height': h,
      });
      if (!mounted) return;
      if (attached == true &&
          controller.isScrcpyEmbedded.value &&
          controller.activeSerial == serial) {
        _lastAttachedSerial = serial;
        _lastX = x;
        _lastY = y;
        _lastW = w;
        _lastH = h;
      } else {
        _lastAttachedSerial = null;
      }
    } on PlatformException catch (error) {
      if (!mounted) return;
      _lastAttachedSerial = null;
      controller.errorMessage.value =
          'Could not embed scrcpy: ${error.message}';
    } on MissingPluginException {
      if (!mounted) return;
      _lastAttachedSerial = null;
      controller.errorMessage.value =
          'This app build cannot embed the scrcpy window.';
      controller.isScrcpyEmbedded.value = false;
    } finally {
      _syncingEmbedBounds = false;
      final isWaitingToAttach =
          controller.isScrcpyEmbedded.value && _lastAttachedSerial == null;
      _scheduleNextSync(
        isWaitingToAttach ? _attachRetryInterval : _boundsSyncInterval,
      );
    }
  }

  @override
  void dispose() {
    _embedTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      decoration: BoxDecoration(
        color: palette.panel,
        border: Border(left: BorderSide(color: palette.border)),
      ),
      child: Column(
        children: [
          _buildHeader(palette),
          _buildErrorBanner(),
          Expanded(child: _buildCanvas(palette)),
        ],
      ),
    );
  }

  Widget _buildHeader(AppPalette palette) {
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: palette.bg,
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      child: Row(
        children: [
          Icon(Icons.screen_share_outlined, size: 16, color: palette.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              widget.controller.activeSerial ?? 'Scrcpy',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: palette.text,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          ValueListenableBuilder<String?>(
            valueListenable: widget.controller.errorMessage,
            builder:
                (context, error, _) => ValueListenableBuilder<bool>(
                  valueListenable: widget.controller.isScrcpyRunning,
                  builder:
                      (context, running, _) => Text(
                        running
                            ? 'SCRCPY'
                            : error == null
                            ? 'STARTING'
                            : 'ERROR',
                        style: TextStyle(
                          fontSize: 9,
                          color:
                              running
                                  ? const Color(0xFF43A047)
                                  : error == null
                                  ? palette.dim
                                  : const Color(0xFFE53935),
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                ),
          ),
          if (widget.onClose != null)
            IconButton(
              tooltip: 'Collapse mirror pane',
              icon: const Icon(Icons.chevron_right, size: 16),
              color: palette.dim,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
              onPressed: widget.onClose,
            ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner() {
    return ValueListenableBuilder<String?>(
      valueListenable: widget.controller.errorMessage,
      builder: (context, error, _) {
        if (error == null || error.isEmpty) return const SizedBox.shrink();
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          color: const Color(0xFFE53935).withValues(alpha: 0.15),
          child: Row(
            children: [
              const Icon(
                Icons.warning_amber_rounded,
                size: 14,
                color: Color(0xFFE53935),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  error,
                  style: const TextStyle(
                    fontSize: 11,
                    color: Color(0xFFE53935),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(
                onPressed: _launchScrcpy,
                child: const Text('Retry', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCanvas(AppPalette palette) {
    return ValueListenableBuilder<NativeMirrorSession?>(
      valueListenable: widget.controller.nativeSession,
      builder: (context, session, _) {
        if (session != null) return _buildNativeCanvas(session, palette);
        return _buildExternalCanvas(palette);
      },
    );
  }

  /// Device screen rendered inside the app from the native decoder's texture.
  Widget _buildNativeCanvas(NativeMirrorSession session, AppPalette palette) {
    return Column(
      children: [
        Expanded(
          child: ValueListenableBuilder<Size?>(
            valueListenable: session.frameSize,
            builder: (context, size, _) {
              final aspect =
                  size == null || size.isEmpty
                      ? 9 / 19.5
                      : size.width / size.height;
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: AspectRatio(
                    aspectRatio: aspect,
                    child: Container(
                      decoration: BoxDecoration(
                        color: Colors.black,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: palette.border),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: _buildNativeSurface(session),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        _buildNavBar(palette),
      ],
    );
  }

  Widget _buildNativeSurface(NativeMirrorSession session) {
    return ValueListenableBuilder<int?>(
      valueListenable: session.textureId,
      builder: (context, textureId, _) {
        if (textureId == null) return const SizedBox.expand();
        return LayoutBuilder(
          builder: (context, constraints) {
            final canvas = constraints.biggest;
            int? activePointer;
            return Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) {
                if (activePointer != null) return;
                activePointer = e.pointer;
                widget.controller.sendTouch(
                  ScrcpyTouchAction.down,
                  e.localPosition,
                  canvas,
                );
              },
              onPointerMove: (e) {
                if (e.pointer != activePointer) return;
                widget.controller.sendTouch(
                  ScrcpyTouchAction.move,
                  e.localPosition,
                  canvas,
                );
              },
              onPointerUp: (e) {
                if (e.pointer != activePointer) return;
                activePointer = null;
                widget.controller.sendTouch(
                  ScrcpyTouchAction.up,
                  e.localPosition,
                  canvas,
                );
              },
              onPointerCancel: (e) {
                if (e.pointer != activePointer) return;
                activePointer = null;
                widget.controller.sendTouch(
                  ScrcpyTouchAction.up,
                  e.localPosition,
                  canvas,
                );
              },
              onPointerSignal: (signal) {
                if (signal is! PointerScrollEvent) return;
                widget.controller.sendScroll(
                  signal.localPosition,
                  canvas,
                  dx: -signal.scrollDelta.dx / 120,
                  dy: -signal.scrollDelta.dy / 120,
                );
              },
              child: Texture(textureId: textureId),
            );
          },
        );
      },
    );
  }

  Widget _buildNavBar(AppPalette palette) {
    Widget button(IconData icon, String tooltip, int keycode) => IconButton(
      tooltip: tooltip,
      icon: Icon(icon, size: 18),
      color: palette.dim,
      onPressed: () => widget.controller.sendKey(keycode),
    );
    return Container(
      height: 38,
      decoration: BoxDecoration(
        color: palette.bg,
        border: Border(top: BorderSide(color: palette.border)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          button(Icons.arrow_back, 'Back', ScrcpyKey.back),
          button(Icons.circle_outlined, 'Home', ScrcpyKey.home),
          button(Icons.crop_square, 'Recent apps', ScrcpyKey.appSwitch),
        ],
      ),
    );
  }

  Widget _buildExternalCanvas(AppPalette palette) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: AspectRatio(
          aspectRatio: 9 / 19.5,
          child: Container(
            key: _canvasKey,
            decoration: BoxDecoration(
              color: Colors.black,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: palette.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: ValueListenableBuilder<bool>(
              valueListenable: widget.controller.isScrcpyEmbedded,
              builder: (context, embedded, _) {
                if (embedded) return const SizedBox.expand();
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      widget.controller.isScrcpyRunning.value
                          ? 'scrcpy is running in its own window.'
                          : 'Starting scrcpy…',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: palette.dim, fontSize: 12),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _launchScrcpy() async {
    widget.controller.errorMessage.value = null;
    final status = await widget.controller.launchScrcpyWithStatus();
    if (!mounted) return;

    if (status == 'not_installed') {
      await ScrcpyInstallDialog.show(
        context: context,
        controller: widget.controller,
        serial: widget.controller.activeSerial,
      );
    } else if (status != 'launched') {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            widget.controller.errorMessage.value ?? 'Failed to launch scrcpy',
          ),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }
}
