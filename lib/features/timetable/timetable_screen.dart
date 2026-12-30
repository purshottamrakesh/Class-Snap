import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/database/models/subject.dart';
import '../../core/database/models/timetable_slot.dart';
import '../../core/notifications/notification_service.dart';
import '../../core/permissions/permission_service.dart';
import '../../core/security/safe_error_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/theme/app_states.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/bento_surface.dart';
import '../dashboard/providers/subjects_provider.dart';
import 'providers/timetable_provider.dart';

/// Phase 2: Weekly Timetable & Auto-Folder Matcher.
class TimetableScreen extends ConsumerStatefulWidget {
  const TimetableScreen({super.key});

  @override
  ConsumerState<TimetableScreen> createState() => _TimetableScreenState();
}

class _TimetableScreenState extends ConsumerState<TimetableScreen> {
  late int _selectedDay;
  bool _remindersEnabled = true;

  @override
  void initState() {
    super.initState();
    _selectedDay = DateTime.now().weekday;
    _loadReminderPref();
  }

  Future<void> _loadReminderPref() async {
    final enabled = await NotificationService.instance.areRemindersEnabled();
    if (!mounted) return;
    setState(() => _remindersEnabled = enabled);
  }

  Future<void> _toggleReminders(bool next) async {
    HapticFeedback.selectionClick();
    if (next) {
      final granted =
          await PermissionService.instance.ensureNotificationPermission();
      if (!granted) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              'Enable Notifications permission to receive class reminders.',
            ),
            action: SnackBarAction(
              label: 'Settings',
              onPressed: () =>
                  PermissionService.instance.openSystemSettings(),
            ),
          ),
        );
        return;
      }
    }
    await NotificationService.instance.setRemindersEnabled(next);
    await ref.read(timetableProvider.notifier).refreshReminders();
    if (!mounted) return;
    setState(() => _remindersEnabled = next);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          next
              ? 'Lecture alerts enabled (5 min before class).'
              : 'Lecture alerts paused.',
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _showAddSlotSheet(List<Subject> subjects) async {
    if (subjects.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Create a subject first to schedule it.')),
      );
      return;
    }

    var subjectId = subjects.first.id!;
    var day = _selectedDay;
    var start = const TimeOfDay(hour: 10, minute: 0);
    var end = const TimeOfDay(hour: 11, minute: 0);
    String? errorMsg;
    var saving = false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        final bg = isDark ? AppColors.darkSurface : AppColors.lightSurface;
        final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;

        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return Container(
              decoration: BoxDecoration(
                color: bg,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(24)),
                border: Border.all(color: border),
              ),
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Add Lecture Slot',
                    style: Theme.of(ctx).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Camera automatically selects this subject during class hours.',
                    style: Theme.of(ctx).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<int>(
                    initialValue: subjectId,
                    decoration: const InputDecoration(labelText: 'Subject'),
                    items: [
                      for (final s in subjects)
                        if (s.id != null)
                          DropdownMenuItem(
                            value: s.id!,
                            child: Text(s.name),
                          ),
                    ],
                    onChanged: (v) {
                      if (v != null) setModalState(() => subjectId = v);
                    },
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<int>(
                    initialValue: day,
                    decoration: const InputDecoration(labelText: 'Day of Week'),
                    items: [
                      for (var d = 1; d <= 7; d++)
                        DropdownMenuItem(
                          value: d,
                          child: Text(TimetableSlot.dayNames[d - 1]),
                        ),
                    ],
                    onChanged: (v) {
                      if (v != null) setModalState(() => day = v);
                    },
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.schedule_rounded, size: 17),
                          label: Text('Start: ${start.format(ctx)}'),
                          onPressed: () async {
                            final picked = await showTimePicker(
                              context: ctx,
                              initialTime: start,
                            );
                            if (picked != null) {
                              setModalState(() {
                                start = picked;
                                errorMsg = null;
                              });
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.schedule_rounded, size: 17),
                          label: Text('End: ${end.format(ctx)}'),
                          onPressed: () async {
                            final picked = await showTimePicker(
                              context: ctx,
                              initialTime: end,
                            );
                            if (picked != null) {
                              setModalState(() {
                                end = picked;
                                errorMsg = null;
                              });
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                  if (errorMsg != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      errorMsg!,
                      style: const TextStyle(
                        color: AppColors.coral,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.indigo,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppTheme.pillRadius),
                        ),
                      ),
                      onPressed: saving
                          ? null
                          : () async {
                              final sMins = start.hour * 60 + start.minute;
                              final eMins = end.hour * 60 + end.minute;
                              if (eMins <= sMins) {
                                setModalState(
                                  () => errorMsg =
                                      'End time must be after start time.',
                                );
                                return;
                              }
                              setModalState(() {
                                saving = true;
                                errorMsg = null;
                              });
                              try {
                                await ref
                                    .read(timetableProvider.notifier)
                                    .addSlot(
                                      subjectId: subjectId,
                                      dayOfWeek: day,
                                      startMinutes: sMins,
                                      endMinutes: eMins,
                                    );
                                if (mounted) setState(() => _selectedDay = day);
                                if (ctx.mounted) Navigator.pop(ctx);
                              } catch (e) {
                                if (ctx.mounted) {
                                  setModalState(() {
                                    saving = false;
                                    errorMsg = SafeErrorFormatter.format(
                                      e,
                                      fallback: 'Could not save class slot. Please try again.',
                                    );
                                  });
                                }
                              }
                            },
                      child: saving
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Text('Save Class Slot'),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final slotsAsync = ref.watch(timetableProvider);
    final subjects = ref.watch(subjectsProvider).valueOrNull ?? [];
    final liveMatch = ref.watch(activeTimetableMatchProvider);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final muted = isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted;

    final Subject? liveSubject = liveMatch == null
        ? null
        : subjects.cast<Subject?>().firstWhere(
              (s) => s?.id == liveMatch.subjectId,
              orElse: () => null,
            );

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 19),
          onPressed: () => context.pop(),
        ),
        title: const Text('Weekly Timetable'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: SpringTactile(
              onTap: () => _showAddSlotSheet(subjects),
              focusBorderRadius: AppTheme.pillRadius,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(
                  color: AppColors.indigo.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                  border: Border.all(
                    color: AppColors.indigo.withValues(alpha: 0.36),
                  ),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.add_rounded, size: 16, color: AppColors.indigo),
                    SizedBox(width: 4),
                    Text(
                      'Add Class',
                      style: TextStyle(
                        color: AppColors.indigo,
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 920),
          child: Column(
            children: [
              // Live Auto-Matcher Status Banner
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 14),
                child: BentoGlowCard(
                  accent: liveSubject != null
                      ? AppColors.fromHex(liveSubject.colorHex)
                      : AppColors.indigo,
                  glowIntensity: isDark ? 0.14 : 0.08,
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(
                          color: (liveSubject != null
                                  ? AppColors.mint
                                  : AppColors.indigo)
                              .withValues(alpha: 0.16),
                          borderRadius:
                              BorderRadius.circular(AppTheme.innerTileRadius),
                        ),
                        child: Icon(
                          liveSubject != null
                              ? Icons.bolt_rounded
                              : Icons.calendar_today_rounded,
                          color: liveSubject != null
                              ? AppColors.mint
                              : AppColors.indigo,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              liveSubject != null
                                  ? 'Live Match · ${liveSubject.name}'
                                  : 'Auto-Matcher Ready',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            Text(
                              liveSubject != null
                                  ? '${liveMatch!.timeRangeLabel} · Camera auto-files photos here'
                                  : 'No lecture scheduled right now (±5 min buffer)',
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                          ],
                        ),
                      ),
                      if (liveSubject?.id != null)
                        SpringTactile(
                          onTap: () {
                            ref
                                .read(selectedSubjectIdProvider.notifier)
                                .state = liveSubject!.id;
                            context.push('/camera');
                          },
                          focusBorderRadius: AppTheme.pillRadius,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.mint,
                              borderRadius:
                                  BorderRadius.circular(AppTheme.pillRadius),
                            ),
                            child: const Text(
                              'Snap Now',
                              style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        )
                      else
                        Tooltip(
                          message: _remindersEnabled
                              ? 'Lecture alerts on (5 min before)'
                              : 'Enable lecture alerts',
                          child: IconButton(
                            onPressed: () =>
                                _toggleReminders(!_remindersEnabled),
                            icon: Icon(
                              _remindersEnabled
                                  ? Icons.notifications_active_rounded
                                  : Icons.notifications_off_outlined,
                              color: _remindersEnabled
                                  ? AppColors.indigo
                                  : muted,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),

              // Mon-Sun Segmented Selector
              SizedBox(
                height: 42,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  itemCount: 7,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, idx) {
                    final dayNum = idx + 1;
                    final selected = dayNum == _selectedDay;
                    final isToday = dayNum == DateTime.now().weekday;
                    return SpringTactile(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _selectedDay = dayNum);
                      },
                      focusBorderRadius: AppTheme.pillRadius,
                      child: AnimatedContainer(
                        duration: AppMotion.hoverTransition,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: selected
                              ? AppColors.indigo.withValues(alpha: 0.18)
                              : surface,
                          borderRadius:
                              BorderRadius.circular(AppTheme.pillRadius),
                          border: Border.all(
                            color: selected ? AppColors.indigo : border,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (isToday) ...[
                              Container(
                                width: 6,
                                height: 6,
                                decoration: const BoxDecoration(
                                  color: AppColors.mint,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 6),
                            ],
                            Text(
                              TimetableSlot.dayNames[idx],
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: selected ? AppColors.indigo : muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 14),

              // Day Slots List
              Expanded(
                child: slotsAsync.when(
                  loading: () => const BentoListSkeleton(count: 3),
                  error: (e, _) => StateFeedbackCard(
                    icon: Icons.error_outline_rounded,
                    accent: AppColors.coral,
                    title: 'Could not load timetable',
                    subtitle: SafeErrorFormatter.format(
                      e,
                      fallback: 'Please try reopening the timetable.',
                    ),
                  ),
                  data: (allSlots) {
                    final daySlots = allSlots
                        .where((s) => s.dayOfWeek == _selectedDay)
                        .toList();
                    if (daySlots.isEmpty) {
                      return StateFeedbackCard(
                        icon: Icons.event_available_rounded,
                        accent: AppColors.indigo,
                        title:
                            'No classes on ${TimetableSlot.dayNames[_selectedDay - 1]}',
                        subtitle:
                            'Add a lecture slot so Class Snap auto-selects your subject folder when you snap slides in class.',
                        actionLabel: '+ Add Lecture Slot',
                        onAction: () => _showAddSlotSheet(subjects),
                      );
                    }

                    return ListView.separated(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
                      itemCount: daySlots.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (context, idx) {
                        final slot = daySlots[idx];
                        final subj = subjects.cast<Subject?>().firstWhere(
                              (s) => s?.id == slot.subjectId,
                              orElse: () => null,
                            );
                        final accent = subj != null
                            ? AppColors.fromHex(subj.colorHex)
                            : AppColors.indigo;
                        final isLive = slot.matchesDateTime(DateTime.now());

                        return BentoGlowCard(
                          accent: accent,
                          highlighted: isLive,
                          padding: const EdgeInsets.all(14),
                          child: Row(
                            children: [
                              Container(
                                width: 10,
                                height: 38,
                                decoration: BoxDecoration(
                                  color: accent,
                                  borderRadius: BorderRadius.circular(
                                    AppTheme.pillRadius,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            subj?.name ??
                                                'Subject #${slot.subjectId}',
                                            overflow: TextOverflow.ellipsis,
                                            style: Theme.of(context)
                                                .textTheme
                                                .titleMedium,
                                          ),
                                        ),
                                        if (isLive) ...[
                                          const SizedBox(width: 8),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: AppColors.mint
                                                  .withValues(alpha: 0.16),
                                              borderRadius:
                                                  BorderRadius.circular(
                                                AppTheme.pillRadius,
                                              ),
                                            ),
                                            child: const Text(
                                              'NOW',
                                              style: TextStyle(
                                                color: AppColors.mint,
                                                fontSize: 10,
                                                fontWeight: FontWeight.w800,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      slot.timeRangeLabel,
                                      style: AppTypography.tabular(
                                        Theme.of(context).textTheme.bodyMedium,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (slot.id != null)
                                IconButton(
                                  tooltip: 'Remove slot',
                                  icon: const Icon(
                                    Icons.delete_outline_rounded,
                                    color: AppColors.coral,
                                    size: 20,
                                  ),
                                  onPressed: () => ref
                                      .read(timetableProvider.notifier)
                                      .deleteSlot(slot.id!),
                                ),
                            ],
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
