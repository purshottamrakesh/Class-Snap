import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/security/safe_error_formatter.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_typography.dart';

/// Pure Flutter (`dart:ui`) offline image crop & 90° rotation transformer
/// working uniformly across Android, iOS, Desktop, and Web without external
/// native dependencies.
class SlideImageTransform {
  SlideImageTransform._();

  static const double minCropExtent = 0.10;

  /// Clamps a normalized `(0..1)` crop rectangle safely inside `[0, 1]` while
  /// enforcing [minCropExtent] width and height.
  @visibleForTesting
  static Rect clampNormalizedCrop(Rect raw) {
    final left = raw.left.clamp(0.0, 1.0 - minCropExtent).toDouble();
    final top = raw.top.clamp(0.0, 1.0 - minCropExtent).toDouble();
    final right = raw.right.clamp(left + minCropExtent, 1.0).toDouble();
    final bottom = raw.bottom.clamp(top + minCropExtent, 1.0).toDouble();
    return Rect.fromLTRB(left, top, right, bottom);
  }

  /// Applies [quarterTurns] (clockwise 90° steps) followed by [normalizedCrop]
  /// on [sourceBytes] and encodes crisp PNG output bounded by [maxEdgePx].
  static Future<Uint8List> transformBytes(
    Uint8List sourceBytes, {
    int quarterTurns = 0,
    Rect normalizedCrop = const Rect.fromLTWH(0, 0, 1, 1),
    int maxEdgePx = 1920,
  }) async {
    final normalizedTurns = ((quarterTurns % 4) + 4) % 4;
    final crop = clampNormalizedCrop(normalizedCrop);

    final codec = await ui.instantiateImageCodec(sourceBytes);
    ui.Image? srcImage;
    ui.Image? outImage;
    try {
      final frame = await codec.getNextFrame();
      srcImage = frame.image;

      final srcW = srcImage.width.toDouble();
      final srcH = srcImage.height.toDouble();
      final swap = normalizedTurns.isOdd;
      final rotW = swap ? srcH : srcW;
      final rotH = swap ? srcW : srcH;

      final cropLeft = crop.left * rotW;
      final cropTop = crop.top * rotH;
      final cropW = (crop.width * rotW).clamp(1.0, rotW);
      final cropH = (crop.height * rotH).clamp(1.0, rotH);

      final maxDim = math.max(cropW, cropH);
      final scale = maxDim > maxEdgePx ? (maxEdgePx / maxDim) : 1.0;
      final outW = math.max(1, (cropW * scale).round());
      final outH = math.max(1, (cropH * scale).round());

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(
        recorder,
        Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
      );

      canvas.scale(scale, scale);
      canvas.translate(-cropLeft, -cropTop);
      canvas.translate(rotW / 2, rotH / 2);
      if (normalizedTurns != 0) {
        canvas.rotate(normalizedTurns * math.pi / 2);
      }
      canvas.translate(-srcW / 2, -srcH / 2);
      canvas.drawImage(
        srcImage,
        Offset.zero,
        Paint()..filterQuality = FilterQuality.high,
      );

      final picture = recorder.endRecording();
      outImage = await picture.toImage(outW, outH);
      final byteData = await outImage.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) {
        throw const FormatException('Failed to encode edited slide PNG.');
      }
      return byteData.buffer.asUint8List();
    } finally {
      srcImage?.dispose();
      outImage?.dispose();
      codec.dispose();
    }
  }
}

/// Interactive offline Crop & 90° Rotate modal editor for lecture slides and
/// YouTube/PPT screenshots.
class SlideImageEditorSheet extends StatefulWidget {
  const SlideImageEditorSheet({
    super.key,
    required this.sourceBytes,
    this.title = 'Crop & Rotate Slide',
  });

  final Uint8List sourceBytes;
  final String title;

  static Future<Uint8List?> show(
    BuildContext context, {
    required Uint8List sourceBytes,
    String title = 'Crop & Rotate Slide',
  }) {
    return showModalBottomSheet<Uint8List>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.darkCanvas,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetRadius),
        ),
      ),
      builder: (_) => SlideImageEditorSheet(
        sourceBytes: sourceBytes,
        title: title,
      ),
    );
  }

  @override
  State<SlideImageEditorSheet> createState() => _SlideImageEditorSheetState();
}

class _SlideImageEditorSheetState extends State<SlideImageEditorSheet> {
  int _quarterTurns = 0;
  Rect _crop = const Rect.fromLTWH(0, 0, 1, 1);
  double _aspectRatio = 4 / 3;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _readImageDimensions();
  }

  Future<void> _readImageDimensions() async {
    try {
      final codec = await ui.instantiateImageCodec(widget.sourceBytes);
      final frame = await codec.getNextFrame();
      final w = frame.image.width.toDouble();
      final h = frame.image.height.toDouble();
      frame.image.dispose();
      codec.dispose();
      if (mounted && w > 0 && h > 0) {
        setState(() => _aspectRatio = w / h);
      }
    } catch (_) {}
  }

  void _rotate(int delta) {
    HapticFeedback.selectionClick();
    setState(() {
      _quarterTurns = (_quarterTurns + delta) % 4;
      _crop = const Rect.fromLTWH(0, 0, 1, 1);
    });
  }

  void _reset() {
    HapticFeedback.selectionClick();
    setState(() {
      _quarterTurns = 0;
      _crop = const Rect.fromLTWH(0, 0, 1, 1);
    });
  }

  Future<void> _applyAndSave() async {
    if (_saving) return;
    final hasChange = _quarterTurns != 0 ||
        _crop.left > 0.005 ||
        _crop.top > 0.005 ||
        _crop.right < 0.995 ||
        _crop.bottom < 0.995;
    if (!hasChange) {
      Navigator.of(context).pop(null);
      return;
    }

    setState(() => _saving = true);
    HapticFeedback.mediumImpact();
    try {
      final outBytes = await SlideImageTransform.transformBytes(
        widget.sourceBytes,
        quarterTurns: _quarterTurns,
        normalizedCrop: _crop,
      );
      if (!mounted) return;
      Navigator.of(context).pop(outBytes);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            SafeErrorFormatter.format(
              e,
              fallback: 'Could not process slide edit. Please try again.',
            ),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final effectiveAspect =
        _quarterTurns.isOdd ? (1 / _aspectRatio) : _aspectRatio;
    final cropPctW = (_crop.width * 100).round();
    final cropPctH = (_crop.height * 100).round();

    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.86,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Cancel',
                  onPressed: _saving ? null : () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded, color: Colors.white),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.title,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 16,
                        ),
                      ),
                      Text(
                        'Drag corners to trim · $cropPctW% × $cropPctH% · ${_quarterTurns * 90}°',
                        style: AppTypography.tabular(
                          const TextStyle(
                            color: AppColors.darkTextMuted,
                            fontSize: 11.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                FilledButton.icon(
                  onPressed: _saving ? null : _applyAndSave,
                  icon: _saving
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.check_rounded, size: 17),
                  label: const Text('Apply'),
                ),
              ],
            ),
          ),

          // Interactive Image + Crop Handle Canvas
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final boxW = constraints.maxWidth;
                  final boxH = constraints.maxHeight;
                  double renderW = boxW;
                  double renderH = renderW / effectiveAspect;
                  if (renderH > boxH) {
                    renderH = boxH;
                    renderW = renderH * effectiveAspect;
                  }

                  return Center(
                    child: SizedBox(
                      width: renderW,
                      height: renderH,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: RotatedBox(
                              quarterTurns: _quarterTurns,
                              child: Image.memory(
                                widget.sourceBytes,
                                fit: BoxFit.fill,
                              ),
                            ),
                          ),
                          _CropOverlay(
                            crop: _crop,
                            width: renderW,
                            height: renderH,
                            onChanged: (next) => setState(() => _crop = next),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),

          // Bottom Controls
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            decoration: const BoxDecoration(
              color: AppColors.darkSurface,
              border: Border(top: BorderSide(color: AppColors.darkBorder)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                TextButton.icon(
                  onPressed: _saving ? null : () => _rotate(-1),
                  icon: const Icon(Icons.rotate_left_rounded),
                  label: const Text('90° Left'),
                ),
                TextButton.icon(
                  onPressed: _saving ? null : () => _rotate(1),
                  icon: const Icon(Icons.rotate_right_rounded),
                  label: const Text('90° Right'),
                ),
                TextButton.icon(
                  onPressed: _saving ? null : _reset,
                  icon: const Icon(Icons.restart_alt_rounded),
                  label: const Text('Reset'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CropOverlay extends StatelessWidget {
  const _CropOverlay({
    required this.crop,
    required this.width,
    required this.height,
    required this.onChanged,
  });

  final Rect crop;
  final double width;
  final double height;
  final ValueChanged<Rect> onChanged;

  void _dragCorner(Offset delta, {required bool left, required bool top}) {
    final dx = width > 0 ? delta.dx / width : 0.0;
    final dy = height > 0 ? delta.dy / height : 0.0;
    final next = SlideImageTransform.clampNormalizedCrop(
      Rect.fromLTRB(
        left ? crop.left + dx : crop.left,
        top ? crop.top + dy : crop.top,
        left ? crop.right : crop.right + dx,
        top ? crop.bottom : crop.bottom + dy,
      ),
    );
    onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final leftPx = crop.left * width;
    final topPx = crop.top * height;
    final rightPx = crop.right * width;
    final bottomPx = crop.bottom * height;
    final rectPx = Rect.fromLTRB(leftPx, topPx, rightPx, bottomPx);

    return Stack(
      children: [
        IgnorePointer(
          child: CustomPaint(
            size: Size(width, height),
            painter: _CropShadePainter(rectPx),
          ),
        ),
        Positioned.fromRect(
          rect: rectPx,
          child: GestureDetector(
            onPanUpdate: (d) {
              final dx = width > 0 ? d.delta.dx / width : 0.0;
              final dy = height > 0 ? d.delta.dy / height : 0.0;
              final newLeft =
                  (crop.left + dx).clamp(0.0, 1.0 - crop.width).toDouble();
              final newTop =
                  (crop.top + dy).clamp(0.0, 1.0 - crop.height).toDouble();
              onChanged(
                Rect.fromLTWH(newLeft, newTop, crop.width, crop.height),
              );
            },
            child: Container(
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white, width: 2),
              ),
            ),
          ),
        ),
        _CornerHandle(
          x: leftPx,
          y: topPx,
          onDrag: (d) => _dragCorner(d, left: true, top: true),
        ),
        _CornerHandle(
          x: rightPx,
          y: topPx,
          onDrag: (d) => _dragCorner(d, left: false, top: true),
        ),
        _CornerHandle(
          x: leftPx,
          y: bottomPx,
          onDrag: (d) => _dragCorner(d, left: true, top: false),
        ),
        _CornerHandle(
          x: rightPx,
          y: bottomPx,
          onDrag: (d) => _dragCorner(d, left: false, top: false),
        ),
      ],
    );
  }
}

class _CornerHandle extends StatelessWidget {
  const _CornerHandle({
    required this.x,
    required this.y,
    required this.onDrag,
  });

  final double x;
  final double y;
  final ValueChanged<Offset> onDrag;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: x - 16,
      top: y - 16,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanUpdate: (d) => onDrag(d.delta),
        child: SizedBox(
          width: 32,
          height: 32,
          child: Center(
            child: Container(
              width: 14,
              height: 14,
              decoration: BoxDecoration(
                color: AppColors.indigo,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CropShadePainter extends CustomPainter {
  _CropShadePainter(this.cropRect);

  final Rect cropRect;

  @override
  void paint(Canvas canvas, Size size) {
    final full = Path()..addRect(Offset.zero & size);
    final hole = Path()..addRect(cropRect);
    final mask = Path.combine(PathOperation.difference, full, hole);
    canvas.drawPath(
      mask,
      Paint()..color = Colors.black.withValues(alpha: 0.56),
    );

    // Subtle rule-of-thirds guides inside crop box
    final guidePaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.30)
      ..strokeWidth = 0.8;
    for (var i = 1; i <= 2; i++) {
      final gx = cropRect.left + cropRect.width * (i / 3);
      final gy = cropRect.top + cropRect.height * (i / 3);
      canvas.drawLine(
        Offset(gx, cropRect.top),
        Offset(gx, cropRect.bottom),
        guidePaint,
      );
      canvas.drawLine(
        Offset(cropRect.left, gy),
        Offset(cropRect.right, gy),
        guidePaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _CropShadePainter oldDelegate) =>
      oldDelegate.cropRect != cropRect;
}
