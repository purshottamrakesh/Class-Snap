import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../core/database/models/slide_item.dart';
import '../../core/platform/platform_bridge.dart';
import '../../core/security/safe_error_formatter.dart';
import '../../core/storage/local_file_service.dart';
import '../../core/study/study_streak_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/bento_surface.dart';
import '../../core/widgets/animated_sliding_segment.dart';
import '../../core/widgets/slide_clarity_filter.dart';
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
  SlideClarityMode _clarityMode = SlideClarityMode.original;
  int _drawerTab = 0; // 0 = Notes & Voice, 1 = OCR Text
  bool _runningOcr = false;
  bool _editingImage = false;
  bool _sharingSlide = false;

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
        error: (e, _) => Center(
          child: Text(
            SafeErrorFormatter.format(e, fallback: 'Could not load slide.'),
            style: const TextStyle(color: Colors.white),
          ),
        ),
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
                    child: _clarityMode.apply(
                      Center(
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
                        tooltip: 'Back',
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
                        tooltip: 'Clarity: ${_clarityMode.label}',
                        constraints: const BoxConstraints(
                          minWidth: 36,
                          minHeight: 36,
                        ),
                        padding: EdgeInsets.zero,
                        icon: Icon(
                          _clarityMode.icon,
                          color: _clarityMode != SlideClarityMode.original
                              ? AppColors.cyan
                              : Colors.white,
                          size: 19,
                        ),
                        onPressed: () {
                          HapticFeedback.selectionClick();
                          setState(() => _clarityMode = _clarityMode.next);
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

              // Bottom Thumbnail Scrubber + Frosted Glass Collapsible Context Sheet
              Positioned(
                left: 12,
                right: 12,
                bottom: MediaQuery.paddingOf(context).bottom + 12,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (slides.length > 1 && !_drawerExpanded)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _ThumbnailScrubberStrip(
                          slides: slides,
                          activeIndex: safeIdx,
                          onSelect: (idx) {
                            HapticFeedback.selectionClick();
                            setState(() => _currentIndex = idx);
                            if (AppMotion.reduceMotion(context)) {
                              _pageController.jumpToPage(idx);
                            } else {
                              _pageController.animateToPage(
                                idx,
                                duration: const Duration(milliseconds: 240),
                                curve: Curves.easeOutCubic,
                              );
                            }
                          },
                        ),
                      ),
                    FrostedGlassPill(
                  forceDark: true,
                  borderRadius: AppTheme.cardRadius,
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        button: true,
                        expanded: _drawerExpanded,
                        label: _drawerExpanded
                            ? 'Collapse slide details drawer'
                            : 'Expand slide details drawer',
                        child: InkWell(
                          borderRadius: BorderRadius.circular(10),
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
                              tooltip: 'Edit topic and note',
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
                      ),
                      if (_drawerExpanded) ...[
                        const SizedBox(height: 10),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: MediaQuery.sizeOf(context).height * 0.55,
                          ),
                          child: SingleChildScrollView(
                            child: Theme(
                              data: AppTheme.dark,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                        AnimatedSlidingSegment<int>(
                          forceDark: true,
                          accent: _drawerTab == 0
                              ? AppColors.indigo
                              : AppColors.cyan,
                          selectedValue: _drawerTab,
                          onChanged: (tab) => setState(() => _drawerTab = tab),
                          options: [
                            const SegmentOption<int>(
                              value: 0,
                              label: 'Notes & Voice',
                              icon: Icons.sticky_note_2_outlined,
                            ),
                            SegmentOption<int>(
                              value: 1,
                              label: 'OCR Text',
                              icon: Icons.document_scanner_rounded,
                              trailingDotLabel: currentSlide.ocrText.isNotEmpty
                                  ? 'OCR indexed'
                                  : (currentSlide.ocrStatus == OcrStatus.pending
                                      ? 'OCR pending'
                                      : (currentSlide.ocrStatus ==
                                              OcrStatus.failed
                                          ? 'OCR failed'
                                          : 'No OCR text')),
                              trailingDotColor: currentSlide.ocrText.isNotEmpty
                                  ? AppColors.cyan
                                  : (currentSlide.ocrStatus == OcrStatus.pending
                                      ? Colors.amberAccent
                                      : (currentSlide.ocrStatus ==
                                              OcrStatus.failed
                                          ? AppColors.coral
                                          : Colors.white38)),
                            ),
                          ],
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
                          if (currentSlide.tagList.isNotEmpty ||
                              currentSlide.hasSourceUrl) ...[
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final tag in currentSlide.tagList)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.indigo
                                          .withValues(alpha: 0.22),
                                      borderRadius: BorderRadius.circular(
                                        AppTheme.pillRadius,
                                      ),
                                      border: Border.all(
                                        color: AppColors.indigo
                                            .withValues(alpha: 0.5),
                                      ),
                                    ),
                                    child: Text(
                                      '#$tag',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                if (currentSlide.hasSourceUrl)
                                  ActionChip(
                                    visualDensity: VisualDensity.compact,
                                    avatar: const Icon(
                                      Icons.link_rounded,
                                      size: 14,
                                      color: AppColors.cyan,
                                    ),
                                    backgroundColor:
                                        AppColors.cyan.withValues(alpha: 0.16),
                                    side: BorderSide(
                                      color:
                                          AppColors.cyan.withValues(alpha: 0.45),
                                    ),
                                    label: const Text(
                                      'Open Lecture Link',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    onPressed: () => _openSourceUrl(
                                      context,
                                      currentSlide.sourceUrl,
                                    ),
                                  ),
                              ],
                            ),
                          ],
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
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _openSourceUrl(BuildContext context, String rawUrl) async {
    final messenger = ScaffoldMessenger.of(context);
    final safe = SlideItem.validateSourceUrl(rawUrl);
    if (safe == null || safe.isEmpty) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Only valid HTTPS lecture links can be opened.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    try {
      final launched = await launchUrl(
        Uri.parse(safe),
        mode: LaunchMode.externalApplication,
      );
      if (!launched && mounted) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Could not open lecture link on this device.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            SafeErrorFormatter.format(e, fallback: 'Could not open link.'),
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _editTopicDialog(BuildContext context, SlideItem slide) async {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final res = await showDialog<
        ({String topicLabel, String noteText, String tags, String sourceUrl})>(
      context: context,
      builder: (_) => _EditTopicNoteDialog(
        backgroundColor: bg,
        initialTopic: slide.topicLabel,
        initialNote: slide.noteText,
        initialTags: slide.tags,
        initialSourceUrl: slide.sourceUrl,
      ),
    );
    if (res == null || !mounted) return;
    await ref
        .read(slidesBySubjectProvider(widget.subjectId).notifier)
        .updateTopicAndNote(
          slide,
          topicLabel: res.topicLabel,
          noteText: res.noteText,
          tags: res.tags,
          sourceUrl: res.sourceUrl,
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
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFBE123C),
              foregroundColor: Colors.white,
            ),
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

class _ThumbnailScrubberStrip extends StatelessWidget {
  const _ThumbnailScrubberStrip({
    required this.slides,
    required this.activeIndex,
    required this.onSelect,
  });

  final List<SlideItem> slides;
  final int activeIndex;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final reduced = AppMotion.reduceMotion(context);
    return SizedBox(
      height: 54,
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          decoration: BoxDecoration(
            color: AppColors.frostedGlassDark,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
          ),
          child: ListView.separated(
            shrinkWrap: true,
            scrollDirection: Axis.horizontal,
            itemCount: slides.length,
            separatorBuilder: (_, __) => const SizedBox(width: 6),
            itemBuilder: (context, idx) {
              final slide = slides[idx];
              final isActive = idx == activeIndex;
              return Semantics(
                button: true,
                selected: isActive,
                excludeSemantics: true,
                label: 'Jump to slide ${idx + 1}',
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => onSelect(idx),
                  child: AnimatedContainer(
                    duration: reduced
                        ? Duration.zero
                        : const Duration(milliseconds: 180),
                    width: isActive ? 48 : 44,
                    height: 44,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: isActive
                            ? AppColors.cyan
                            : Colors.white.withValues(alpha: 0.18),
                        width: isActive ? 2 : 1,
                      ),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Opacity(
                        opacity: isActive ? 1.0 : 0.65,
                        child: VaultSlideImage(
                          relPath: slide.imageRelPath,
                          accent: AppColors.indigo,
                          fit: BoxFit.cover,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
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
    this.initialTags = '',
    this.initialSourceUrl = '',
  });

  final Color backgroundColor;
  final String initialTopic;
  final String initialNote;
  final String initialTags;
  final String initialSourceUrl;

  @override
  State<_EditTopicNoteDialog> createState() => _EditTopicNoteDialogState();
}

class _EditTopicNoteDialogState extends State<_EditTopicNoteDialog> {
  late final TextEditingController _topicController;
  late final TextEditingController _noteController;
  late final TextEditingController _urlController;
  late final TextEditingController _timestampController;
  late final Set<String> _selectedTags;
  String? _urlError;

  @override
  void initState() {
    super.initState();
    _topicController = TextEditingController(text: widget.initialTopic);
    _noteController = TextEditingController(text: widget.initialNote);
    _urlController = TextEditingController(text: widget.initialSourceUrl);
    _timestampController = TextEditingController();
    _selectedTags = widget.initialTags
        .split(',')
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toSet();
  }

  @override
  void dispose() {
    _topicController.dispose();
    _noteController.dispose();
    _urlController.dispose();
    _timestampController.dispose();
    super.dispose();
  }

  void _save() {
    final rawUrl = _urlController.text.trim();
    final builtUrl = SlideItem.buildTimestampedUrl(
      rawUrl,
      _timestampController.text,
    );
    if (builtUrl == null) {
      setState(() {
        _urlError = 'Enter a valid https:// lecture or YouTube link.';
      });
      return;
    }
    Navigator.pop(
      context,
      (
        topicLabel: _topicController.text.trim(),
        noteText: _noteController.text.trim(),
        tags: SlideItem.sanitizeTags(_selectedTags.join(',')),
        sourceUrl: builtUrl,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: widget.backgroundColor,
      title: const Text('Edit Slide Topic & Note'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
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
              minLines: 2,
              maxLines: 5,
              decoration: const InputDecoration(
                labelText: 'Study Hint / Sticky Note',
                hintText: 'Key formula or professor emphasis...',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Quick Tags',
              style: Theme.of(context).textTheme.labelMedium,
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final tag in SlideItem.quickTags)
                  FilterChip(
                    label: Text(tag, style: const TextStyle(fontSize: 11.5)),
                    selected: _selectedTags.contains(tag),
                    visualDensity: VisualDensity.compact,
                    onSelected: (on) {
                      setState(() {
                        if (on) {
                          _selectedTags.add(tag);
                        } else {
                          _selectedTags.remove(tag);
                        }
                      });
                    },
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _urlController,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              onChanged: (_) {
                if (_urlError != null) setState(() => _urlError = null);
              },
              decoration: InputDecoration(
                labelText: 'Lecture / YouTube Link (HTTPS, Optional)',
                hintText: 'https://youtu.be/...',
                errorText: _urlError,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _timestampController,
              keyboardType: TextInputType.datetime,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Timestamp (mm:ss, Optional)',
                hintText: 'e.g. 12:30',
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
          onPressed: _save,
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
