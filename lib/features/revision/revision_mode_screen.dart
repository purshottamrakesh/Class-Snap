import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/database/models/slide_item.dart';
import '../../core/database/models/subject.dart';
import '../../core/security/safe_error_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/theme/app_states.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/bento_surface.dart';
import '../../core/widgets/slide_clarity_filter.dart';
import '../../core/widgets/vault_slide_image.dart';
import '../dashboard/providers/subjects_provider.dart';
import '../folder_detail/providers/slides_provider.dart';
import '../slide_viewer/widgets/voice_note_bar.dart';

/// Phase 2 + v1.4.0: Focused Exam Revision Mode with 3D Y-axis Flashcard Flip,
/// 3-mode clarity filter, mastery celebration glow, voice notes, and 1-tap triage.
class RevisionModeScreen extends ConsumerStatefulWidget {
  const RevisionModeScreen({super.key, required this.subjectId});

  final int subjectId;

  @override
  ConsumerState<RevisionModeScreen> createState() => _RevisionModeScreenState();
}

class _RevisionModeScreenState extends ConsumerState<RevisionModeScreen> {
  int _index = 0;
  bool _includeMastered = false;
  bool _revealHint = false;
  SlideClarityMode _clarityMode = SlideClarityMode.original;

  @override
  Widget build(BuildContext context) {
    final subjects = ref.watch(subjectsProvider).valueOrNull ?? [];
    final Subject? subject = subjects.cast<Subject?>().firstWhere(
          (s) => s?.id == widget.subjectId,
          orElse: () => null,
        );
    final accent = subject != null
        ? AppColors.fromHex(subject.colorHex)
        : AppColors.indigo;
    final slidesAsync = ref.watch(slidesBySubjectProvider(widget.subjectId));
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final reduced = AppMotion.reduceMotion(context);

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Close revision mode',
          icon: const Icon(Icons.close_rounded),
          onPressed: () => context.pop(),
        ),
        title: Text('${subject?.name ?? 'Exam'} Revision'),
        actions: [
          FilterChip(
            label: const Text('All Slides', style: TextStyle(fontSize: 12)),
            selected: _includeMastered,
            onSelected: (v) => setState(() {
              _includeMastered = v;
              _index = 0;
              _revealHint = false;
            }),
          ),
          const SizedBox(width: 6),
          IconButton(
            tooltip: 'Clarity Filter: ${_clarityMode.label}',
            icon: Icon(
              _clarityMode.icon,
              color: _clarityMode != SlideClarityMode.original
                  ? AppColors.cyan
                  : null,
            ),
            onPressed: () {
              HapticFeedback.selectionClick();
              setState(() => _clarityMode = _clarityMode.next);
            },
          ),
        ],
      ),
      body: slidesAsync.when(
        loading: () => const BentoListSkeleton(count: 2),
        error: (e, _) => StateFeedbackCard(
          icon: Icons.error_outline_rounded,
          accent: AppColors.coral,
          title: 'Could not start Revision Mode',
          subtitle: SafeErrorFormatter.format(
            e,
            fallback: 'Unable to load revision queue. Please try again.',
          ),
        ),
        data: (allSlides) {
          if (allSlides.isEmpty) {
            return StateFeedbackCard(
              icon: Icons.photo_camera_outlined,
              accent: accent,
              title: 'No slides to revise yet',
              subtitle:
                  'Capture slides in this subject folder first, then launch Exam Revision Mode.',
              actionLabel: 'Back to Folder',
              onAction: () => context.pop(),
            );
          }

          final queue = _includeMastered
              ? allSlides
              : [
                  ...allSlides.where(
                    (s) => s.revisionStatus == RevisionStatus.reviseAgain,
                  ),
                  ...allSlides.where(
                    (s) => s.revisionStatus == RevisionStatus.pending,
                  ),
                ];

          if (queue.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: BentoGlowCard(
                    accent: AppColors.mint,
                    glowIntensity: isDark ? 0.24 : 0.14,
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TweenAnimationBuilder<double>(
                          tween: Tween(begin: 0.75, end: 1.0),
                          duration: reduced
                              ? Duration.zero
                              : const Duration(milliseconds: 520),
                          curve: Curves.elasticOut,
                          builder: (_, scale, child) => Transform.scale(
                            scale: scale,
                            child: child,
                          ),
                          child: Container(
                            width: 72,
                            height: 72,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: AppColors.mint.withValues(alpha: 0.18),
                              boxShadow: [
                                BoxShadow(
                                  color: AppColors.mint.withValues(alpha: 0.35),
                                  blurRadius: 28,
                                  spreadRadius: 4,
                                ),
                              ],
                            ),
                            child: const Icon(
                              Icons.verified_rounded,
                              color: AppColors.mint,
                              size: 40,
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'Revision Queue Complete!',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '100% Mastered — all ${allSlides.length} slides in ${subject?.name ?? 'this subject'} are locked in.',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                        const SizedBox(height: 18),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: AppColors.mint,
                            foregroundColor: Colors.black,
                          ),
                          onPressed: () => setState(() {
                            _includeMastered = true;
                            _index = 0;
                          }),
                          icon: const Icon(Icons.replay_rounded, size: 18),
                          label: const Text('Review All Slides'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }

          final safeIdx = _index.clamp(0, queue.length - 1);
          final slide = queue[safeIdx];

          Future<void> markAndAdvance(RevisionStatus status) async {
            HapticFeedback.mediumImpact();
            await ref
                .read(slidesBySubjectProvider(widget.subjectId).notifier)
                .setRevisionStatus(slide, status);
            if (!mounted) return;
            setState(() {
              _revealHint = false;
              if (safeIdx + 1 < queue.length) {
                _index = safeIdx + 1;
              } else {
                _index = 0;
              }
            });
          }

          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                child: Column(
                  children: [
                    // Queue Progress + Active Clarity Filter Chip
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        Semantics(
                          container: true,
                          liveRegion: true,
                          child: Text(
                            'Card ${safeIdx + 1} of ${queue.length} in queue',
                            style: AppTypography.tabular(
                              Theme.of(context).textTheme.labelLarge,
                            ),
                          ),
                        ),
                        Wrap(
                          spacing: 6,
                          children: [
                            if (_clarityMode != SlideClarityMode.original)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.cyan.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(
                                    AppTheme.pillRadius,
                                  ),
                                ),
                                child: Text(
                                  _clarityMode.label,
                                  style: TextStyle(
                                    color: isDark
                                        ? AppColors.cyan
                                        : const Color(0xFF0E7490),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: accent.withValues(alpha: 0.15),
                                borderRadius:
                                    BorderRadius.circular(AppTheme.pillRadius),
                              ),
                              child: Text(
                                slide.revisionStatus.label,
                                style: TextStyle(
                                  color: accent,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // 3D Y-Axis Flippable Flashcard
                    Expanded(
                      child: TweenAnimationBuilder<double>(
                        key: ValueKey('flip_${slide.id ?? safeIdx}'),
                        tween: Tween<double>(end: _revealHint ? 1.0 : 0.0),
                        duration: reduced
                            ? Duration.zero
                            : const Duration(milliseconds: 380),
                        curve: Curves.easeOutCubic,
                        builder: (context, value, _) {
                          final angle = value * math.pi;
                          final showBack = angle > math.pi / 2;
                          return Transform(
                            alignment: Alignment.center,
                            transform: Matrix4.identity()
                              ..setEntry(3, 2, 0.0012)
                              ..rotateY(angle),
                            child: showBack
                                ? Transform(
                                    alignment: Alignment.center,
                                    transform: Matrix4.identity()
                                      ..rotateY(math.pi),
                                    child: _buildBackCard(
                                      context,
                                      slide,
                                      accent,
                                      isDark,
                                    ),
                                  )
                                : _buildFrontCard(
                                    context,
                                    slide,
                                    accent,
                                    isDark,
                                  ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 10),

                    // Flip Toggle Pill
                    SpringTactile(
                      semanticLabel: _revealHint
                          ? 'Flip to slide image'
                          : 'Reveal topic, notes, and OCR text',
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _revealHint = !_revealHint);
                      },
                      focusBorderRadius: AppTheme.pillRadius,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: isDark
                              ? AppColors.darkSurfaceElevated
                              : AppColors.lightSurface,
                          borderRadius:
                              BorderRadius.circular(AppTheme.pillRadius),
                          border: Border.all(
                            color: accent.withValues(alpha: 0.4),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.flip_rounded,
                              size: 16,
                              color: accent,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              _revealHint
                                  ? 'Flip to Slide Image'
                                  : 'Tap to reveal topic, notes & OCR',
                              style: TextStyle(
                                color: accent,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Triage Action Dock
                    FrostedGlassPill(
                      padding: const EdgeInsets.all(6),
                      child: Row(
                        children: [
                          Expanded(
                            child: _RevisionActionChip(
                              label: 'Revise Again',
                              color: AppColors.amber,
                              icon: Icons.replay_rounded,
                              onTap: () =>
                                  markAndAdvance(RevisionStatus.reviseAgain),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: _RevisionActionChip(
                              label: 'Skip / Next',
                              color: AppColors.indigo,
                              icon: Icons.skip_next_rounded,
                              onTap: () => setState(() {
                                _revealHint = false;
                                _index = (safeIdx + 1) % queue.length;
                              }),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: _RevisionActionChip(
                              label: 'Mastered',
                              color: AppColors.mint,
                              icon: Icons.check_circle_rounded,
                              filled: true,
                              onTap: () =>
                                  markAndAdvance(RevisionStatus.mastered),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildFrontCard(
    BuildContext context,
    SlideItem slide,
    Color accent,
    bool isDark,
  ) {
    return BentoGlowCard(
      accent: accent,
      glowIntensity: isDark ? 0.12 : 0.06,
      padding: const EdgeInsets.all(14),
      child: Column(
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
              child: InteractiveViewer(
                minScale: 1.0,
                maxScale: 3.5,
                child: _clarityMode.apply(
                  Center(
                    child: VaultSlideImage(
                      relPath: slide.imageRelPath,
                      accent: accent,
                      fit: BoxFit.contain,
                      emptyLabel: 'Recall topic from memory, then tap below!',
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (slide.tagList.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final tag in slide.tagList)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                    ),
                    child: Text(
                      '#$tag',
                      style: TextStyle(
                        color: accent,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBackCard(
    BuildContext context,
    SlideItem slide,
    Color accent,
    bool isDark,
  ) {
    return BentoGlowCard(
      accent: AppColors.cyan,
      glowIntensity: isDark ? 0.14 : 0.08,
      padding: const EdgeInsets.all(18),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.visibility_rounded, color: accent, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    slide.topicLabel.isEmpty
                        ? 'Untitled Lecture Slide'
                        : slide.topicLabel,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ],
            ),
            if (slide.tagList.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final tag in slide.tagList)
                    Chip(
                      label: Text(tag, style: const TextStyle(fontSize: 11)),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Text(
              'Study Note',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: isDark ? AppColors.cyan : const Color(0xFF0E7490),
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 4),
            Text(
              slide.noteText.isEmpty
                  ? 'No personal note added for this slide yet.'
                  : slide.noteText,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    height: 1.45,
                  ),
            ),
            const SizedBox(height: 14),
            Text(
              'Extracted Slide Text (OCR)',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: accent,
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 4),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: isDark
                    ? AppColors.darkSurfaceElevated
                    : AppColors.lightCanvas,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                ),
              ),
              child: Text(
                slide.ocrText.isEmpty
                    ? 'No extracted text available yet.'
                    : slide.ocrText,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      height: 1.45,
                    ),
              ),
            ),
            const SizedBox(height: 14),
            VoiceNoteBar(
              slide: slide,
              onAttached: (rel) => ref
                  .read(slidesBySubjectProvider(widget.subjectId).notifier)
                  .attachAudioMemo(slide, rel),
              onRemoved: () => ref
                  .read(slidesBySubjectProvider(widget.subjectId).notifier)
                  .removeAudioMemo(slide),
            ),
          ],
        ),
      ),
    );
  }
}

class _RevisionActionChip extends StatelessWidget {
  const _RevisionActionChip({
    required this.label,
    required this.color,
    required this.icon,
    required this.onTap,
    this.filled = false,
  });

  final String label;
  final Color color;
  final IconData icon;
  final VoidCallback onTap;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final readableColor = filled
        ? Colors.black
        : (isDark
            ? color
            : (color == AppColors.amber
                ? const Color(0xFFB45309)
                : color == AppColors.mint
                    ? const Color(0xFF047857)
                    : color == AppColors.cyan
                        ? const Color(0xFF0E7490)
                        : const Color(0xFF4F46E5)));
    return SpringTactile(
      semanticLabel: label,
      onTap: onTap,
      focusBorderRadius: AppTheme.pillRadius,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 8),
        decoration: BoxDecoration(
          color: filled ? color : color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(AppTheme.pillRadius),
          border: Border.all(
            color: filled ? color : color.withValues(alpha: 0.35),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 16, color: readableColor),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: readableColor,
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
