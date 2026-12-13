import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import '../../core/database/models/slide_item.dart';
import '../../core/platform/platform_bridge.dart';
import '../../core/storage/local_file_service.dart';
import '../../core/study/study_streak_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/bento_surface.dart';
import '../../core/widgets/vault_slide_image.dart';
import '../folder_detail/providers/slides_provider.dart';
import '../portability/services/pdf_export_service.dart';
import 'widgets/slide_image_editor_sheet.dart';
import 'widgets/voice_note_bar.dart';

/// Screen 5: Full-Screen Slide Viewer + Collapsible Context Note & Audio Drawer.
class SlideViewerScreen extends ConsumerStatefulWidget {
  const SlideViewerScreen({
    super.key,
    required this.subjectId,
    this.initialIndex = 0,
  });

  final int subjectId;
  final int initialIndex;

  @override
  ConsumerState<SlideViewerScreen> createState() => _SlideViewerScreenState();
}

class _SlideViewerScreenState extends ConsumerState<SlideViewerScreen> {
  late final PageController _pageController;
  late int _currentIndex;
  bool _drawerExpanded = false;
  bool _clarityFilter = false;
  int _drawerTab = 0; // 0 = Notes & Voice, 1 = OCR Text
  bool _runningOcr = false;
  bool _editingImage = false;
  bool _sharingSlide = false;

  static const ColorFilter _clarityMatrix = ColorFilter.matrix(<double>[
    1.28, 0, 0, 0, -28,
    0, 1.28, 0, 0, -28,
    0, 0, 1.28, 0, -28,
    0, 0, 0, 1, 0,
  ]);

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex;
    _pageController = PageController(initialPage: widget.initialIndex);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final slidesAsync = ref.watch(slidesBySubjectProvider(widget.subjectId));

    return Scaffold(
      backgroundColor: Colors.black,
      body: slidesAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Error: $e')),
        data: (slides) {
          if (slides.isEmpty) {
            return Center(
              child: TextButton(
                onPressed: () => context.pop(),
                child: const Text('No slides remaining — Go back'),
              ),
            );
          }

          final safeIdx = _currentIndex.clamp(0, slides.length - 1);
          final currentSlide = slides[safeIdx];

          return Stack(
            children: [
              // Pinch-Zoom PhotoViewGallery
              PhotoViewGallery.builder(
                pageController: _pageController,
                itemCount: slides.length,
                onPageChanged: (idx) {
                  setState(() => _currentIndex = idx);
                },
                builder: (context, idx) {
                  final slide = slides[idx];
                  return PhotoViewGalleryPageOptions.customChild(
                    minScale: PhotoViewComputedScale.contained,
                    maxScale: PhotoViewComputedScale.covered * 3.5,
                    heroAttributes: PhotoViewHeroAttributes(
                      tag: 'slide_${slide.id ?? idx}',
                    ),
                    child: ColorFiltered(
                      colorFilter: _clarityFilter
                          ? _clarityMatrix
                          : const ColorFilter.mode(
                              Colors.transparent,
                              BlendMode.dst,
                            ),
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: VaultSlideImage(
                            relPath: slide.imageRelPath,
                            accent: AppColors.indigo,
                            fit: BoxFit.contain,
                            emptyLabel: slide.topicLabel.isNotEmpty
                                ? slide.topicLabel
                                : 'Lecture Slide',
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),

              // Top Frosted Glass Overlay
              Positioned(
                top: MediaQuery.paddingOf(context).top + 10,
                left: 16,
                right: 16,
                child: FrostedGlassPill(
                  forceDark: true,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(
                          Icons.arrow_back_ios_new_rounded,
                          color: Colors.white,
                          size: 18,
                        ),
                        onPressed: () => context.pop(),
                      ),
                      const Spacer(),
                      Text(
                        '${safeIdx + 1} / ${slides.length}',
                        style: AppTypography.tabular(
                          const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 13.5,
                          ),
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: 'Crop & Rotate Slide',
                        constraints: const BoxConstraints(
                          minWidth: 36,
                          minHeight: 36,
                        ),
                        padding: EdgeInsets.zero,
                        icon: _editingImage
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: AppColors.cyan,
                                ),
                              )
                            : const Icon(
                                Icons.crop_rotate_rounded,
                                color: Colors.white,
                                size: 19,
                              ),
                        onPressed: _editingImage
                            ? null
                            : () => _openCropRotateEditor(context, currentSlide),
                      ),
                      IconButton(
                        tooltip: 'Share Slide',
                        constraints: const BoxConstraints(
                          minWidth: 36,
                          minHeight: 36,
                        ),
                        padding: EdgeInsets.zero,
                        icon: _sharingSlide
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(
                                Icons.share_rounded,
                                color: Colors.white,
                                size: 19,
                              ),
                        onPressed: _sharingSlide
                            ? null
                            : () => _quickShareSlide(context, currentSlide),
                      ),
                      IconButton(
                        tooltip: _clarityFilter
                            ? 'Normal Contrast'
                            : 'Lecture Clarity Boost',
                        constraints: const BoxConstraints(
                          minWidth: 36,
                          minHeight: 36,
                        ),
                        padding: EdgeInsets.zero,
                        icon: Icon(
                          Icons.contrast_rounded,
                          color: _clarityFilter ? AppColors.cyan : Colors.white,
                          size: 19,
                        ),
                        onPressed: () {
                          HapticFeedback.selectionClick();
                          setState(() => _clarityFilter = !_clarityFilter);
                        },
                      ),
                      IconButton(
                        tooltip: 'Delete Slide',
                        constraints: const BoxConstraints(
                          minWidth: 36,
                          minHeight: 36,
                        ),
                        padding: EdgeInsets.zero,
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          color: AppColors.coral,
                          size: 19,
                        ),
                        onPressed: () =>
                            _confirmDelete(context, currentSlide),
                      ),
                    ],
                  ),
                ),
              ),

              // Bottom Frosted Glass Collapsible Context Sheet
              Positioned(
                left: 12,
                right: 12,
                bottom: MediaQuery.paddingOf(context).bottom + 12,
                child: FrostedGlassPill(
                  forceDark: true,
                  borderRadius: AppTheme.cardRadius,
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      GestureDetector(
                        onTap: () {
                          HapticFeedback.selectionClick();
                          setState(() => _drawerExpanded = !_drawerExpanded);
                        },
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                currentSlide.topicLabel.isEmpty
                                    ? 'Tap to add topic title'
                                    : currentSlide.topicLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 15,
                                ),
                              ),
                            ),
                            if (!_drawerExpanded && currentSlide.hasAudio)
                              Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: InkWell(
                                  borderRadius:
                                      BorderRadius.circular(AppTheme.pillRadius),
                                  onTap: () {
                                    HapticFeedback.selectionClick();
                                    setState(() {
                                      _drawerExpanded = true;
                                      _drawerTab = 0;
                                    });
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color:
                                          AppColors.indigo.withValues(alpha: 0.25),
                                      borderRadius: BorderRadius.circular(
                                        AppTheme.pillRadius,
                                      ),
                                      border: Border.all(
                                        color: AppColors.indigo
                                            .withValues(alpha: 0.6),
                                      ),
                                    ),
                                    child: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.volume_up_rounded,
                                          size: 13,
                                          color: Colors.white,
                                        ),
                                        SizedBox(width: 4),
                                        Text(
                                          'Voice',
                                          style: TextStyle(
                                            color: Colors.white,
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            if (!_drawerExpanded)
                              Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: InkWell(
                                  borderRadius:
                                      BorderRadius.circular(AppTheme.pillRadius),
                                  onTap: () {
                                    HapticFeedback.selectionClick();
                                    setState(() {
                                      _drawerExpanded = true;
                                      _drawerTab = 1;
                                    });
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: currentSlide.ocrText.isNotEmpty
                                          ? AppColors.cyan
                                              .withValues(alpha: 0.22)
                                          : Colors.white
                                              .withValues(alpha: 0.08),
                                      borderRadius: BorderRadius.circular(
                                        AppTheme.pillRadius,
                                      ),
                                      border: Border.all(
                                        color: currentSlide.ocrText.isNotEmpty
                                            ? AppColors.cyan
                                                .withValues(alpha: 0.6)
                                            : Colors.white24,
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.document_scanner_rounded,
                                          size: 12,
                                          color: currentSlide.ocrText.isNotEmpty
                                              ? AppColors.cyan
                                              : Colors.white70,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          'OCR',
                                          style: TextStyle(
                                            color: currentSlide.ocrText.isNotEmpty
                                                ? Colors.white
                                                : Colors.white70,
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(
                                Icons.edit_outlined,
                                color: AppColors.indigo,
                                size: 18,
                              ),
                              onPressed: () =>
                                  _editTopicDialog(context, currentSlide),
                            ),
                            Icon(
                              _drawerExpanded
                                  ? Icons.keyboard_arrow_down_rounded
                                  : Icons.keyboard_arrow_up_rounded,
                              color: Colors.white70,
                            ),
                          ],
                        ),
                      ),
                      if (_drawerExpanded) ...[
                        const SizedBox(height: 10),
                        _DrawerTabToggle(
                          selectedTab: _drawerTab,
                          hasOcrText: currentSlide.ocrText.isNotEmpty,
                          ocrStatus: currentSlide.ocrStatus,
                          onChanged: (tab) {
                            HapticFeedback.selectionClick();
                            setState(() => _drawerTab = tab);
                          },
                        ),
                        const SizedBox(height: 10),
                        if (_drawerTab == 0) ...[
                          VoiceNoteBar(
                            slide: currentSlide,
                            onAttached: (audioRelPath) {
                              ref
                                  .read(
                                    slidesBySubjectProvider(widget.subjectId)
                                        .notifier,
                                  )
                                  .attachAudioMemo(currentSlide, audioRelPath);
                            },
                            onRemoved: () {
                              ref
                                  .read(
                                    slidesBySubjectProvider(widget.subjectId)
                                        .notifier,
                                  )
                                  .removeAudioMemo(currentSlide);
                            },
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final st in RevisionStatus.values)
                                ChoiceChip(
                                  label: Text(
                                    st.label,
                                    style: const TextStyle(fontSize: 11.5),
                                  ),
                                  selected: currentSlide.revisionStatus == st,
                                  onSelected: (_) {
                                    HapticFeedback.selectionClick();
                                    ref
                                        .read(
                                          slidesBySubjectProvider(
                                            widget.subjectId,
                                          ).notifier,
                                        )
                                        .setRevisionStatus(currentSlide, st);
                                  },
                                ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          GestureDetector(
                            onTap: () => _editTopicDialog(context, currentSlide),
                            child: Text(
                              currentSlide.noteText.isEmpty
                                  ? 'Tap edit icon to add a study hint or sticky note...'
                                  : currentSlide.noteText,
                              style: const TextStyle(
                                color: AppColors.darkTextMuted,
                                fontSize: 13,
                              ),
                            ),
                          ),
                        ] else ...[
                          _buildOcrDrawerPanel(context, currentSlide),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _editTopicDialog(BuildContext context, SlideItem slide) async {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final res = await showDialog<({String topicLabel, String noteText})>(
      context: context,
      builder: (_) => _EditTopicNoteDialog(
        backgroundColor: bg,
        initialTopic: slide.topicLabel,
        initialNote: slide.noteText,
      ),
    );
    if (res == null || !mounted) return;
    await ref.read(slidesBySubjectProvider(widget.subjectId).notifier).updateTopicAndNote(
          slide,
          topicLabel: res.topicLabel,
          noteText: res.noteText,
        );
    unawaited(StudyStreakService.instance.recordStudyActivity());
  }

  Future<Uint8List?> _loadSlideBytes(SlideItem slide) async {
    if (slide.imageRelPath.startsWith('data:image/')) {
      try {
        return Uri.tryParse(slide.imageRelPath)?.data?.contentAsBytes();
      } catch (_) {
        return null;
      }
    }
    if (kIsWeb ||
        slide.imageRelPath.startsWith('demo://') ||
        slide.imageRelPath.startsWith('blob:')) {
      return null;
    }
    try {
      final file =
          await LocalFileService.instance.resolveRelativeFile(slide.imageRelPath);
      if (!await file.exists()) return null;
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  Future<void> _openCropRotateEditor(
    BuildContext context,
    SlideItem slide,
  ) async {
    if (_editingImage) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _editingImage = true);
    HapticFeedback.selectionClick();
    try {
      final bytes = await _loadSlideBytes(slide);
      if (!context.mounted) return;
      if (bytes == null) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text(
              'Offline crop & rotate works on captured or imported slides.',
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
        return;
      }

      final edited = await SlideImageEditorSheet.show(
        context,
        sourceBytes: bytes,
        title: slide.topicLabel.isEmpty
            ? 'Crop & Rotate Slide'
            : slide.topicLabel,
      );
      if (edited == null || !mounted) return;

      await ref
          .read(slidesBySubjectProvider(widget.subjectId).notifier)
          .replaceSlideImageBytes(slide, edited, extension: 'png');
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            !kIsWeb && (Platform.isAndroid || Platform.isIOS)
                ? 'Slide crop & rotation saved. Re-indexing OCR text...'
                : 'Slide crop & rotation saved.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) setState(() => _editingImage = false);
    }
  }

  Future<void> _quickShareSlide(BuildContext context, SlideItem slide) async {
    if (_sharingSlide) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _sharingSlide = true);
    HapticFeedback.selectionClick();
    try {
      final rawTitle = slide.topicLabel.trim().isNotEmpty
          ? slide.topicLabel.trim()
          : 'Class Snap Slide ${slide.sortOrder + 1}';
      final safeBase = rawTitle
          .replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_')
          .replaceAll(RegExp(r'^_+|_+$'), '');
      final fileBase = safeBase.isEmpty ? 'class_snap_slide' : safeBase;

      if (!kIsWeb &&
          Platform.isAndroid &&
          !slide.imageRelPath.startsWith('demo://') &&
          !slide.imageRelPath.startsWith('data:') &&
          !slide.imageRelPath.startsWith('blob:')) {
        final file = await LocalFileService.instance
            .resolveRelativeFile(slide.imageRelPath);
        if (await file.exists()) {
          final lower = file.path.toLowerCase();
          final mime = lower.endsWith('.png')
              ? 'image/png'
              : (lower.endsWith('.webp') ? 'image/webp' : 'image/jpeg');
          final shared = await PlatformBridge.shareFile(
            path: file.path,
            mimeType: mime,
            title: rawTitle,
            text: slide.noteText.trim().isNotEmpty
                ? '$rawTitle — ${slide.noteText.trim()}'
                : rawTitle,
          );
          if (shared || !mounted) return;
        }
      }

      final bytes = await _loadSlideBytes(slide);
      if (!mounted) return;
      if (bytes == null) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Sample demo slides cannot be exported directly.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
        return;
      }

      final isPng = bytes.length >= 4 &&
          bytes[0] == 0x89 &&
          bytes[1] == 0x50 &&
          bytes[2] == 0x4E &&
          bytes[3] == 0x47;
      final ext = isPng ? 'png' : 'jpg';
      final mime = isPng ? 'image/png' : 'image/jpeg';

      final uri = await PdfExportService.saveExportBytes(
        bytes: bytes,
        fileName: '$fileBase.$ext',
        mimeType: mime,
        dialogTitle: 'Export Slide Image',
      );
      if (!mounted) return;
      if (uri != null) {
        messenger.showSnackBar(
          SnackBar(
            content: Text('Saved "$fileBase.$ext".'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _sharingSlide = false);
    }
  }

  Widget _buildOcrDrawerPanel(BuildContext context, SlideItem slide) {
    final hasText = slide.ocrText.trim().isNotEmpty;
    final statusLabel = switch (slide.ocrStatus) {
      OcrStatus.complete => hasText ? 'OCR Indexed' : 'No Text Found',
      OcrStatus.pending => 'Queued for OCR',
      OcrStatus.failed => 'OCR Failed',
    };
    final statusColor = switch (slide.ocrStatus) {
      OcrStatus.complete => hasText ? AppColors.cyan : AppColors.darkTextMuted,
      OcrStatus.pending => Colors.amberAccent,
      OcrStatus.failed => AppColors.coral,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 4,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: statusColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                border: Border.all(color: statusColor.withValues(alpha: 0.45)),
              ),
              child: Text(
                statusLabel,
                style: TextStyle(
                  color: statusColor,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: hasText ? Colors.white : Colors.white38,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: hasText
                  ? () async {
                      final messenger = ScaffoldMessenger.of(context);
                      await Clipboard.setData(
                        ClipboardData(text: slide.ocrText),
                      );
                      if (!mounted) return;
                      messenger.showSnackBar(
                        const SnackBar(
                          content: Text('OCR text copied to clipboard.'),
                          behavior: SnackBarBehavior.floating,
                        ),
                      );
                    }
                  : null,
              icon: const Icon(Icons.copy_rounded, size: 14),
              label: const Text('Copy', style: TextStyle(fontSize: 12)),
            ),
            TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: () => _editOcrDialog(context, slide),
              icon: const Icon(Icons.edit_note_rounded, size: 15),
              label: const Text('Edit', style: TextStyle(fontSize: 12)),
            ),
            TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: AppColors.cyan,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: _runningOcr
                  ? null
                  : () => _rerunOcrNow(context, slide),
              icon: _runningOcr
                  ? const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppColors.cyan,
                      ),
                    )
                  : const Icon(Icons.document_scanner_rounded, size: 14),
              label: const Text('Re-run OCR', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 150),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.25),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.white12),
            ),
            child: SingleChildScrollView(
              child: hasText
                  ? SelectableText(
                      slide.ocrText,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                        height: 1.4,
                      ),
                    )
                  : const Text(
                      'No extracted slide text yet. Tap Re-run OCR on mobile or Edit to type/paste notes manually.',
                      style: TextStyle(
                        color: AppColors.darkTextMuted,
                        fontSize: 12.5,
                        height: 1.4,
                      ),
                    ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _rerunOcrNow(BuildContext context, SlideItem slide) async {
    if (_runningOcr) return;
    final messenger = ScaffoldMessenger.of(context);
    if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'Automatic ML Kit OCR runs on Android/iOS. Use Edit to enter text on desktop/Web.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    setState(() => _runningOcr = true);
    HapticFeedback.selectionClick();
    try {
      final result = await ref
          .read(slidesBySubjectProvider(widget.subjectId).notifier)
          .runSlideOcrNow(slide);
      if (!mounted) return;
      final msg = switch (result.status) {
        OcrStatus.complete => result.ocrText.trim().isNotEmpty
            ? 'OCR updated (${result.ocrText.trim().length} chars).'
            : 'OCR finished — no readable text detected.',
        OcrStatus.failed => 'Could not extract text from this slide image.',
        OcrStatus.pending => 'OCR queued.',
      };
      messenger.showSnackBar(
        SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating),
      );
    } finally {
      if (mounted) setState(() => _runningOcr = false);
    }
  }

  Future<void> _editOcrDialog(BuildContext context, SlideItem slide) async {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final updatedText = await showDialog<String>(
      context: context,
      builder: (_) => _EditOcrTextDialog(
        backgroundColor: bg,
        initialText: slide.ocrText,
      ),
    );
    if (updatedText == null || !mounted) return;
    await ref
        .read(slidesBySubjectProvider(widget.subjectId).notifier)
        .updateOcrText(slide, updatedText);
  }

  Future<void> _confirmDelete(BuildContext context, SlideItem slide) async {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: bg,
        title: const Text('Delete Slide?'),
        content: const Text(
          'This removes the slide from your private offline vault.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.coral),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirm == true && mounted) {
      await ref
          .read(slidesBySubjectProvider(widget.subjectId).notifier)
          .deleteSlide(slide);
    }
  }
}

class _DrawerTabToggle extends StatelessWidget {
  const _DrawerTabToggle({
    required this.selectedTab,
    required this.hasOcrText,
    required this.ocrStatus,
    required this.onChanged,
  });

  final int selectedTab;
  final bool hasOcrText;
  final OcrStatus ocrStatus;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final dotColor = hasOcrText
        ? AppColors.cyan
        : (ocrStatus == OcrStatus.pending
            ? Colors.amberAccent
            : (ocrStatus == OcrStatus.failed
                ? AppColors.coral
                : Colors.white38));

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(AppTheme.pillRadius),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Row(
        children: [
          Expanded(
            child: _SegmentButton(
              label: 'Notes & Voice',
              selected: selectedTab == 0,
              accent: AppColors.indigo,
              onTap: () => onChanged(0),
            ),
          ),
          Expanded(
            child: _SegmentButton(
              label: 'OCR Text',
              selected: selectedTab == 1,
              accent: AppColors.cyan,
              trailingDotColor: dotColor,
              onTap: () => onChanged(1),
            ),
          ),
        ],
      ),
    );
  }
}

class _SegmentButton extends StatelessWidget {
  const _SegmentButton({
    required this.label,
    required this.selected,
    required this.accent,
    required this.onTap,
    this.trailingDotColor,
  });

  final String label;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;
  final Color? trailingDotColor;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 10),
        decoration: BoxDecoration(
          color: selected ? accent.withValues(alpha: 0.24) : Colors.transparent,
          borderRadius: BorderRadius.circular(AppTheme.pillRadius),
          border: Border.all(
            color: selected
                ? accent.withValues(alpha: 0.65)
                : Colors.transparent,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Flexible(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: selected ? Colors.white : AppColors.darkTextMuted,
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                ),
              ),
            ),
            if (trailingDotColor != null) ...[
              const SizedBox(width: 6),
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: trailingDotColor,
                  shape: BoxShape.circle,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _EditTopicNoteDialog extends StatefulWidget {
  const _EditTopicNoteDialog({
    required this.backgroundColor,
    required this.initialTopic,
    required this.initialNote,
  });

  final Color backgroundColor;
  final String initialTopic;
  final String initialNote;

  @override
  State<_EditTopicNoteDialog> createState() => _EditTopicNoteDialogState();
}

class _EditTopicNoteDialogState extends State<_EditTopicNoteDialog> {
  late final TextEditingController _topicController;
  late final TextEditingController _noteController;

  @override
  void initState() {
    super.initState();
    _topicController = TextEditingController(text: widget.initialTopic);
    _noteController = TextEditingController(text: widget.initialNote);
  }

  @override
  void dispose() {
    _topicController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: widget.backgroundColor,
      title: const Text('Edit Slide Topic & Note'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _topicController,
              autofocus: true,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'Topic Title',
                hintText: 'e.g. Deadlock Prevention',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _noteController,
              minLines: 3,
              maxLines: 6,
              decoration: const InputDecoration(
                labelText: 'Study Hint / Sticky Note',
                hintText: 'Key formula or professor emphasis...',
                alignLabelWithHint: true,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            (
              topicLabel: _topicController.text,
              noteText: _noteController.text,
            ),
          ),
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _EditOcrTextDialog extends StatefulWidget {
  const _EditOcrTextDialog({
    required this.backgroundColor,
    required this.initialText,
  });

  final Color backgroundColor;
  final String initialText;

  @override
  State<_EditOcrTextDialog> createState() => _EditOcrTextDialogState();
}

class _EditOcrTextDialogState extends State<_EditOcrTextDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: widget.backgroundColor,
      title: const Text('Edit Extracted Slide Text'),
      content: SingleChildScrollView(
        child: TextField(
          controller: _controller,
          autofocus: true,
          minLines: 5,
          maxLines: 10,
          decoration: const InputDecoration(
            labelText: 'Extracted Text (OCR)',
            hintText: 'Corrections are immediately searchable offline...',
            alignLabelWithHint: true,
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
