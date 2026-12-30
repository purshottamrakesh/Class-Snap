import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/database/models/subject.dart';
import '../../../core/security/safe_error_formatter.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_typography.dart';
import '../providers/subjects_provider.dart';

/// Screen 3: Quick Subject Picker Bottom Sheet with inline "+ New Subject".
class SubjectPickerSheet extends ConsumerStatefulWidget {
  const SubjectPickerSheet({
    super.key,
    this.activeSubjectId,
    this.onSubjectSelected,
  });

  final int? activeSubjectId;
  final ValueChanged<Subject>? onSubjectSelected;

  static Future<Subject?> show(
    BuildContext context, {
    int? activeSubjectId,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;

    return showModalBottomSheet<Subject>(
      context: context,
      isScrollControlled: true,
      backgroundColor: bg,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetRadius),
        ),
        side: BorderSide(color: border, width: 1),
      ),
      builder: (_) => SubjectPickerSheet(activeSubjectId: activeSubjectId),
    );
  }

  @override
  ConsumerState<SubjectPickerSheet> createState() => _SubjectPickerSheetState();
}

class _SubjectPickerSheetState extends ConsumerState<SubjectPickerSheet> {
  final _nameController = TextEditingController();
  int _selectedColorIdx = 0;
  DateTime? _examDate;
  bool _creating = false;
  String? _createError;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _handleCreate() async {
    final name = _nameController.text.trim();
    if (name.isEmpty || _creating) return;

    setState(() {
      _creating = true;
      _createError = null;
    });
    HapticFeedback.mediumImpact();

    try {
      final created = await ref.read(subjectsProvider.notifier).createSubject(
            name: name,
            colorHex: AppColors.subjectPaletteHex[_selectedColorIdx],
            examDateMs: _examDate?.millisecondsSinceEpoch,
          );

      if (!mounted) return;
      _nameController.clear();
      setState(() {
        _creating = false;
        _examDate = null;
      });

      if (widget.onSubjectSelected != null) {
        widget.onSubjectSelected!(created);
      } else {
        Navigator.of(context).pop(created);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _creating = false;
        _createError = SafeErrorFormatter.format(
          e,
          fallback: 'Could not save subject. Please try again.',
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final subjectsAsync = ref.watch(subjectsProvider);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final innerBg = isDark ? AppColors.darkCanvas : AppColors.lightCanvas;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final primary =
        isDark ? AppColors.darkTextPrimary : AppColors.lightTextPrimary;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 12, 20, 20 + bottomInset),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: border,
                borderRadius: BorderRadius.circular(AppTheme.pillRadius),
              ),
            ),
          ),
          const SizedBox(height: 18),
          Text(
            'Select Subject Folder',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text(
            'Slides snap straight into the active folder.',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 16),

          // 2-column grid of Subject pills
          subjectsAsync.when(
            loading: () => const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
            error: (e, _) => Text(
              SafeErrorFormatter.format(
                e,
                fallback: 'Could not load subjects.',
              ),
            ),
            data: (subjects) {
              if (subjects.isEmpty) {
                return Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: innerBg,
                    borderRadius:
                        BorderRadius.circular(AppTheme.innerTileRadius),
                    border: Border.all(color: border),
                  ),
                  child: Text(
                    'No subjects yet — create your first subject below.',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                );
              }

              return ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: GridView.builder(
                  shrinkWrap: true,
                  itemCount: subjects.length,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: 2.7,
                  ),
                  itemBuilder: (context, idx) {
                    final subject = subjects[idx];
                    final isActive = subject.id == widget.activeSubjectId;
                    final accent = AppColors.fromHex(subject.colorHex);

                    return SpringTactile(
                      onTap: () {
                        ref.read(selectedSubjectIdProvider.notifier).state =
                            subject.id;
                        if (widget.onSubjectSelected != null) {
                          widget.onSubjectSelected!(subject);
                        } else {
                          Navigator.of(context).pop(subject);
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: isActive
                              ? accent.withValues(alpha: 0.14)
                              : innerBg,
                          borderRadius:
                              BorderRadius.circular(AppTheme.innerTileRadius),
                          border: Border.all(
                            color: isActive ? accent : border,
                            width: isActive ? 1.5 : 1,
                          ),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(
                                color: accent,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    subject.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelLarge
                                        ?.copyWith(fontSize: 13),
                                  ),
                                  Text(
                                    '${subject.slideCount} slides',
                                    style: AppTypography.tabular(
                                      Theme.of(context)
                                          .textTheme
                                          .labelSmall
                                          ?.copyWith(fontSize: 10),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (isActive)
                              Icon(
                                Icons.check_circle_rounded,
                                color: accent,
                                size: 18,
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              );
            },
          ),

          const SizedBox(height: 18),
          Divider(height: 1, color: border),
          const SizedBox(height: 16),

          // Inline "+ New Subject" row + 5 accent color circles
          Text(
            '+ New Subject',
            style: Theme.of(context)
                .textTheme
                .labelLarge
                ?.copyWith(color: AppColors.indigo),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _nameController,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _handleCreate(),
                  style: Theme.of(context).textTheme.bodyLarge,
                  decoration: InputDecoration(
                    hintText: 'e.g. Operating Systems',
                    hintStyle: Theme.of(context).textTheme.bodyMedium,
                    filled: true,
                    fillColor: innerBg,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    border: OutlineInputBorder(
                      borderRadius:
                          BorderRadius.circular(AppTheme.innerTileRadius),
                      borderSide: BorderSide(color: border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius:
                          BorderRadius.circular(AppTheme.innerTileRadius),
                      borderSide: BorderSide(color: border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius:
                          BorderRadius.circular(AppTheme.innerTileRadius),
                      borderSide: const BorderSide(color: AppColors.indigo),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SpringTactile(
                onTap: _handleCreate,
                child: Container(
                  height: 46,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: BoxDecoration(
                    color: AppColors.indigo,
                    borderRadius:
                        BorderRadius.circular(AppTheme.innerTileRadius),
                  ),
                  child: Center(
                    child: _creating
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Text(
                            'Add',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                  ),
                ),
              ),
            ],
          ),
          if (_createError != null) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: AppColors.coral.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
                border: Border.all(
                  color: AppColors.coral.withValues(alpha: 0.45),
                ),
              ),
              child: Text(
                _createError!,
                style: const TextStyle(
                  color: AppColors.coral,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: List.generate(AppColors.subjectPalette.length, (i) {
              final color = AppColors.subjectPalette[i];
              final selected = i == _selectedColorIdx;
              return GestureDetector(
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() => _selectedColorIdx = i);
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  margin: const EdgeInsets.only(right: 12),
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                    border: selected
                        ? Border.all(color: primary, width: 2.5)
                        : null,
                  ),
                ),
              );
            }),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                onTap: () async {
                  HapticFeedback.selectionClick();
                  final now = DateTime.now();
                  final picked = await showDatePicker(
                    context: context,
                    initialDate:
                        _examDate ?? now.add(const Duration(days: 14)),
                    firstDate: DateTime(now.year, now.month, now.day),
                    lastDate: now.add(const Duration(days: 730)),
                    helpText: 'Optional Exam Date',
                  );
                  if (picked != null && mounted) {
                    setState(() => _examDate = picked);
                  }
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: _examDate != null
                        ? AppColors.indigo.withValues(alpha: 0.14)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                    border: Border.all(
                      color: _examDate != null
                          ? AppColors.indigo.withValues(alpha: 0.55)
                          : (Theme.of(context).brightness == Brightness.dark
                              ? AppColors.darkBorder
                              : AppColors.lightBorder),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.event_available_rounded,
                        size: 15,
                        color: _examDate != null
                            ? AppColors.indigo
                            : Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.color ??
                                AppColors.darkTextMuted,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _examDate == null
                            ? 'Optional: Set Exam Date'
                            : 'Exam: ${_formatShortDate(_examDate!)}',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: _examDate != null
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: _examDate != null ? AppColors.indigo : primary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_examDate != null)
                IconButton(
                  tooltip: 'Clear exam date',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 28,
                  ),
                  onPressed: () => setState(() => _examDate = null),
                  icon: const Icon(
                    Icons.close_rounded,
                    size: 16,
                    color: AppColors.coral,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  static String _formatShortDate(DateTime dt) {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${dt.day} ${months[dt.month - 1]} ${dt.year}';
  }
}
