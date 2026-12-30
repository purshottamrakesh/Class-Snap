import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/database/models/note_item.dart';
import '../../core/database/models/slide_item.dart';
import '../../core/database/models/subject.dart';
import '../../core/permissions/permission_service.dart';
import '../../core/security/safe_error_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/theme/app_states.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/bento_surface.dart';
import '../../core/widgets/animated_sliding_segment.dart';
import '../../core/widgets/vault_slide_image.dart';
import '../assistant/providers/assistant_provider.dart';
import '../dashboard/providers/subjects_provider.dart';
import '../dashboard/widgets/bento_subject_card.dart';
import '../portability/services/pdf_export_service.dart';
import 'providers/slides_provider.dart';

/// Screen 4: Subject Folder Detail & Drag-to-Reorder View.
class FolderDetailScreen extends ConsumerStatefulWidget {
  const FolderDetailScreen({super.key, required this.subjectId});

  final int subjectId;

  @override
  ConsumerState<FolderDetailScreen> createState() => _FolderDetailScreenState();
}

class _FolderDetailScreenState extends ConsumerState<FolderDetailScreen> {
  RevisionStatus? _filterStatus;
  String? _filterTag;
  bool _gridMode = false;
  bool _exportingPdf = false;
  bool _importingPhoto = false;
  bool _selectionMode = false;
  bool _deletingSelected = false;
  final Set<int> _selectedSlideIds = <int>{};

  void _enterSelectionWith(SlideItem slide) {
    HapticFeedback.mediumImpact();
    setState(() {
      _selectionMode = true;
      if (slide.id != null) {
        _selectedSlideIds.add(slide.id!);
      }
    });
  }

  void _toggleSelectionMode() {
    HapticFeedback.selectionClick();
    setState(() {
      _selectionMode = !_selectionMode;
      _selectedSlideIds.clear();
    });
  }

  void _toggleSlideSelected(SlideItem slide) {
    final id = slide.id;
    if (id == null) return;
    HapticFeedback.selectionClick();
    setState(() {
      if (!_selectedSlideIds.remove(id)) {
        _selectedSlideIds.add(id);
      }
    });
  }

  void _toggleSelectAll(List<SlideItem> visibleSlides) {
    final visibleIds = visibleSlides.map((s) => s.id).whereType<int>().toSet();
    if (visibleIds.isEmpty) return;
    HapticFeedback.selectionClick();
    setState(() {
      final allVisibleSelected =
          visibleIds.every(_selectedSlideIds.contains);
      if (allVisibleSelected) {
        _selectedSlideIds.removeAll(visibleIds);
      } else {
        _selectedSlideIds.addAll(visibleIds);
      }
    });
  }

  Future<void> _confirmAndDeleteSelected(List<SlideItem> allSlides) async {
    if (_deletingSelected) return;
    final toDelete = allSlides
        .where((s) => s.id != null && _selectedSlideIds.contains(s.id))
        .toList();
    if (toDelete.isEmpty) return;

    final count = toDelete.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete $count ${count == 1 ? 'Slide' : 'Slides'}?'),
        content: Text(
          'Permanently removes the selected ${count == 1 ? 'slide image' : '$count slide images'}, attached voice memos, notes, and OCR text from your private vault.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.coral,
              foregroundColor: Colors.white,
            ),
            child: Text('Delete ($count)'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _deletingSelected = true);
    HapticFeedback.mediumImpact();
    try {
      await ref
          .read(slidesBySubjectProvider(widget.subjectId).notifier)
          .deleteSlides(toDelete);
      if (!mounted) return;
      setState(() {
        _selectionMode = false;
        _selectedSlideIds.clear();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Deleted $count ${count == 1 ? 'slide' : 'slides'} and associated content.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            SafeErrorFormatter.format(
              e,
              fallback: 'Could not delete selected slides.',
            ),
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) setState(() => _deletingSelected = false);
    }
  }

  Future<void> _importSlidePhoto() async {
    if (_importingPhoto) return;
    setState(() => _importingPhoto = true);
    HapticFeedback.selectionClick();
    try {
      await PermissionService.instance.ensureStoragePermission();
      final picked = await FilePicker.pickFiles(type: FileType.image);
      if (picked.isEmpty || !mounted) return;
      final notifier =
          ref.read(slidesBySubjectProvider(widget.subjectId).notifier);
      var importedCount = 0;
      String? lastName;
      for (final file in picked) {
        if (!kIsWeb && file.path != null) {
          await notifier.addCapturedSlide(File(file.path!));
        } else {
          final bytes = await file.readAsBytes();
          await notifier.addImportedImageBytes(bytes, fileName: file.name);
        }
        importedCount += 1;
        lastName = file.name;
      }
      if (!mounted) return;
      final message = importedCount == 1
          ? 'Added "$lastName" to subject vault.'
          : 'Added $importedCount slides to subject vault.';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            SafeErrorFormatter.format(e, fallback: 'Could not import image.'),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _importingPhoto = false);
    }
  }

  Future<void> _exportSubjectPdf(
    Subject? subject,
    List<SlideItem> slides,
  ) async {
    if (_exportingPdf) return;
    final targetSubject = subject ??
        Subject(
          id: widget.subjectId,
          name: 'Subject Notes',
          colorHex: AppColors.indigo.toARGB32().toRadixString(16),
          createdAt: DateTime.now().millisecondsSinceEpoch,
        );

    setState(() => _exportingPdf = true);
    HapticFeedback.selectionClick();
    try {
      List<NoteItem> notes = const [];
      try {
        notes = await ref.read(notesBySubjectProvider(widget.subjectId).future);
      } catch (_) {
        notes = const [];
      }

      if (slides.isEmpty && notes.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Capture at least one slide or note before exporting PDF.'),
          ),
        );
        return;
      }

      final pdfBytes = await PdfExportService.buildSubjectPdfBytes(
        subject: targetSubject,
        slides: slides,
        notes: notes,
      );
      final fileName = PdfExportService.sanitizeFileName(
        '${targetSubject.name}_notes',
        extension: 'pdf',
      );
      final savedUri = await PdfExportService.saveExportBytes(
        bytes: pdfBytes,
        fileName: fileName,
        mimeType: 'application/pdf',
        dialogTitle: 'Export Subject Study Packet (.pdf)',
      );
      if (!mounted) return;
      if (savedUri == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('PDF export canceled.')),
        );
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Exported $fileName (${(pdfBytes.length / 1024).toStringAsFixed(0)} KB).',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            SafeErrorFormatter.format(e, fallback: 'PDF export failed.'),
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _exportingPdf = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final subjects = ref.watch(subjectsProvider).valueOrNull ?? [];
    final Subject? subject = subjects.cast<Subject?>().firstWhere(
          (s) => s?.id == widget.subjectId,
          orElse: () => null,
        );
    final slidesAsync = ref.watch(slidesBySubjectProvider(widget.subjectId));
    final accent = subject != null
        ? AppColors.fromHex(subject.colorHex)
        : AppColors.indigo;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final reduced = AppMotion.reduceMotion(context);

    final allSlidesList = slidesAsync.valueOrNull ?? const <SlideItem>[];
    final validSlideIds = allSlidesList.map((s) => s.id).whereType<int>().toSet();
    final activeSelectedIds = _selectedSlideIds.intersection(validSlideIds);
    final selectedCount = activeSelectedIds.length;
    bool matchesFilters(SlideItem s) {
      if (_filterStatus != null && s.revisionStatus != _filterStatus) {
        return false;
      }
      if (_filterTag != null &&
          !s.tagList
              .any((t) => t.toLowerCase() == _filterTag!.toLowerCase())) {
        return false;
      }
      return true;
    }

    final visibleSlidesForSelection =
        allSlidesList.where(matchesFilters).toList();
    final visibleIds =
        visibleSlidesForSelection.map((s) => s.id).whereType<int>().toSet();
    final allVisibleSelected =
        visibleIds.isNotEmpty && visibleIds.every(activeSelectedIds.contains);

    return PopScope(
      canPop: !_selectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selectionMode) {
          _toggleSelectionMode();
        }
      },
      child: Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: _selectionMode ? 'Cancel Selection' : 'Back',
          icon: Icon(
            _selectionMode
                ? Icons.close_rounded
                : Icons.arrow_back_ios_new_rounded,
            size: _selectionMode ? 22 : 19,
          ),
          onPressed: _selectionMode ? _toggleSelectionMode : () => context.pop(),
        ),
        title: _selectionMode
            ? Text(
                '$selectedCount Selected',
                overflow: TextOverflow.ellipsis,
              )
            : Row(
          children: [
            Hero(
              tag: 'subject_icon_${widget.subjectId}',
              child: Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: accent.withValues(alpha: 0.4)),
                ),
                child: Icon(
                  BentoSubjectCard.resolveIcon(subject?.iconKey ?? 'book'),
                  color: accent,
                  size: 16,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                subject?.name ?? 'Subject Folder',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: _selectionMode
            ? [
                _FolderActionPill(
                  icon: allVisibleSelected
                      ? Icons.deselect_rounded
                      : Icons.select_all_rounded,
                  label: allVisibleSelected ? 'Clear' : 'All',
                  accent: accent,
                  tooltip: allVisibleSelected
                      ? 'Clear selection'
                      : 'Select all slides',
                  semanticLabel: allVisibleSelected
                      ? 'Clear slide selection'
                      : 'Select all visible slides',
                  showLabel: true,
                  onTap: visibleIds.isEmpty
                      ? null
                      : () => _toggleSelectAll(visibleSlidesForSelection),
                ),
                const SizedBox(width: 8),
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: _ViewModePill(
                    gridMode: _gridMode,
                    accent: accent,
                    onToggle: (next) {
                      HapticFeedback.selectionClick();
                      setState(() => _gridMode = next);
                    },
                  ),
                ),
              ]
            : [
          _FolderActionPill(
            icon: Icons.picture_as_pdf_rounded,
            label: 'PDF',
            accent: AppColors.amber,
            tooltip: 'Export Notes & Slides to PDF',
            semanticLabel: 'Export Subject to PDF',
            busy: _exportingPdf,
            showLabel: MediaQuery.sizeOf(context).width >= 540,
            onTap: _exportingPdf
                ? null
                : () => _exportSubjectPdf(
                      subject,
                      slidesAsync.valueOrNull ?? const [],
                    ),
          ),
          const SizedBox(width: 5),
          _FolderActionPill(
            icon: Icons.psychology_rounded,
            label: 'Revise',
            accent: AppColors.mint,
            tooltip: 'Exam Revision Mode',
            semanticLabel: 'Exam Revision Mode',
            showLabel: MediaQuery.sizeOf(context).width >= 540,
            onTap: () {
              HapticFeedback.selectionClick();
              context.push('/revision/${widget.subjectId}');
            },
          ),
          const SizedBox(width: 5),
          _FolderActionPill(
            icon: Icons.auto_awesome_rounded,
            label: 'Ask Notes',
            accent: AppColors.cyan,
            tooltip: 'Ask Notes Assistant',
            semanticLabel: 'Ask Notes Assistant',
            showLabel: MediaQuery.sizeOf(context).width >= 540,
            onTap: () {
              HapticFeedback.selectionClick();
              context.push('/assistant/${widget.subjectId}');
            },
          ),
          const SizedBox(width: 5),
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: _ViewModePill(
              gridMode: _gridMode,
              accent: accent,
              onToggle: (next) {
                HapticFeedback.selectionClick();
                setState(() => _gridMode = next);
              },
            ),
          ),
        ],
      ),
      floatingActionButton: _selectionMode
          ? SpringTactile(
              onTap: selectedCount == 0 || _deletingSelected
                  ? null
                  : () => _confirmAndDeleteSelected(allSlidesList),
              focusBorderRadius: AppTheme.pillRadius,
              semanticLabel: 'Delete selected slides',
              child: FrostedGlassPill(
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: selectedCount > 0
                            ? AppColors.coral
                            : AppColors.darkTextMuted.withValues(alpha: 0.35),
                        shape: BoxShape.circle,
                      ),
                      child: _deletingSelected
                          ? const Padding(
                              padding: EdgeInsets.all(6),
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(
                              Icons.delete_outline_rounded,
                              color: Colors.white,
                              size: 16,
                            ),
                    ),
                    const SizedBox(width: 9),
                    Text(
                      selectedCount == 0
                          ? 'Tap slides to select'
                          : 'Delete ($selectedCount)',
                      style: TextStyle(
                        color: selectedCount > 0
                            ? AppColors.coral
                            : (isDark
                                ? AppColors.darkTextMuted
                                : AppColors.lightTextMuted),
                        fontWeight: FontWeight.w700,
                        fontSize: 13.5,
                      ),
                    ),
                  ],
                ),
              ),
            )
          : SpringTactile(
        onTap: () {
          ref.read(selectedSubjectIdProvider.notifier).state = widget.subjectId;
          context.push('/camera', extra: widget.subjectId);
        },
        focusBorderRadius: AppTheme.pillRadius,
        semanticLabel: 'Snap lecture slide',
        child: FrostedGlassPill(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: accent,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.camera_alt_rounded,
                  color: Colors.white,
                  size: 15,
                ),
              ),
              const SizedBox(width: 9),
              Text(
                'Snap Slide',
                style: TextStyle(
                  color: isDark
                      ? AppColors.darkTextPrimary
                      : AppColors.lightTextPrimary,
                  fontWeight: FontWeight.w700,
                  fontSize: 13.5,
                ),
              ),
            ],
          ),
        ),
      ),
      body: Stack(
        children: [
          Positioned(
            top: -80,
            right: -60,
            child: IgnorePointer(
              child: Container(
                width: 240,
                height: 240,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      accent.withValues(alpha: isDark ? 0.12 : 0.06),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: slidesAsync.when(
                loading: () => const BentoListSkeleton(count: 4),
                error: (e, _) => StateFeedbackCard(
                  icon: Icons.error_outline_rounded,
                  accent: AppColors.coral,
                  title: 'Could not load slides',
                  subtitle: SafeErrorFormatter.format(
                    e,
                    fallback: 'Please try again.',
                  ),
                  actionLabel: 'Retry',
                  onAction: () => ref
                      .read(slidesBySubjectProvider(widget.subjectId).notifier)
                      .refresh(),
                ),
                data: (allSlides) {
                  final filtered = allSlides.where(matchesFilters).toList();
                  final usedTags = <String>{
                    for (final s in allSlides)
                      for (final t in s.tagList) t,
                    if (_filterTag != null) _filterTag!,
                  }.toList();

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 6, 20, 10),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(
                              child: Wrap(
                                crossAxisAlignment: WrapCrossAlignment.center,
                                spacing: 8,
                                runSpacing: 2,
                                children: [
                                  Text(
                                    '${allSlides.length} ${allSlides.length == 1 ? 'Slide' : 'Slides'}',
                                    style: AppTypography.tabular(
                                      Theme.of(context).textTheme.labelLarge,
                                    ),
                                  ),
                                  Text(
                                    _selectionMode
                                        ? '· Tap slides to select'
                                        : (_gridMode
                                            ? '· Hold to select'
                                            : '· Hold to select · Drag to order'),
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context).textTheme.bodyMedium,
                                  ),
                                ],
                              ),
                            ),
                            if (allSlides.isNotEmpty) ...[
                              const SizedBox(width: 6),
                              SpringTactile(
                                onTap: _toggleSelectionMode,
                                focusBorderRadius: AppTheme.pillRadius,
                                semanticLabel: _selectionMode
                                    ? 'Cancel Slide Selection'
                                    : 'Select Multiple Slides',
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: (_selectionMode
                                            ? AppColors.coral
                                            : accent)
                                        .withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(
                                      AppTheme.pillRadius,
                                    ),
                                    border: Border.all(
                                      color: (_selectionMode
                                              ? AppColors.coral
                                              : accent)
                                          .withValues(alpha: 0.35),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        _selectionMode
                                            ? Icons.close_rounded
                                            : Icons.checklist_rounded,
                                        size: 14,
                                        color: _selectionMode
                                            ? AppColors.coral
                                            : accent,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        _selectionMode ? 'Cancel' : 'Select',
                                        style: TextStyle(
                                          color: _selectionMode
                                              ? AppColors.coral
                                              : accent,
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                            const SizedBox(width: 6),
                            SpringTactile(
                              onTap: _importingPhoto ? null : _importSlidePhoto,
                              focusBorderRadius: AppTheme.pillRadius,
                              semanticLabel: 'Import Slide Photo',
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: accent.withValues(alpha: 0.14),
                                  borderRadius:
                                      BorderRadius.circular(AppTheme.pillRadius),
                                  border: Border.all(
                                    color: accent.withValues(alpha: 0.35),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (_importingPhoto)
                                      SizedBox(
                                        width: 12,
                                        height: 12,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: accent,
                                        ),
                                      )
                                    else
                                      Icon(
                                        Icons.add_photo_alternate_rounded,
                                        size: 14,
                                        color: accent,
                                      ),
                                    const SizedBox(width: 4),
                                    Text(
                                      'Import',
                                      style: TextStyle(
                                        color: accent,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(
                        height: 38,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          children: [
                            _FilterPill(
                              label: 'All (${allSlides.length})',
                              accent: accent,
                              selected:
                                  _filterStatus == null && _filterTag == null,
                              onTap: () => setState(() {
                                _filterStatus = null;
                                _filterTag = null;
                              }),
                            ),
                            const SizedBox(width: 8),
                            for (final status in RevisionStatus.values) ...[
                              _FilterPill(
                                label: status.label,
                                accent: accent,
                                selected: _filterStatus == status,
                                onTap: () => setState(() {
                                  _filterStatus = _filterStatus == status
                                      ? null
                                      : status;
                                }),
                              ),
                              const SizedBox(width: 8),
                            ],
                            for (final tag in usedTags) ...[
                              _FilterPill(
                                label: '#$tag',
                                accent: AppColors.cyan,
                                selected: _filterTag?.toLowerCase() ==
                                    tag.toLowerCase(),
                                onTap: () => setState(() {
                                  _filterTag = _filterTag?.toLowerCase() ==
                                          tag.toLowerCase()
                                      ? null
                                      : tag;
                                }),
                              ),
                              const SizedBox(width: 8),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      Expanded(
                        child: filtered.isEmpty
                            ? StateFeedbackCard(
                                icon: allSlides.isEmpty
                                    ? Icons.photo_camera_outlined
                                    : Icons.filter_list_off_rounded,
                                accent: accent,
                                title: allSlides.isEmpty
                                    ? 'No slides captured yet'
                                    : 'No slides match this filter',
                                subtitle: allSlides.isEmpty
                                    ? 'Snap lecture slides directly into this subject vault—private and offline.'
                                    : 'Switch back to All slides to view and reorder your entire sequence.',
                                actionLabel: allSlides.isEmpty
                                    ? 'Snap First Slide'
                                    : 'Show All Slides',
                                onAction: allSlides.isEmpty
                                    ? () {
                                        ref
                                            .read(selectedSubjectIdProvider
                                                .notifier)
                                            .state = widget.subjectId;
                                        context.push(
                                          '/camera',
                                          extra: widget.subjectId,
                                        );
                                      }
                                    : () => setState(() {
                                          _filterStatus = null;
                                          _filterTag = null;
                                        }),
                              )
                            : AnimatedSwitcher(
                                duration: reduced
                                    ? Duration.zero
                                    : const Duration(milliseconds: 240),
                                child: _gridMode
                                    ? LayoutBuilder(
                                        key: const ValueKey('grid_view'),
                                        builder: (context, c) {
                                          final cols =
                                              c.maxWidth >= 660 ? 3 : 2;
                                          return GridView.builder(
                                            padding: const EdgeInsets.fromLTRB(
                                              20,
                                              4,
                                              20,
                                              100,
                                            ),
                                            gridDelegate:
                                                SliverGridDelegateWithFixedCrossAxisCount(
                                              crossAxisCount: cols,
                                              mainAxisSpacing: 14,
                                              crossAxisSpacing: 14,
                                              childAspectRatio: 0.9,
                                            ),
                                            itemCount: filtered.length,
                                            itemBuilder: (context, idx) {
                                              final slide = filtered[idx];
                                              final selected = slide.id != null &&
                                                  activeSelectedIds
                                                      .contains(slide.id);
                                              return _SlideGridTile(
                                                slide: slide,
                                                accent: accent,
                                                sequenceNumber: idx + 1,
                                                selectionMode: _selectionMode,
                                                selected: selected,
                                                onLongPress: () =>
                                                    _enterSelectionWith(slide),
                                                onTap: _selectionMode
                                                    ? () =>
                                                        _toggleSlideSelected(
                                                          slide,
                                                        )
                                                    : () => context.push(
                                                          '/viewer/${widget.subjectId}',
                                                          extra: idx,
                                                        ),
                                              );
                                            },
                                          );
                                        },
                                      )
                                    : ReorderableListView.builder(
                                        key: const ValueKey('list_view'),
                                        padding: const EdgeInsets.fromLTRB(
                                          20,
                                          4,
                                          20,
                                          100,
                                        ),
                                        buildDefaultDragHandles: false,
                                        itemCount: filtered.length,
                                        onReorderStart: (_) =>
                                            HapticFeedback.mediumImpact(),
                                        onReorder: (oldIndex, newIndex) {
                                          if (_filterStatus != null ||
                                              _filterTag != null ||
                                              _selectionMode) {
                                            return;
                                          }
                                          HapticFeedback.selectionClick();
                                          ref
                                              .read(
                                                slidesBySubjectProvider(
                                                  widget.subjectId,
                                                ).notifier,
                                              )
                                              .reorder(oldIndex, newIndex);
                                        },
                                        proxyDecorator:
                                            (child, index, animation) {
                                          return Material(
                                            color: Colors.transparent,
                                            child: Container(
                                              decoration: BoxDecoration(
                                                borderRadius:
                                                    BorderRadius.circular(
                                                  AppTheme.innerTileRadius,
                                                ),
                                                border: Border.all(
                                                  color: accent,
                                                  width: 1.5,
                                                ),
                                              ),
                                              child: child,
                                            ),
                                          );
                                        },
                                        itemBuilder: (context, idx) {
                                          final slide = filtered[idx];
                                          final selected = slide.id != null &&
                                              activeSelectedIds
                                                  .contains(slide.id);
                                          return _SlideReorderRow(
                                            key: ValueKey(slide.id ?? idx),
                                            slide: slide,
                                            index: idx,
                                            accent: accent,
                                            canDrag: _filterStatus == null &&
                                                _filterTag == null &&
                                                !_selectionMode,
                                            selectionMode: _selectionMode,
                                            selected: selected,
                                            onLongPress: () =>
                                                _enterSelectionWith(slide),
                                            onTap: _selectionMode
                                                ? () =>
                                                    _toggleSlideSelected(slide)
                                                : () => context.push(
                                                      '/viewer/${widget.subjectId}',
                                                      extra: idx,
                                                    ),
                                          );
                                        },
                                      ),
                              ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
    ),
    );
  }
}

class _ViewModePill extends StatelessWidget {
  const _ViewModePill({
    required this.gridMode,
    required this.accent,
    required this.onToggle,
  });

  final bool gridMode;
  final Color accent;
  final ValueChanged<bool> onToggle;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 98,
      child: AnimatedSlidingSegment<bool>(
        height: 32,
        accent: accent,
        selectedValue: gridMode,
        onChanged: onToggle,
        options: const [
          SegmentOption<bool>(value: false, label: 'List'),
          SegmentOption<bool>(value: true, label: 'Grid'),
        ],
      ),
    );
  }
}

class _FilterPill extends StatefulWidget {
  const _FilterPill({
    required this.label,
    required this.accent,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final Color accent;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_FilterPill> createState() => _FilterPillState();
}

class _FilterPillState extends State<_FilterPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final muted = isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted;

    return SpringTactile(
      onTap: widget.onTap,
      focusBorderRadius: AppTheme.pillRadius,
      onHoverChanged: (h) => setState(() => _hovered = h),
      child: AnimatedContainer(
        duration: AppMotion.hoverTransition,
        curve: AppMotion.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: widget.selected
              ? widget.accent.withValues(alpha: 0.18)
              : (_hovered
                  ? widget.accent.withValues(alpha: 0.08)
                  : surface),
          borderRadius: BorderRadius.circular(AppTheme.pillRadius),
          border: Border.all(
            color: widget.selected
                ? widget.accent
                : (_hovered
                    ? widget.accent.withValues(alpha: 0.45)
                    : border),
          ),
        ),
        child: Text(
          widget.label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: widget.selected ? FontWeight.w700 : FontWeight.w600,
            color: widget.selected ? widget.accent : muted,
          ),
        ),
      ),
    );
  }
}

class _SlideReorderRow extends StatefulWidget {
  const _SlideReorderRow({
    super.key,
    required this.slide,
    required this.index,
    required this.accent,
    required this.canDrag,
    required this.selectionMode,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final SlideItem slide;
  final int index;
  final Color accent;
  final bool canDrag;
  final bool selectionMode;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  State<_SlideReorderRow> createState() => _SlideReorderRowState();
}

class _SlideReorderRowState extends State<_SlideReorderRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final muted = isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted;
    final reduced = AppMotion.reduceMotion(context);
    final seq = (widget.index + 1).toString().padLeft(2, '0');

    Widget row = Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: SpringTactile(
        onTap: widget.onTap,
        onLongPress: widget.selectionMode ? null : widget.onLongPress,
        hoverLift: -1.5,
        focusBorderRadius: AppTheme.innerTileRadius,
        onHoverChanged: (h) => setState(() => _hovered = h),
        child: BentoGlowCard(
          accent: widget.accent,
          borderRadius: AppTheme.innerTileRadius,
          padding: const EdgeInsets.all(12),
          glowIntensity: widget.selected
              ? 0.20
              : (isDark ? 0.08 : 0.05),
          highlighted: _hovered || widget.selected,
          child: Row(
            children: [
              if (widget.selectionMode)
                AnimatedContainer(
                  duration: AppMotion.microInteraction,
                  width: 34,
                  height: 34,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: widget.selected
                        ? widget.accent
                        : widget.accent.withValues(alpha: 0.08),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: widget.selected ? widget.accent : muted,
                      width: 1.8,
                    ),
                  ),
                  child: widget.selected
                      ? const Icon(
                          Icons.check_rounded,
                          color: Colors.white,
                          size: 18,
                        )
                      : null,
                )
              else
                Container(
                  width: 34,
                  height: 34,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: widget.accent.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(10),
                    border:
                        Border.all(color: widget.accent.withValues(alpha: 0.3)),
                  ),
                  child: Text(
                    seq,
                    style: AppTypography.tabular(
                      TextStyle(
                        color: widget.accent,
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ),
              const SizedBox(width: 12),
              Hero(
                tag: 'slide_${widget.slide.id ?? widget.index}',
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: _SlideThumbnail(
                    relPath: widget.slide.imageRelPath,
                    accent: widget.accent,
                    width: 58,
                    height: 58,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.slide.topicLabel.isEmpty
                          ? 'Lecture Slide #$seq'
                          : widget.slide.topicLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                    const SizedBox(height: 5),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: widget.accent.withValues(alpha: 0.12),
                            borderRadius:
                                BorderRadius.circular(AppTheme.pillRadius),
                          ),
                          child: Text(
                            widget.slide.revisionStatus.label,
                            style: TextStyle(
                              color: widget.accent,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (widget.slide.hasNote) ...[
                          const SizedBox(width: 8),
                          const Icon(
                            Icons.sticky_note_2_outlined,
                            size: 14,
                            color: AppColors.amber,
                          ),
                        ],
                        if (widget.slide.hasAudio) ...[
                          const SizedBox(width: 6),
                          const Icon(
                            Icons.graphic_eq_rounded,
                            size: 14,
                            color: AppColors.cyan,
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              if (widget.canDrag)
                ReorderableDragStartListener(
                  index: widget.index,
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Icon(
                      Icons.drag_indicator_rounded,
                      color: muted,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    if (reduced) return row;

    return row
        .animate(delay: Duration(milliseconds: 35 * (widget.index % 8)))
        .fadeIn(duration: 280.ms, curve: Curves.easeOutCubic)
        .slideY(begin: 0.05, end: 0);
  }
}

class _SlideGridTile extends StatefulWidget {
  const _SlideGridTile({
    required this.slide,
    required this.accent,
    required this.sequenceNumber,
    required this.selectionMode,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final SlideItem slide;
  final Color accent;
  final int sequenceNumber;
  final bool selectionMode;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  State<_SlideGridTile> createState() => _SlideGridTileState();
}

class _SlideGridTileState extends State<_SlideGridTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final reduced = AppMotion.reduceMotion(context);
    final seq = widget.sequenceNumber.toString().padLeft(2, '0');

    Widget tile = SpringTactile(
      onTap: widget.onTap,
      onLongPress: widget.selectionMode ? null : widget.onLongPress,
      hoverLift: -2.0,
      focusBorderRadius: AppTheme.innerTileRadius,
      onHoverChanged: (h) => setState(() => _hovered = h),
      child: BentoGlowCard(
        accent: widget.accent,
        borderRadius: AppTheme.innerTileRadius,
        padding: EdgeInsets.zero,
        highlighted: _hovered || widget.selected,
        glowIntensity: widget.selected
            ? 0.22
            : (isDark ? 0.10 : 0.06),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppTheme.innerTileRadius - 1),
          child: Stack(
            fit: StackFit.expand,
            children: [
              _SlideThumbnail(
                relPath: widget.slide.imageRelPath,
                accent: widget.accent,
                width: double.infinity,
                height: double.infinity,
              ),
              if (widget.selected)
                IgnorePointer(
                  child: Container(
                    color: widget.accent.withValues(alpha: 0.22),
                  ),
                ),
              Positioned(
                top: 8,
                left: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.frostedGlassDark,
                    borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                  ),
                  child: Text(
                    seq,
                    style: AppTypography.tabular(
                      const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
              if (widget.selectionMode)
                Positioned(
                  top: 8,
                  right: 8,
                  child: AnimatedContainer(
                    duration: AppMotion.microInteraction,
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color: widget.selected
                          ? widget.accent
                          : AppColors.frostedGlassDark,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Colors.white,
                        width: 1.6,
                      ),
                    ),
                    child: widget.selected
                        ? const Icon(
                            Icons.check_rounded,
                            color: Colors.white,
                            size: 15,
                          )
                        : null,
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    if (reduced) return tile;

    return tile
        .animate(
          delay: Duration(milliseconds: 35 * (widget.sequenceNumber % 8)),
        )
        .fadeIn(duration: 280.ms)
        .scale(begin: const Offset(0.96, 0.96), end: const Offset(1, 1));
  }
}

class _SlideThumbnail extends StatelessWidget {
  const _SlideThumbnail({
    required this.relPath,
    required this.accent,
    required this.width,
    required this.height,
  });

  final String relPath;
  final Color accent;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    return VaultSlideImage(
      relPath: relPath,
      accent: accent,
      width: width,
      height: height,
      borderRadius: BorderRadius.circular(10),
    );
  }
}

class _FolderActionPill extends StatelessWidget {
  const _FolderActionPill({
    required this.icon,
    required this.label,
    required this.accent,
    required this.tooltip,
    required this.semanticLabel,
    required this.showLabel,
    required this.onTap,
    this.busy = false,
  });

  final IconData icon;
  final String label;
  final Color accent;
  final String tooltip;
  final String semanticLabel;
  final bool showLabel;
  final VoidCallback? onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: SpringTactile(
        onTap: onTap,
        focusBorderRadius: AppTheme.pillRadius,
        semanticLabel: semanticLabel,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 10),
          padding: EdgeInsets.symmetric(
            horizontal: showLabel ? 11 : 8,
            vertical: 6,
          ),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(AppTheme.pillRadius),
            border: Border.all(color: accent.withValues(alpha: 0.4)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (busy)
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: accent,
                  ),
                )
              else
                Icon(icon, color: accent, size: 14),
              if (showLabel) ...[
                const SizedBox(width: 4),
                Text(
                  label,
                  style: TextStyle(
                    color: accent,
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
