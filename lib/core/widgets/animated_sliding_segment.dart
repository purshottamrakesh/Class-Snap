import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_colors.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';

class SegmentOption<T> {
  const SegmentOption({
    required this.value,
    required this.label,
    this.icon,
    this.trailingDotColor,
    this.trailingDotLabel,
  });

  final T value;
  final String label;
  final IconData? icon;
  final Color? trailingDotColor;
  final String? trailingDotLabel;
}

/// Reusable animated sliding-thumb segmented pill toggle used across
/// FolderDetail, Camera, SlideViewer, and NotesAssistant.
class AnimatedSlidingSegment<T> extends StatelessWidget {
  const AnimatedSlidingSegment({
    super.key,
    required this.options,
    required this.selectedValue,
    required this.onChanged,
    this.accent = AppColors.indigo,
    this.height = 44,
    this.forceDark = false,
  });

  final List<SegmentOption<T>> options;
  final T selectedValue;
  final ValueChanged<T> onChanged;
  final Color accent;
  final double height;
  final bool forceDark;

  @override
  Widget build(BuildContext context) {
    assert(options.length >= 2, 'AnimatedSlidingSegment requires 2+ options.');
    final isDark = forceDark || Theme.of(context).brightness == Brightness.dark;
    final reduced = AppMotion.reduceMotion(context);
    final selectedIndex = options
        .indexWhere((o) => o.value == selectedValue)
        .clamp(0, options.length - 1);

    final trackColor = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : Colors.black.withValues(alpha: 0.05);
    final trackBorder = isDark
        ? Colors.white.withValues(alpha: 0.12)
        : AppColors.lightBorder;
    final thumbColor = isDark
        ? accent.withValues(alpha: 0.28)
        : Colors.white;
    final thumbBorder = isDark
        ? accent.withValues(alpha: 0.65)
        : accent.withValues(alpha: 0.35);

    return Container(
      constraints: BoxConstraints(minHeight: height),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: trackColor,
        borderRadius: BorderRadius.circular(AppTheme.pillRadius),
        border: Border.all(color: trackBorder),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final segWidth = constraints.maxWidth / options.length;
          return Stack(
            children: [
              AnimatedPositioned(
                duration: reduced
                    ? Duration.zero
                    : const Duration(milliseconds: 240),
                curve: Curves.easeOutCubic,
                left: selectedIndex * segWidth,
                top: 0,
                bottom: 0,
                width: segWidth,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: thumbColor,
                    borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                    border: Border.all(color: thumbBorder),
                    boxShadow: isDark
                        ? null
                        : [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.06),
                              blurRadius: 6,
                              offset: const Offset(0, 1),
                            ),
                          ],
                  ),
                ),
              ),
              Row(
                children: [
                  for (final opt in options)
                    Expanded(
                      child: Semantics(
                        button: true,
                        inMutuallyExclusiveGroup: true,
                        selected: opt.value == selectedValue,
                        excludeSemantics: true,
                        label: opt.trailingDotLabel != null
                            ? '${opt.label}, ${opt.trailingDotLabel}'
                            : opt.label,
                        child: InkWell(
                          borderRadius:
                              BorderRadius.circular(AppTheme.pillRadius),
                          onTap: () {
                            if (opt.value == selectedValue) return;
                            HapticFeedback.selectionClick();
                            onChanged(opt.value);
                          },
                          child: Center(
                            child: Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 6),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  if (opt.icon != null) ...[
                                    Icon(
                                      opt.icon,
                                      size: 14,
                                      color: opt.value == selectedValue
                                          ? (isDark
                                              ? Colors.white
                                              : accent)
                                          : (isDark
                                              ? AppColors.darkTextMuted
                                              : AppColors.lightTextMuted),
                                    ),
                                    const SizedBox(width: 4),
                                  ],
                                  Flexible(
                                    child: Text(
                                      opt.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: opt.value == selectedValue
                                            ? FontWeight.w700
                                            : FontWeight.w600,
                                        color: opt.value == selectedValue
                                            ? (isDark
                                                ? Colors.white
                                                : AppColors.lightTextPrimary)
                                            : (isDark
                                                ? AppColors.darkTextMuted
                                                : AppColors.lightTextMuted),
                                      ),
                                    ),
                                  ),
                                  if (opt.trailingDotColor != null) ...[
                                    const SizedBox(width: 5),
                                    Container(
                                      width: 6,
                                      height: 6,
                                      decoration: BoxDecoration(
                                        color: opt.trailingDotColor,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}
