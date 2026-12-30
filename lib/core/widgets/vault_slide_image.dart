import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../storage/local_file_service.dart';
import '../theme/app_colors.dart';

/// Unified, traversal-safe, flicker-free slide image renderer across Android
/// (`app_vault/`), Web Camera (`blob:`), imported images (`data:image/`), and
/// fallback cards.
class VaultSlideImage extends StatefulWidget {
  const VaultSlideImage({
    super.key,
    required this.relPath,
    required this.accent,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.borderRadius,
    this.emptyLabel,
  });

  final String relPath;
  final Color accent;
  final BoxFit fit;
  final double? width;
  final double? height;
  final BorderRadius? borderRadius;
  final String? emptyLabel;

  @override
  State<VaultSlideImage> createState() => _VaultSlideImageState();
}

class _VaultSlideImageState extends State<VaultSlideImage> {
  Future<File>? _resolvedFuture;
  Uint8List? _cachedDataBytes;
  String? _lastPath;

  @override
  void initState() {
    super.initState();
    _prepareSource();
  }

  @override
  void didUpdateWidget(covariant VaultSlideImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.relPath != widget.relPath) {
      _prepareSource();
    }
  }

  void _prepareSource() {
    final path = widget.relPath;
    _lastPath = path;
    _cachedDataBytes = null;
    _resolvedFuture = null;

    if (path.startsWith('data:image/')) {
      try {
        _cachedDataBytes = Uri.parse(path).data?.contentAsBytes();
      } catch (_) {}
      return;
    }

    if (path.startsWith('blob:') ||
        path.startsWith('http') ||
        path.startsWith('demo://')) {
      return;
    }

    // Only create a Future if the vault path isn't cached yet.
    if (LocalFileService.instance.resolveRelativeFileSync(path) == null) {
      _resolvedFuture = LocalFileService.instance.resolveRelativeFile(path);
    }
  }

  Widget _wrapRadius(Widget child) {
    if (widget.borderRadius == null) return child;
    return ClipRRect(borderRadius: widget.borderRadius!, child: child);
  }

  Widget _placeholder(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface =
        isDark ? AppColors.darkSurfaceElevated : AppColors.lightCanvas;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    return Container(
      width: widget.width,
      height: widget.height,
      padding: widget.emptyLabel != null ? const EdgeInsets.all(20) : null,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            widget.accent.withValues(alpha: 0.22),
            surface,
          ],
        ),
        borderRadius: widget.borderRadius ?? BorderRadius.circular(12),
        border: Border.all(color: border),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.slideshow_rounded,
              size: widget.emptyLabel != null ? 52 : 22,
              color: widget.accent,
            ),
            if (widget.emptyLabel != null && widget.emptyLabel!.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                widget.emptyLabel!,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: isDark ? Colors.white : AppColors.lightTextPrimary,
                    ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final relPath = widget.relPath;
    if (_lastPath != relPath) {
      _prepareSource();
    }

    if (relPath.startsWith('data:image/')) {
      final bytes = _cachedDataBytes;
      if (bytes != null) {
        return _wrapRadius(
          Image.memory(
            bytes,
            width: widget.width,
            height: widget.height,
            fit: widget.fit,
            gaplessPlayback: true,
            errorBuilder: (_, __, ___) => _placeholder(context),
          ),
        );
      }
      return _placeholder(context);
    }

    if (relPath.startsWith('blob:') || relPath.startsWith('http')) {
      return _wrapRadius(
        Image.network(
          relPath,
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => _placeholder(context),
        ),
      );
    }

    if (relPath.startsWith('demo://')) {
      return _placeholder(context);
    }

    final syncFile = LocalFileService.instance.resolveRelativeFileSync(relPath);
    if (syncFile != null) {
      if (!syncFile.existsSync()) return _placeholder(context);
      return _wrapRadius(
        Image.file(
          syncFile,
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => _placeholder(context),
        ),
      );
    }

    final future =
        _resolvedFuture ?? LocalFileService.instance.resolveRelativeFile(relPath);
    return FutureBuilder<File>(
      future: future,
      builder: (context, snapshot) {
        final file = snapshot.data;
        if (file == null || !file.existsSync()) {
          return _placeholder(context);
        }
        return _wrapRadius(
          Image.file(
            file,
            width: widget.width,
            height: widget.height,
            fit: widget.fit,
            gaplessPlayback: true,
            errorBuilder: (_, __, ___) => _placeholder(context),
          ),
        );
      },
    );
  }
}
