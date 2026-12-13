import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import '../../../core/database/models/subject.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/bento_surface.dart';

/// Responsive, hover-lifted Bento card for a Subject Folder with subtle ambient
/// accent wash, animated progress ring + bar, and Hero icon continuity.
class BentoSubjectCard extends StatefulWidget {
  const BentoSubjectCard({
    super.key,
    required this.subject,
    required this.index,
    required this.onTap,
    this.onLongPress,
    this.isSelected = false,
  });

  final Subject subject;
  final int index;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool isSelected;

  static IconData resolveIcon(String key) {
    return switch (key) {
      'cpu' => Icons.memory_rounded,
      'db' || 'database' => Icons.storage_rounded,
      'network' => Icons.hub_rounded,
      'math' => Icons.functions_rounded,
      'code' => Icons.terminal_rounded,
      _ => Icons.auto_stories_rounded,
    };
  }

  @override
  State<BentoSubjectCard> createState() => _BentoSubjectCardState();
}

class _BentoSubjectCardState extends State<BentoSubjectCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.fromHex(widget.subject.colorHex);
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final textPrimary =
        isDark ? AppColors.darkTextPrimary : AppColors.lightTextPrimary;
    final textMuted =
        isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted;
    final reduced = AppMotion.reduceMotion(context);

    final isTall = widget.index % 3 == 0;
    final heroTag = 'subject_icon_${widget.subject.id ?? widget.index}';
    final iconData = BentoSubjectCard.resolveIcon(widget.subject.iconKey);
    final highlighted = _hovered || widget.isSelected;

    Widget card = SpringTactile(
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      hoverLift: -3.0,
      focusBorderRadius: AppTheme.cardRadius,
      semanticLabel:
          '${widget.subject.name}, ${widget.subject.slideCount} slides, ${widget.subject.revisionPercent}% mastered',
      onHoverChanged: (hover) {
        if (_hovered != hover) setState(() => _hovered = hover);
      },
      child: BentoGlowCard(
        accent: accent,
        minHeight: isTall ? 182 : 162,
        glowIntensity: isDark ? 0.14 : 0.08,
        highlighted: highlighted,
        padding: EdgeInsets.zero,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppTheme.cardRadius - 1),
          child: Stack(
            children: [
              // Subtle background watermark icon
              Positioned(
                right: -12,
                top: 22,
                child: AnimatedScale(
                  scale: highlighted && !reduced ? 1.08 : 1.0,
                  duration: AppMotion.hoverTransition,
                  curve: AppMotion.easeOutCubic,
                  child: Icon(
                    iconData,
                    size: 88,
                    color: accent.withValues(
                      alpha: highlighted
                          ? (isDark ? 0.08 : 0.09)
                          : (isDark ? 0.045 : 0.055),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Top Row: Hero badge + mastery ratio / hover cue
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Hero(
                          tag: heroTag,
                          child: Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color:
                                  accent.withValues(alpha: isDark ? 0.20 : 0.14),
                              borderRadius: BorderRadius.circular(
                                AppTheme.innerTileRadius,
                              ),
                              border: Border.all(
                                color: accent.withValues(
                                  alpha: highlighted ? 0.65 : 0.40,
                                ),
                                width: 1,
                              ),
                            ),
                            child: Icon(iconData, color: accent, size: 20),
                          ),
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: accent.withValues(
                                  alpha: isDark ? 0.15 : 0.12,
                                ),
                                borderRadius: BorderRadius.circular(
                                  AppTheme.pillRadius,
                                ),
                                border: Border.all(
                                  color: accent.withValues(alpha: 0.28),
                                ),
                              ),
                              child: Text(
                                '${widget.subject.masteredCount}/${widget.subject.slideCount}',
                                style: AppTypography.tabular(
                                  TextStyle(
                                    color: accent,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                            AnimatedContainer(
                              duration: AppMotion.hoverTransition,
                              width: highlighted ? 22 : 0,
                              child: AnimatedOpacity(
                                opacity: highlighted ? 1.0 : 0.0,
                                duration: AppMotion.hoverTransition,
                                child: Padding(
                                  padding: const EdgeInsets.only(left: 4),
                                  child: Icon(
                                    Icons.arrow_forward_rounded,
                                    size: 16,
                                    color: accent,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    SizedBox(height: isTall ? 28 : 16),

                    // Title + Slide count + Progress Ring
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                widget.subject.name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context)
                                    .textTheme
                                    .titleMedium
                                    ?.copyWith(
                                      color: textPrimary,
                                      fontWeight: FontWeight.w700,
                                      height: 1.2,
                                    ),
                              ),
                              const SizedBox(height: 5),
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    '${widget.subject.slideCount} ${widget.subject.slideCount == 1 ? 'slide' : 'slides'}',
                                    style: AppTypography.tabular(
                                      Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.copyWith(
                                            color: textMuted,
                                            fontSize: 12.5,
                                          ),
                                    ),
                                  ),
                                  if (widget.subject.examCountdownLabel()
                                      case final examLabel?)
                                    Builder(
                                      builder: (context) {
                                        final days =
                                            widget.subject.daysUntilExam();
                                        final badgeColor = days != null &&
                                                days < 0
                                            ? textMuted
                                            : (days != null && days <= 3
                                                ? AppColors.coral
                                                : (days != null && days <= 7
                                                    ? (isDark
                                                        ? const Color(
                                                            0xFFFBBF24,
                                                          )
                                                        : const Color(
                                                            0xFFD97706,
                                                          ))
                                                    : accent));
                                        return Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: badgeColor.withValues(
                                              alpha: 0.14,
                                            ),
                                            borderRadius: BorderRadius.circular(
                                              AppTheme.pillRadius,
                                            ),
                                            border: Border.all(
                                              color: badgeColor.withValues(
                                                alpha: 0.45,
                                              ),
                                            ),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                Icons.event_rounded,
                                                size: 10.5,
                                                color: badgeColor,
                                              ),
                                              const SizedBox(width: 3),
                                              Text(
                                                examLabel,
                                                style: AppTypography.tabular(
                                                  TextStyle(
                                                    color: badgeColor,
                                                    fontSize: 10.5,
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        );
                                      },
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        RevisionProgressRing(
                          progress: widget.subject.revisionProgress,
                          percent: widget.subject.revisionPercent,
                          accent: accent,
                          trackColor: border,
                          textColor: textPrimary,
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // Animated horizontal mastery progress bar
                    ClipRRect(
                      borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                      child: SizedBox(
                        height: 4,
                        child: Stack(
                          children: [
                            Container(
                              color:
                                  border.withValues(alpha: isDark ? 0.7 : 0.9),
                            ),
                            TweenAnimationBuilder<double>(
                              tween: Tween(
                                begin: 0,
                                end: widget.subject.revisionProgress
                                    .clamp(0.0, 1.0),
                              ),
                              duration: reduced
                                  ? Duration.zero
                                  : const Duration(milliseconds: 650),
                              curve: AppMotion.easeOutCubic,
                              builder: (context, value, _) {
                                return FractionallySizedBox(
                                  widthFactor: value,
                                  alignment: Alignment.centerLeft,
                                  child: Container(
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        colors: [
                                          accent,
                                          Color.lerp(
                                                accent,
                                                Colors.white,
                                                0.25,
                                              ) ??
                                              accent,
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ],
                        ),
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

    if (reduced) return card;

    return card
        .animate(delay: Duration(milliseconds: 38 * (widget.index % 8)))
        .fadeIn(duration: 300.ms, curve: Curves.easeOutCubic)
        .scale(
          begin: const Offset(0.96, 0.96),
          end: const Offset(1, 1),
          duration: 320.ms,
          curve: Curves.easeOutCubic,
        )
        .slideY(
          begin: 0.05,
          end: 0,
          duration: 320.ms,
          curve: Curves.easeOutCubic,
        );
  }
}

class RevisionProgressRing extends StatelessWidget {
  const RevisionProgressRing({
    super.key,
    required this.progress,
    required this.percent,
    required this.accent,
    required this.trackColor,
    required this.textColor,
    this.size = 42,
    this.strokeWidth = 3.4,
    this.fontSize = 10.5,
  });

  final double progress;
  final int percent;
  final Color accent;
  final Color trackColor;
  final Color textColor;
  final double size;
  final double strokeWidth;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final reduced = AppMotion.reduceMotion(context);
    return SizedBox(
      width: size,
      height: size,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: progress.clamp(0.0, 1.0)),
        duration: reduced ? Duration.zero : const Duration(milliseconds: 680),
        curve: AppMotion.easeOutCubic,
        builder: (context, value, _) {
          return CustomPaint(
            painter: _RingPainter(
              progress: value,
              accent: accent,
              trackColor: trackColor,
              strokeWidth: strokeWidth,
            ),
            child: Center(
              child: Text(
                '$percent%',
                style: AppTypography.tabular(
                  TextStyle(
                    fontSize: fontSize,
                    fontWeight: FontWeight.w700,
                    color: textColor,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({
    required this.progress,
    required this.accent,
    required this.trackColor,
    required this.strokeWidth,
  });

  final double progress;
  final Color accent;
  final Color trackColor;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.width - strokeWidth) / 2;

    final trackPaint = Paint()
      ..color = trackColor.withValues(alpha: 0.8)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;

    final activePaint = Paint()
      ..color = accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    canvas.drawCircle(center, radius, trackPaint);
    if (progress > 0) {
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        2 * math.pi * progress,
        false,
        activePaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _RingPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.accent != accent;
}
