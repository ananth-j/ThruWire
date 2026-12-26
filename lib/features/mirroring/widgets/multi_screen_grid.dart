import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../core/theme/palette.dart';
import '../../../protocol/models/device_info.dart';
import '../capture_service.dart';
import '../mirror_controller.dart';
import 'screen_mirror_view.dart';

const int kMaxConcurrentScrcpyWindows = 2;

/// Responsive multi-device matrix grid with a cap on concurrently open scrcpy sessions.
class MultiScreenGrid extends StatefulWidget {
  const MultiScreenGrid({
    super.key,
    required this.devices,
    required this.captureService,
    required this.onSelectDevice,
    this.activeSerial,
    this.onCloseGrid,
  });

  final List<DeviceInfo> devices;
  final CaptureService captureService;
  final ValueChanged<String> onSelectDevice;
  final String? activeSerial;
  final VoidCallback? onCloseGrid;

  @override
  State<MultiScreenGrid> createState() => _MultiScreenGridState();
}

class _MultiScreenGridState extends State<MultiScreenGrid> {
  final Map<String, MirrorController> _controllers = {};
  final Map<String, Uint8List?> _snapshots = {};
  final Set<String> _liveSerials = {};
  bool _isBulkActionInProgress = false;

  @override
  void initState() {
    super.initState();
    _initDeviceControllers();
  }

  @override
  void didUpdateWidget(covariant MultiScreenGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    _initDeviceControllers();
  }

  void _initDeviceControllers() {
    for (final dev in widget.devices) {
      if (!_controllers.containsKey(dev.serial)) {
        final ctrl = MirrorController();
        _controllers[dev.serial] = ctrl;
      }
    }

    // Default top devices to live up to hard cap (Phase 5.2)
    if (_liveSerials.isEmpty && widget.devices.isNotEmpty) {
      for (final dev in widget.devices.take(kMaxConcurrentScrcpyWindows)) {
        _startTileLive(dev.serial);
      }
    }
  }

  void _startTileLive(String serial) {
    if (_liveSerials.contains(serial)) return;

    // Keep scrcpy sessions within the multi-device cap.
    if (_liveSerials.length >= kMaxConcurrentScrcpyWindows) {
      final toRemove = _liveSerials.first;
      _stopTileLive(toRemove);
    }

    _liveSerials.add(serial);
    final ctrl = _controllers[serial];
    if (ctrl != null) {
      ctrl.setOpen(true, serial: serial);
    }
    setState(() {});
  }

  void _stopTileLive(String serial) {
    _liveSerials.remove(serial);
    final ctrl = _controllers[serial];
    if (ctrl != null) {
      ctrl.setOpen(false);
    }
    setState(() {});
  }

  Future<void> _refreshSnapshot(String serial) async {
    final bytes = await widget.captureService.takeScreenshot(serial: serial);
    if (mounted && bytes != null) {
      setState(() {
        _snapshots[serial] = bytes;
      });
    }
  }

  Future<void> _copySnapshot(Uint8List bytes) async {
    try {
      await widget.captureService.copyScreenshotToClipboard(bytes);
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text('Screenshot copied to clipboard'),
          duration: Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text('Copy failed: $e'),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  Future<void> _screenshotAll() async {
    if (_isBulkActionInProgress) return;
    setState(() => _isBulkActionInProgress = true);

    int count = 0;
    try {
      final futures = widget.devices.map((d) async {
        final bytes = await widget.captureService.takeScreenshot(
          serial: d.serial,
        );
        if (bytes != null) {
          await widget.captureService.saveScreenshot(bytes, serial: d.serial);
          count++;
        }
      });
      await Future.wait(futures);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Bulk action: Captured and saved screenshots for $count devices',
            ),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isBulkActionInProgress = false);
    }
  }

  void _mirrorAll() {
    // Starts scrcpy on devices while respecting the session cap.
    _liveSerials.clear();
    for (final dev in widget.devices.take(kMaxConcurrentScrcpyWindows)) {
      _startTileLive(dev.serial);
    }
  }

  @override
  void dispose() {
    for (final ctrl in _controllers.values) {
      ctrl.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;

    return Container(
      color: palette.bg,
      child: Column(
        children: [
          _buildToolbar(palette),
          Expanded(child: _buildGrid(palette)),
        ],
      ),
    );
  }

  Widget _buildToolbar(AppPalette palette) {
    return Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: palette.panel,
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            Icon(Icons.grid_view_rounded, size: 16, color: palette.accent),
            const SizedBox(width: 8),
            Text(
              'Multi-Device Matrix (${widget.devices.length} Devices)',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: palette.text,
              ),
            ),
            const SizedBox(width: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: palette.accentBg,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: palette.accent),
              ),
              child: Text(
                'Scrcpy sessions: ${_liveSerials.length}/$kMaxConcurrentScrcpyWindows',
                style: TextStyle(
                  fontSize: 10,
                  color: palette.accent,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 16),

            // Bulk action: Screenshot All (Phase 5.3)
            OutlinedButton.icon(
              icon: const Icon(Icons.camera_alt_outlined, size: 14),
              label: const Text(
                'Screenshot All',
                style: TextStyle(fontSize: 11),
              ),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                minimumSize: Size.zero,
                side: BorderSide(color: palette.border),
                foregroundColor: palette.text,
              ),
              onPressed: _isBulkActionInProgress ? null : _screenshotAll,
            ),
            const SizedBox(width: 8),

            // Bulk action: Mirror All (Phase 5.3)
            OutlinedButton.icon(
              icon: const Icon(Icons.screen_share_outlined, size: 14),
              label: const Text(
                'Mirror All (Top 2)',
                style: TextStyle(fontSize: 11),
              ),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                minimumSize: Size.zero,
                side: BorderSide(color: palette.border),
                foregroundColor: palette.text,
              ),
              onPressed: _mirrorAll,
            ),
            const SizedBox(width: 8),

            if (widget.onCloseGrid != null)
              IconButton(
                icon: const Icon(Icons.close, size: 16),
                tooltip: 'Exit Matrix View',
                color: palette.dim,
                onPressed: widget.onCloseGrid,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildGrid(AppPalette palette) {
    if (widget.devices.isEmpty) {
      return Center(
        child: Text(
          'No connected Android devices detected',
          style: TextStyle(color: palette.dim),
        ),
      );
    }

    final crossAxisCount =
        widget.devices.length <= 2 ? widget.devices.length : 2;

    return GridView.builder(
      padding: const EdgeInsets.all(12),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: crossAxisCount.clamp(1, 4),
        crossAxisSpacing: 12,
        mainAxisSpacing: 12,
        childAspectRatio: 0.85,
      ),
      itemCount: widget.devices.length,
      itemBuilder: (context, i) {
        final dev = widget.devices[i];
        final isLive = _liveSerials.contains(dev.serial);
        final ctrl = _controllers[dev.serial];

        return _buildDeviceTile(dev, isLive, ctrl, palette);
      },
    );
  }

  Widget _buildDeviceTile(
    DeviceInfo dev,
    bool isLive,
    MirrorController? ctrl,
    AppPalette palette,
  ) {
    final isSelected = dev.serial == widget.activeSerial;

    return Container(
      decoration: BoxDecoration(
        color: palette.panel,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isSelected ? palette.accent : palette.border,
          width: isSelected ? 2 : 1,
        ),
      ),
      child: Column(
        children: [
          // Tile header
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: palette.bg,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(7),
              ),
              border: Border(bottom: BorderSide(color: palette.border)),
            ),
            child: Row(
              children: [
                Icon(
                  dev.authorized
                      ? Icons.check_circle
                      : Icons.warning_amber_rounded,
                  size: 14,
                  color:
                      dev.authorized
                          ? const Color(0xFF43A047)
                          : const Color(0xFFE53935),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        (dev.model != null && dev.model!.isNotEmpty)
                            ? dev.model!
                            : dev.serial,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: palette.text,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        dev.serial,
                        style: TextStyle(fontSize: 9, color: palette.dim),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),

                // Scrcpy session toggle
                if (isLive)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF43A047).withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: const Color(0xFF43A047)),
                    ),
                    child: const Text(
                      '● SCRCPY',
                      style: TextStyle(
                        fontSize: 9,
                        color: Color(0xFF43A047),
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  )
                else
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      minimumSize: Size.zero,
                    ),
                    onPressed: () => _startTileLive(dev.serial),
                    child: const Text(
                      'Go Live',
                      style: TextStyle(fontSize: 10),
                    ),
                  ),

                IconButton(
                  icon: const Icon(Icons.list_alt, size: 14),
                  tooltip: 'View logs in main console',
                  color: palette.dim,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 24,
                    minHeight: 24,
                  ),
                  onPressed: () => widget.onSelectDevice(dev.serial),
                ),
              ],
            ),
          ),

          // Screen preview
          Expanded(
            child:
                isLive && ctrl != null
                    ? ScreenMirrorView(controller: ctrl)
                    : _buildStaticSnapshotTile(dev.serial, palette),
          ),
        ],
      ),
    );
  }

  Widget _buildStaticSnapshotTile(String serial, AppPalette palette) {
    final snapshotBytes = _snapshots[serial];

    if (snapshotBytes != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            padding: const EdgeInsets.all(6.0),
            child: Center(
              child: Image.memory(snapshotBytes, fit: BoxFit.contain),
            ),
          ),
          Positioned(
            bottom: 8,
            right: 8,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FloatingActionButton.small(
                  heroTag: 'copy_$serial',
                  tooltip: 'Copy screenshot to clipboard',
                  backgroundColor: palette.panel,
                  child: Icon(Icons.copy, size: 16, color: palette.text),
                  onPressed: () => _copySnapshot(snapshotBytes),
                ),
                const SizedBox(width: 6),
                FloatingActionButton.small(
                  heroTag: 'refresh_$serial',
                  tooltip: 'Refresh snapshot',
                  backgroundColor: palette.panel,
                  child: Icon(Icons.refresh, size: 16, color: palette.text),
                  onPressed: () => _refreshSnapshot(serial),
                ),
              ],
            ),
          ),
        ],
      );
    }

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.phone_android,
            size: 36,
            color: palette.dim.withValues(alpha: 0.4),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            icon: const Icon(Icons.camera_alt_outlined, size: 12),
            label: const Text(
              'Capture Snapshot',
              style: TextStyle(fontSize: 10),
            ),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              minimumSize: Size.zero,
            ),
            onPressed: () => _refreshSnapshot(serial),
          ),
        ],
      ),
    );
  }
}
