import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:go_router/go_router.dart';
import '../../app.dart';
import '../../core/database/models/subject.dart';
import '../../core/feedback/feedback_sheet.dart';
import '../../core/notifications/notification_service.dart';
import '../../core/permissions/permission_service.dart';
import '../../core/permissions/permissions_sheet.dart';
import '../../core/security/app_lock_service.dart';
import '../../core/security/pin_lock_dialog.dart';
import '../../core/security/safe_error_formatter.dart';
import '../../core/study/study_streak_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/theme/app_states.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/bento_surface.dart';
import '../../core/updates/app_update_service.dart';
import '../../core/updates/app_update_sheet.dart';
import '../assistant/widgets/byok_settings_sheet.dart';
import '../portability/services/zip_backup_service.dart';
import '../portability/widgets/portability_sheet.dart';
import 'providers/subjects_provider.dart';
import 'widgets/bento_subject_card.dart';
import 'widgets/subject_picker_sheet.dart';
import 'widgets/vault_support_sheet.dart';

/// Screen 1: Adaptive Arc/Craft Workspace Dashboard.
///
/// - Desktop & Tablet (`>= 780px`): Persistent Left Navigation Rail + Asymmetric
///   Hero Bento Spotlight + 2/3-Column Bento Grid.
/// - Mobile (`< 780px`): Streamlined Header + Asymmetric Hero Bento + 2-Column
///   Bento Grid + Floating Frosted Glass Dock.
class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

enum SubjectSortMode {
  recent('Recent'),
  examSoonest('Exam Soonest'),
  progress('Progress');

  const SubjectSortMode(this.label);
  final String label;
}

class _DashboardScreenState extends ConsumerState<DashboardScreen>
    with WidgetsBindingObserver {
  SubjectSortMode _sortMode = SubjectSortMode.recent;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    NotificationService.instance.openFeedbackRequested.addListener(
      _handleNotificationFeedbackTap,
    );
    unawaited(StudyStreakService.instance.loadIfNeeded());
    unawaited(ZipBackupService.loadLastBackupMetadata());
    unawaited(AppLockService.instance.loadIfNeeded());
    WidgetsBinding.instance.addPostFrameCallback((_) => _runPostFrameSetup());
  }

  @override
  void dispose() {
    NotificationService.instance.openFeedbackRequested.removeListener(
      _handleNotificationFeedbackTap,
    );
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _handleNotificationFeedbackTap() {
    if (!mounted) return;
    if (NotificationService.instance.openFeedbackRequested.value) {
      NotificationService.instance.openFeedbackRequested.value = false;
      FeedbackSheet.show(context);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(AppUpdateService.instance.refreshInstallPermissionFlag());
      _checkUpdatesQuietly(fromResume: true);
    }
  }

  Future<void> _runPostFrameSetup() async {
    final bindingName = WidgetsBinding.instance.runtimeType.toString();
    if (bindingName.contains('Test')) return;

    final prompted =
        await PermissionService.instance.hasCompletedInitialPrompt();
    if (!prompted && mounted) {
      await PermissionsSheet.show(context, isFirstLaunchPrompt: true);
    }
    unawaited(
      NotificationService.instance.scheduleFirstInstallFeedbackReminder(),
    );
    if (mounted && NotificationService.instance.openFeedbackRequested.value) {
      NotificationService.instance.openFeedbackRequested.value = false;
      await FeedbackSheet.show(context);
    }
    if (mounted) {
      await _checkUpdatesQuietly();
    }
  }

  Future<void> _checkUpdatesQuietly({bool fromResume = false}) async {
    final bindingName = WidgetsBinding.instance.runtimeType.toString();
    if (bindingName.contains('Test')) return;
    final res = await AppUpdateService.instance.checkOncePerSession(
      forceOnResume: fromResume,
    );
    if (!mounted || res == null || !res.hasUpdate || res.release == null) {
      return;
    }
    unawaited(
      NotificationService.instance.showUpdateAvailableNotification(
        res.release!,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final subjectsAsync = ref.watch(subjectsProvider);
    final selectedId = ref.watch(selectedSubjectIdProvider);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final reduced = AppMotion.reduceMotion(context);
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final surfaceElev =
        isDark ? AppColors.darkSurfaceElevated : AppColors.lightSurface;
    final iconColor =
        isDark ? AppColors.darkTextPrimary : AppColors.lightTextPrimary;

    final subjectsList = subjectsAsync.valueOrNull ?? [];
    final Subject? activeSubject = subjectsList.isEmpty
        ? null
        : subjectsList.firstWhere(
            (s) => s.id == selectedId,
            orElse: () => subjectsList.first,
          );
    final activeAccent = activeSubject != null
        ? AppColors.fromHex(activeSubject.colorHex)
        : AppColors.indigo;

    final totalSlides =
        subjectsList.fold<int>(0, (sum, s) => sum + s.slideCount);
    final totalMastered =
        subjectsList.fold<int>(0, (sum, s) => sum + s.masteredCount);
    final overallProgress =
        totalSlides == 0 ? 0.0 : totalMastered / totalSlides;
    final overallPercent = (overallProgress * 100).round();

    Future<void> launchCamera() async {
      final subjects = ref.read(subjectsProvider).valueOrNull ?? [];
      if (subjects.isEmpty) {
        final created = await SubjectPickerSheet.show(context);
        if (created != null && context.mounted) {
          context.push('/camera', extra: created.id);
        }
        return;
      }
      if (context.mounted) context.push('/camera');
    }

    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, outerConstraints) {
            final isDesktopShell = outerConstraints.maxWidth >= 780;

            final mainWorkspace = Stack(
              children: [
                // Eye-relaxing Dual-Orb Ambient Mesh
                Positioned(
                  top: -120,
                  right: -80,
                  child: IgnorePointer(
                    child: AnimatedContainer(
                      duration: reduced
                          ? Duration.zero
                          : const Duration(milliseconds: 450),
                      width: 320,
                      height: 320,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(
                          colors: [
                            activeAccent.withValues(
                              alpha: isDark ? 0.13 : 0.07,
                            ),
                            Colors.transparent,
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  bottom: 60,
                  left: -100,
                  child: IgnorePointer(
                    child: Container(
                      width: 260,
                      height: 260,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(
                          colors: [
                            AppColors.cyan.withValues(
                              alpha: isDark ? 0.08 : 0.05,
                            ),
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
                    constraints: const BoxConstraints(maxWidth: 1080),
                    child: LayoutBuilder(
                      builder: (context, workspaceConstraints) {
                        final columns =
                            workspaceConstraints.maxWidth >= 660 ? 3 : 2;
                        final wideHero = workspaceConstraints.maxWidth >= 560;

                        return CustomScrollView(
                          physics: const BouncingScrollPhysics(
                            parent: AlwaysScrollableScrollPhysics(),
                          ),
                          slivers: [
                            // Top Bar (Compact on Desktop since Rail shows Brand, Full on Mobile)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(20, 18, 20, 14),
                                child: isDesktopShell
                                    ? _DesktopWorkspaceHeader(
                                        subjectCount: subjectsList.length,
                                        onNewSubject: () =>
                                            SubjectPickerSheet.show(
                                          context,
                                          activeSubjectId: selectedId,
                                        ),
                                        onOpenPortability: () async {
                                          final ok =
                                              await ensurePinVerifiedIfEnabled(
                                            context,
                                            reason:
                                                'Verify PIN to access Backup & Restore',
                                          );
                                          if (!ok || !context.mounted) return;
                                          PortabilitySheet.show(
                                            context,
                                            initialSubjectId: activeSubject?.id,
                                          );
                                        },
                                      )
                                    : _MobileHeader(
                                        isDark: isDark,
                                        iconColor: iconColor,
                                        activeSubject: activeSubject,
                                        onToggleTheme: () {
                                          HapticFeedback.selectionClick();
                                          ref
                                              .read(themeModeProvider.notifier)
                                              .state = isDark
                                                  ? ThemeMode.light
                                                  : ThemeMode.dark;
                                        },
                                        onOpenAssistant: () {
                                          HapticFeedback.selectionClick();
                                          if (activeSubject?.id != null) {
                                            context.push(
                                              '/assistant/${activeSubject!.id}',
                                            );
                                          }
                                        },
                                        onOpenSearch: () {
                                          HapticFeedback.selectionClick();
                                          context.push('/search');
                                        },
                                        onOpenTimetable: () {
                                          HapticFeedback.selectionClick();
                                          context.push('/timetable');
                                        },
                                        onOpenByok: () async {
                                          HapticFeedback.selectionClick();
                                          final ok =
                                              await ensurePinVerifiedIfEnabled(
                                            context,
                                            reason:
                                                'Verify PIN to open BYOK AI Settings',
                                          );
                                          if (!ok || !context.mounted) return;
                                          ByokSettingsSheet.show(context);
                                        },
                                      ),
                              ),
                            ),

                            // Reactive Live In-App Update Banner (if newer GitHub release found)
                            SliverToBoxAdapter(
                              child: ValueListenableBuilder<UpdateCheckResult?>(
                                valueListenable:
                                    AppUpdateService.instance.latestResult,
                                builder: (context, updateRes, _) {
                                  if (updateRes == null ||
                                      !updateRes.hasUpdate ||
                                      updateRes.release == null) {
                                    return const SizedBox.shrink();
                                  }
                                  final rel = updateRes.release!;
                                  final bannerColor = rel.requiredUpdate
                                      ? AppColors.coral
                                      : AppColors.amber;
                                  return Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      20,
                                      0,
                                      20,
                                      14,
                                    ),
                                    child: SpringTactile(
                                      onTap: () => AppUpdateSheet.show(
                                        context,
                                        initialResult: updateRes,
                                      ),
                                      focusBorderRadius:
                                          AppTheme.innerTileRadius,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 10,
                                        ),
                                        decoration: BoxDecoration(
                                          color: bannerColor.withValues(
                                            alpha: 0.14,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            AppTheme.innerTileRadius,
                                          ),
                                          border: Border.all(
                                            color: bannerColor.withValues(
                                              alpha: 0.45,
                                            ),
                                          ),
                                        ),
                                        child: Row(
                                          children: [
                                            Icon(
                                              Icons.system_update_rounded,
                                              color: bannerColor,
                                              size: 18,
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: Text(
                                                'Class Snap ${rel.tagName} available · Tap to update',
                                                overflow:
                                                    TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  color: isDark
                                                      ? AppColors
                                                          .darkTextPrimary
                                                      : AppColors
                                                          .lightTextPrimary,
                                                  fontWeight: FontWeight.w600,
                                                  fontSize: 12.5,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              'Update',
                                              style: TextStyle(
                                                color: bannerColor,
                                                fontWeight: FontWeight.w700,
                                                fontSize: 12,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),

                            // Asymmetric Hero Bento Spotlight + Vault Stats
                            if (activeSubject != null)
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(20, 0, 20, 22),
                                  child: wideHero
                                      ? IntrinsicHeight(
                                          child: Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.stretch,
                                            children: [
                                              Expanded(
                                                flex: 7,
                                                child: _ActiveSpotlightCard(
                                                  subject: activeSubject,
                                                  accent: activeAccent,
                                                  onOpenFolder: () =>
                                                      context.push(
                                                    '/folder/${activeSubject.id}',
                                                  ),
                                                  onRevise: () => context.push(
                                                    '/revision/${activeSubject.id}',
                                                  ),
                                                  onAskNotes: () => context.push(
                                                    '/assistant/${activeSubject.id}',
                                                  ),
                                                  onSnapPhoto: launchCamera,
                                                ),
                                              ),
                                              const SizedBox(width: 14),
                                              Expanded(
                                                flex: 4,
                                                child: _VaultSummaryBentoCard(
                                                  subjectCount:
                                                      subjectsList.length,
                                                  totalSlides: totalSlides,
                                                  overallProgress:
                                                      overallProgress,
                                                  overallPercent:
                                                      overallPercent,
                                                  accent: AppColors.cyan,
                                                ),
                                              ),
                                            ],
                                          ),
                                        )
                                      : Column(
                                          children: [
                                            _ActiveSpotlightCard(
                                              subject: activeSubject,
                                              accent: activeAccent,
                                              onOpenFolder: () => context.push(
                                                '/folder/${activeSubject.id}',
                                              ),
                                              onRevise: () => context.push(
                                                '/revision/${activeSubject.id}',
                                              ),
                                              onAskNotes: () => context.push(
                                                '/assistant/${activeSubject.id}',
                                              ),
                                              onSnapPhoto: launchCamera,
                                            ),
                                            const SizedBox(height: 12),
                                            _CompactVaultStrip(
                                              subjectCount: subjectsList.length,
                                              totalSlides: totalSlides,
                                              overallPercent: overallPercent,
                                              onOpenTimetable: () =>
                                                  context.push('/timetable'),
                                              onOpenPortability: () async {
                                                final ok =
                                                    await ensurePinVerifiedIfEnabled(
                                                  context,
                                                  reason:
                                                      'Verify PIN to access Backup & Restore',
                                                );
                                                if (!ok || !context.mounted) {
                                                  return;
                                                }
                                                PortabilitySheet.show(
                                                  context,
                                                  initialSubjectId:
                                                      activeSubject.id,
                                                );
                                              },
                                              onOpenVaultSupport: () =>
                                                  VaultSupportSheet.show(
                                                context,
                                                activeSubjectId:
                                                    activeSubject.id,
                                                onOpenPortability: () =>
                                                    PortabilitySheet.show(
                                                  context,
                                                  initialSubjectId:
                                                      activeSubject.id,
                                                ),
                                                onOpenUpdates: () =>
                                                    AppUpdateSheet.show(
                                                  context,
                                                ),
                                                onOpenPermissions: () =>
                                                    PermissionsSheet.show(
                                                  context,
                                                ),
                                                onOpenByok: () =>
                                                    ByokSettingsSheet.show(
                                                  context,
                                                ),
                                                onOpenFeedback: () =>
                                                    FeedbackSheet.show(context),
                                              ),
                                            ),
                                          ],
                                        ),
                                ),
                              ),

                            // Section Title Row + Subject Sort Chips
                            if (subjectsList.isNotEmpty)
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(20, 0, 20, 12),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          Flexible(
                                            child: Text(
                                              'Your Subjects',
                                              overflow: TextOverflow.ellipsis,
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .titleMedium,
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Flexible(
                                            child: Text(
                                              'Tap to open · Hold to edit',
                                              overflow: TextOverflow.ellipsis,
                                              textAlign: TextAlign.end,
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .bodySmall,
                                            ),
                                          ),
                                        ],
                                      ),
                                      if (subjectsList.length > 1) ...[
                                        const SizedBox(height: 8),
                                        SingleChildScrollView(
                                          scrollDirection: Axis.horizontal,
                                          child: Row(
                                            children: [
                                              for (final mode
                                                  in SubjectSortMode.values)
                                                Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                    right: 6,
                                                  ),
                                                  child: ChoiceChip(
                                                    label: Text(
                                                      mode.label,
                                                      style: const TextStyle(
                                                        fontSize: 11.5,
                                                      ),
                                                    ),
                                                    selected: _sortMode == mode,
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                    onSelected: (_) {
                                                      HapticFeedback
                                                          .selectionClick();
                                                      setState(
                                                        () => _sortMode = mode,
                                                      );
                                                    },
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),

                            // Subject Bento Grid with Skeleton / Empty / Error states
                            subjectsAsync.when(
                              loading: () => SliverPadding(
                                padding:
                                    const EdgeInsets.fromLTRB(20, 0, 20, 40),
                                sliver: SliverToBoxAdapter(
                                  child: BentoSkeletonGrid(
                                    count: columns * 2,
                                    columns: columns,
                                  ),
                                ),
                              ),
                              error: (e, _) => SliverFillRemaining(
                                hasScrollBody: false,
                                child: StateFeedbackCard(
                                  icon: Icons.error_outline_rounded,
                                  accent: AppColors.coral,
                                  title: 'Could not load vault',
                                  subtitle: SafeErrorFormatter.format(
                                    e,
                                    fallback: 'Unable to load your vault. Please retry.',
                                  ),
                                  actionLabel: 'Retry',
                                  onAction: () => ref
                                      .read(subjectsProvider.notifier)
                                      .refresh(),
                                ),
                              ),
                              data: (subjects) {
                                if (subjects.isEmpty) {
                                  return SliverFillRemaining(
                                    hasScrollBody: false,
                                    child: Column(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      children: [
                                        StateFeedbackCard(
                                          icon: Icons.camera_enhance_rounded,
                                          accent: AppColors.indigo,
                                          title: 'Your lecture vault is empty',
                                          subtitle:
                                              'Create a subject folder and snap slides straight into private offline storage—zero gallery clutter.',
                                          actionLabel: '+ Create First Subject',
                                          onAction: () =>
                                              SubjectPickerSheet.show(context),
                                        ),
                                        Wrap(
                                          alignment: WrapAlignment.center,
                                          spacing: 8,
                                          runSpacing: 4,
                                          children: [
                                            TextButton.icon(
                                              onPressed: () async {
                                                final ok =
                                                    await ensurePinVerifiedIfEnabled(
                                                  context,
                                                  reason:
                                                      'Verify PIN to restore a backup',
                                                );
                                                if (!ok || !context.mounted) {
                                                  return;
                                                }
                                                PortabilitySheet.show(context);
                                              },
                                              icon: const Icon(
                                                Icons.unarchive_rounded,
                                                size: 17,
                                              ),
                                              label: const Text(
                                                'Restore Backup (.zip)',
                                              ),
                                            ),
                                            TextButton.icon(
                                              onPressed: () =>
                                                  PermissionsSheet.show(
                                                context,
                                              ),
                                              icon: const Icon(
                                                Icons.verified_user_rounded,
                                                size: 17,
                                              ),
                                              label: const Text(
                                                'Permissions',
                                              ),
                                            ),
                                            TextButton.icon(
                                              onPressed: () =>
                                                  AppUpdateSheet.show(
                                                context,
                                              ),
                                              icon: const Icon(
                                                Icons.system_update_rounded,
                                                size: 17,
                                              ),
                                              label: const Text(
                                                'Updates',
                                              ),
                                            ),
                                            TextButton.icon(
                                              onPressed: () =>
                                                  FeedbackSheet.show(
                                                context,
                                              ),
                                              icon: const Icon(
                                                Icons.star_outline_rounded,
                                                size: 17,
                                              ),
                                              label: const Text(
                                                'Feedback',
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  );
                                }

                                final sortedSubjects = List<Subject>.from(subjects);
                                switch (_sortMode) {
                                  case SubjectSortMode.recent:
                                    sortedSubjects.sort(
                                      (a, b) =>
                                          b.createdAt.compareTo(a.createdAt),
                                    );
                                  case SubjectSortMode.examSoonest:
                                    sortedSubjects.sort((a, b) {
                                      final ad = a.daysUntilExam();
                                      final bd = b.daysUntilExam();
                                      if (ad == null && bd == null) {
                                        return b.createdAt
                                            .compareTo(a.createdAt);
                                      }
                                      if (ad == null) return 1;
                                      if (bd == null) return -1;
                                      final aPast = ad < 0;
                                      final bPast = bd < 0;
                                      if (aPast != bPast) return aPast ? 1 : -1;
                                      return ad.compareTo(bd);
                                    });
                                  case SubjectSortMode.progress:
                                    sortedSubjects.sort(
                                      (a, b) => a.revisionProgress
                                          .compareTo(b.revisionProgress),
                                    );
                                }

                                return SliverPadding(
                                  padding: EdgeInsets.fromLTRB(
                                    20,
                                    0,
                                    20,
                                    isDesktopShell ? 36 : 112,
                                  ),
                                  sliver: SliverMasonryGrid.count(
                                    crossAxisCount: columns,
                                    mainAxisSpacing: 14,
                                    crossAxisSpacing: 14,
                                    childCount: sortedSubjects.length,
                                    itemBuilder: (context, index) {
                                      final subject = sortedSubjects[index];
                                      return BentoSubjectCard(
                                        subject: subject,
                                        index: index,
                                        isSelected: subject.id == selectedId,
                                        onTap: () {
                                          ref
                                              .read(
                                                selectedSubjectIdProvider
                                                    .notifier,
                                              )
                                              .state = subject.id;
                                          context.push(
                                            '/folder/${subject.id}',
                                          );
                                        },
                                        onLongPress: () => _showSubjectActions(
                                          context,
                                          ref,
                                          subject,
                                        ),
                                      );
                                    },
                                  ),
                                );
                              },
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),

                // Mobile Floating Frosted Glass Pill Dock
                if (!isDesktopShell)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 18,
                    child: Center(
                      child: FrostedGlassPill(
                        padding: const EdgeInsets.all(6),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SpringTactile(
                              onTap: launchCamera,
                              focusBorderRadius: AppTheme.pillRadius,
                              semanticLabel: 'Snap lecture slide photo',
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                  vertical: 12,
                                ),
                                decoration: BoxDecoration(
                                  gradient: const LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: [
                                      AppColors.indigo,
                                      Color(0xFF4F46E5),
                                    ],
                                  ),
                                  borderRadius: BorderRadius.circular(
                                    AppTheme.pillRadius,
                                  ),
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.18),
                                    width: 1,
                                  ),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.camera_alt_rounded,
                                      color: Colors.white,
                                      size: 19,
                                    ),
                                    SizedBox(width: 9),
                                    Text(
                                      'Snap Slide',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 14.5,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            if (activeSubject != null &&
                                activeSubject.id != null) ...[
                              SpringTactile(
                                onTap: () => context.push(
                                  '/assistant/${activeSubject.id}',
                                ),
                                focusBorderRadius: 999,
                                semanticLabel:
                                    'Ask ${activeSubject.name} Notes',
                                child: Tooltip(
                                  message: 'Ask ${activeSubject.name} Notes',
                                  child: Container(
                                    width: 44,
                                    height: 44,
                                    decoration: BoxDecoration(
                                      color: AppColors.cyan
                                          .withValues(alpha: 0.16),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: AppColors.cyan
                                            .withValues(alpha: 0.35),
                                      ),
                                    ),
                                    child: const Icon(
                                      Icons.auto_awesome_rounded,
                                      color: AppColors.cyan,
                                      size: 20,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                            ],
                            SpringTactile(
                              onTap: () => SubjectPickerSheet.show(
                                context,
                                activeSubjectId: selectedId,
                              ),
                              focusBorderRadius: 999,
                              semanticLabel: 'New or Switch Subject',
                              child: Tooltip(
                                message: 'New or Switch Subject',
                                child: Container(
                                  width: 44,
                                  height: 44,
                                  decoration: BoxDecoration(
                                    color: surfaceElev,
                                    shape: BoxShape.circle,
                                    border: Border.all(color: border),
                                  ),
                                  child: Icon(
                                    Icons.add_rounded,
                                    color: iconColor,
                                    size: 22,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            );

            if (!isDesktopShell) return mainWorkspace;

            return Row(
              children: [
                _DesktopNavigationRail(
                  subjects: subjectsList,
                  activeSubject: activeSubject,
                  isDark: isDark,
                  onSnapSlide: launchCamera,
                  onSelectSubject: (subject) {
                    ref.read(selectedSubjectIdProvider.notifier).state =
                        subject.id;
                  },
                  onOpenFolder: (subject) {
                    ref.read(selectedSubjectIdProvider.notifier).state =
                        subject.id;
                    context.push('/folder/${subject.id}');
                  },
                  onOpenAssistant: () {
                    if (activeSubject?.id != null) {
                      context.push('/assistant/${activeSubject!.id}');
                    }
                  },
                  onOpenSearch: () => context.push('/search'),
                  onOpenTimetable: () => context.push('/timetable'),
                  onOpenRevision: () {
                    if (activeSubject?.id != null) {
                      context.push('/revision/${activeSubject!.id}');
                    }
                  },
                  onNewSubject: () => SubjectPickerSheet.show(
                    context,
                    activeSubjectId: selectedId,
                  ),
                  onOpenByok: () async {
                    final ok = await ensurePinVerifiedIfEnabled(
                      context,
                      reason: 'Verify PIN to open BYOK AI Settings',
                    );
                    if (!ok || !context.mounted) return;
                    ByokSettingsSheet.show(context);
                  },
                  onOpenPortability: () async {
                    final ok = await ensurePinVerifiedIfEnabled(
                      context,
                      reason: 'Verify PIN to access Backup & Restore',
                    );
                    if (!ok || !context.mounted) return;
                    PortabilitySheet.show(
                      context,
                      initialSubjectId: activeSubject?.id,
                    );
                  },
                  onOpenPermissions: () => PermissionsSheet.show(context),
                  onOpenUpdates: () => AppUpdateSheet.show(context),
                  onOpenFeedback: () => FeedbackSheet.show(context),
                  onToggleTheme: () {
                    HapticFeedback.selectionClick();
                    ref.read(themeModeProvider.notifier).state =
                        isDark ? ThemeMode.light : ThemeMode.dark;
                  },
                ),
                Expanded(child: mainWorkspace),
              ],
            );
          },
        ),
      ),
    );
  }

  void _showSubjectActions(
    BuildContext context,
    WidgetRef ref,
    Subject subject,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;

    HapticFeedback.mediumImpact();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: bg,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetRadius),
        ),
        side: BorderSide(color: border),
      ),
      builder: (sheetCtx) {
        final examLabel = subject.examCountdownLabel();
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: const Icon(Icons.edit_rounded),
                  title: const Text('Rename Subject'),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    _showRenameDialog(context, ref, subject);
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.event_available_rounded),
                  title: Text(
                    subject.examDateMs == null
                        ? 'Set Exam Date'
                        : 'Edit Exam Date',
                  ),
                  subtitle: examLabel != null ? Text(examLabel) : null,
                  trailing: subject.examDateMs != null
                      ? IconButton(
                          tooltip: 'Clear exam date',
                          icon: const Icon(
                            Icons.close_rounded,
                            size: 18,
                            color: AppColors.coral,
                          ),
                          onPressed: () async {
                            Navigator.pop(sheetCtx);
                            await ref
                                .read(subjectsProvider.notifier)
                                .updateExamDate(subject, null);
                          },
                        )
                      : null,
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    _pickExamDate(context, ref, subject);
                  },
                ),
                ListTile(
                  leading: const Icon(
                    Icons.delete_outline_rounded,
                    color: AppColors.coral,
                  ),
                  title: const Text(
                    'Delete Subject & Slides',
                    style: TextStyle(color: AppColors.coral),
                  ),
                  onTap: () async {
                    Navigator.pop(sheetCtx);
                    if (subject.id != null) {
                      await ref
                          .read(subjectsProvider.notifier)
                          .deleteSubject(subject.id!);
                    }
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _pickExamDate(
    BuildContext context,
    WidgetRef ref,
    Subject subject,
  ) async {
    final now = DateTime.now();
    final initial = subject.examDateMs != null
        ? DateTime.fromMillisecondsSinceEpoch(subject.examDateMs!)
        : now.add(const Duration(days: 14));
    final first = DateTime(now.year, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isBefore(first) ? first : initial,
      firstDate: first,
      lastDate: now.add(const Duration(days: 730)),
      helpText: '${subject.name} Exam Date',
    );
    if (picked == null) return;
    await ref
        .read(subjectsProvider.notifier)
        .updateExamDate(subject, picked.millisecondsSinceEpoch);
  }

  void _showRenameDialog(
    BuildContext context,
    WidgetRef ref,
    Subject subject,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final controller = TextEditingController(text: subject.name);

    showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: bg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.cardRadius),
          side: BorderSide(color: border),
        ),
        title: const Text('Rename Subject'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Subject name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              ref
                  .read(subjectsProvider.notifier)
                  .renameSubject(subject, controller.text);
              Navigator.pop(dialogCtx);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}

class _DesktopNavigationRail extends StatelessWidget {
  const _DesktopNavigationRail({
    required this.subjects,
    required this.activeSubject,
    required this.isDark,
    required this.onSnapSlide,
    required this.onSelectSubject,
    required this.onOpenFolder,
    required this.onOpenAssistant,
    required this.onOpenSearch,
    required this.onOpenTimetable,
    required this.onOpenRevision,
    required this.onNewSubject,
    required this.onOpenByok,
    required this.onOpenPortability,
    required this.onOpenPermissions,
    required this.onOpenUpdates,
    required this.onOpenFeedback,
    required this.onToggleTheme,
  });

  final List<Subject> subjects;
  final Subject? activeSubject;
  final bool isDark;
  final VoidCallback onSnapSlide;
  final ValueChanged<Subject> onSelectSubject;
  final ValueChanged<Subject> onOpenFolder;
  final VoidCallback onOpenAssistant;
  final VoidCallback onOpenSearch;
  final VoidCallback onOpenTimetable;
  final VoidCallback onOpenRevision;
  final VoidCallback onNewSubject;
  final VoidCallback onOpenByok;
  final VoidCallback onOpenPortability;
  final VoidCallback onOpenPermissions;
  final VoidCallback onOpenUpdates;
  final VoidCallback onOpenFeedback;
  final VoidCallback onToggleTheme;

  @override
  Widget build(BuildContext context) {
    final surface = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final primary =
        isDark ? AppColors.darkTextPrimary : AppColors.lightTextPrimary;

    return Container(
      width: 268,
      decoration: BoxDecoration(
        color: surface,
        border: Border(right: BorderSide(color: border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Brand Block
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 20, 18, 14),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [AppColors.indigo, AppColors.cyan],
                    ),
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: const Icon(
                    Icons.auto_stories_rounded,
                    color: Colors.white,
                    size: 19,
                  ),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Text(
                    'Class Snap',
                    style: Theme.of(context)
                        .textTheme
                        .titleLarge
                        ?.copyWith(color: primary),
                  ),
                ),
              ],
            ),
          ),

          // Primary Capture CTA
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: SpringTactile(
              onTap: onSnapSlide,
              hoverLift: -1.5,
              focusBorderRadius: AppTheme.pillRadius,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 12),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [AppColors.indigo, Color(0xFF4F46E5)],
                  ),
                  borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                  boxShadow: [
                    BoxShadow(
                      color: AppColors.indigo.withValues(alpha: 0.25),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.camera_alt_rounded,
                      color: Colors.white,
                      size: 18,
                    ),
                    SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        'Snap Slide',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 13.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          const SizedBox(height: 12),

          // Scrollable Workspace Actions & Subject Navigator (prevents short-viewport overflow)
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              children: [
                _RailActionTile(
                  icon: Icons.auto_awesome_rounded,
                  label: 'Ask Active Notes',
                  accent: AppColors.cyan,
                  onTap: onOpenAssistant,
                ),
                const SizedBox(height: 3),
                _RailActionTile(
                  icon: Icons.search_rounded,
                  label: 'FTS5 Vault Search',
                  accent: AppColors.indigo,
                  onTap: onOpenSearch,
                ),
                const SizedBox(height: 3),
                _RailActionTile(
                  icon: Icons.psychology_rounded,
                  label: 'Exam Revision Mode',
                  accent: AppColors.mint,
                  onTap: onOpenRevision,
                ),
                const SizedBox(height: 3),
                _RailActionTile(
                  icon: Icons.calendar_today_rounded,
                  label: 'Weekly Timetable',
                  accent: AppColors.amber,
                  onTap: onOpenTimetable,
                ),
                const SizedBox(height: 3),
                _RailActionTile(
                  icon: Icons.key_rounded,
                  label: 'AI & Privacy (BYOK)',
                  accent: AppColors.indigo,
                  onTap: onOpenByok,
                ),
                const SizedBox(height: 3),
                _RailActionTile(
                  icon: Icons.inventory_2_rounded,
                  label: 'Backup & PDF Export',
                  accent: AppColors.mint,
                  onTap: onOpenPortability,
                ),
                const SizedBox(height: 3),
                _RailActionTile(
                  icon: Icons.verified_user_rounded,
                  label: 'Device Permissions',
                  accent: AppColors.amber,
                  onTap: onOpenPermissions,
                ),
                const SizedBox(height: 3),
                _RailActionTile(
                  icon: Icons.system_update_rounded,
                  label: 'App Updates · v${AppUpdateService.currentVersion}',
                  accent: AppColors.cyan,
                  onTap: onOpenUpdates,
                ),
                const SizedBox(height: 3),
                _RailActionTile(
                  icon: Icons.star_outline_rounded,
                  label: 'Feedback & Star Repo',
                  accent: AppColors.amber,
                  onTap: onOpenFeedback,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 16, 4, 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'SUBJECT FOLDERS',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              letterSpacing: 0.9,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                      SpringTactile(
                        onTap: onNewSubject,
                        focusBorderRadius: 8,
                        child: const Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(
                            Icons.add_rounded,
                            size: 18,
                            color: AppColors.indigo,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                for (final s in subjects)
                  _RailSubjectRow(
                    subject: s,
                    accent: AppColors.fromHex(s.colorHex),
                    active: s.id == activeSubject?.id,
                    onTap: () => onSelectSubject(s),
                    onOpen: () => onOpenFolder(s),
                  ),
              ],
            ),
          ),

          // Bottom Theme Switcher Footer
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: border)),
            ),
            child: SpringTactile(
              onTap: onToggleTheme,
              focusBorderRadius: AppTheme.innerTileRadius,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: isDark
                      ? AppColors.darkSurfaceElevated
                      : AppColors.lightCanvas,
                  borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
                  border: Border.all(color: border),
                ),
                child: Row(
                  children: [
                    Icon(
                      isDark
                          ? Icons.light_mode_rounded
                          : Icons.dark_mode_rounded,
                      size: 18,
                      color: AppColors.amber,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        isDark ? 'Switch to Light' : 'Switch to Dark',
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RailActionTile extends StatefulWidget {
  const _RailActionTile({
    required this.icon,
    required this.label,
    required this.accent,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color accent;
  final VoidCallback onTap;

  @override
  State<_RailActionTile> createState() => _RailActionTileState();
}

class _RailActionTileState extends State<_RailActionTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hoverFill =
        isDark ? AppColors.darkSurfaceElevated : AppColors.lightCanvas;

    return SpringTactile(
      onTap: widget.onTap,
      focusBorderRadius: AppTheme.innerTileRadius,
      onHoverChanged: (h) => setState(() => _hovered = h),
      child: AnimatedContainer(
        duration: AppMotion.hoverTransition,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          color: _hovered ? hoverFill : Colors.transparent,
          borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
        ),
        child: Row(
          children: [
            Icon(widget.icon, size: 18, color: widget.accent),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                widget.label,
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RailSubjectRow extends StatefulWidget {
  const _RailSubjectRow({
    required this.subject,
    required this.accent,
    required this.active,
    required this.onTap,
    required this.onOpen,
  });

  final Subject subject;
  final Color accent;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback onOpen;

  @override
  State<_RailSubjectRow> createState() => _RailSubjectRowState();
}

class _RailSubjectRowState extends State<_RailSubjectRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final muted = isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted;
    final hoverFill =
        isDark ? AppColors.darkSurfaceElevated : AppColors.lightCanvas;

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: SpringTactile(
        onTap: widget.onTap,
        focusBorderRadius: 12,
        onHoverChanged: (h) => setState(() => _hovered = h),
        child: AnimatedContainer(
          duration: AppMotion.hoverTransition,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: BoxDecoration(
            color: widget.active
                ? widget.accent.withValues(alpha: isDark ? 0.16 : 0.12)
                : (_hovered ? hoverFill : Colors.transparent),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: widget.active
                  ? widget.accent.withValues(alpha: 0.35)
                  : Colors.transparent,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: widget.accent,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  widget.subject.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        fontWeight:
                            widget.active ? FontWeight.w700 : FontWeight.w500,
                      ),
                ),
              ),
              if (_hovered || widget.active)
                Tooltip(
                  message: 'Open Folder',
                  child: GestureDetector(
                    onTap: widget.onOpen,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Icon(
                        Icons.arrow_forward_ios_rounded,
                        size: 13,
                        color: widget.active ? widget.accent : muted,
                      ),
                    ),
                  ),
                )
              else
                Text(
                  '${widget.subject.slideCount}',
                  style: AppTypography.tabular(
                    Theme.of(context).textTheme.bodySmall,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DesktopWorkspaceHeader extends StatelessWidget {
  const _DesktopWorkspaceHeader({
    required this.subjectCount,
    required this.onNewSubject,
    required this.onOpenPortability,
  });

  final int subjectCount;
  final VoidCallback onNewSubject;
  final VoidCallback onOpenPortability;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Study Vault',
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 2),
              Text(
                '$subjectCount organized subject folders · Select a folder to view slides or ask questions',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
          ),
        ),
        SpringTactile(
          onTap: onOpenPortability,
          focusBorderRadius: AppTheme.pillRadius,
          semanticLabel: 'Backup Vault & Export PDF',
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
            decoration: BoxDecoration(
              color: AppColors.mint.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(AppTheme.pillRadius),
              border: Border.all(
                color: AppColors.mint.withValues(alpha: 0.35),
              ),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.archive_rounded, size: 16, color: AppColors.mint),
                SizedBox(width: 6),
                Text(
                  'Backup / PDF',
                  style: TextStyle(
                    color: AppColors.mint,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 10),
        SpringTactile(
          onTap: onNewSubject,
          focusBorderRadius: AppTheme.pillRadius,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: BoxDecoration(
              color: AppColors.indigo.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(AppTheme.pillRadius),
              border: Border.all(
                color: AppColors.indigo.withValues(alpha: 0.35),
              ),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.add_rounded, size: 17, color: AppColors.indigo),
                SizedBox(width: 6),
                Text(
                  'New Subject',
                  style: TextStyle(
                    color: AppColors.indigo,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _MobileHeader extends StatelessWidget {
  const _MobileHeader({
    required this.isDark,
    required this.iconColor,
    required this.activeSubject,
    required this.onToggleTheme,
    required this.onOpenAssistant,
    required this.onOpenSearch,
    required this.onOpenTimetable,
    required this.onOpenByok,
  });

  final bool isDark;
  final Color iconColor;
  final Subject? activeSubject;
  final VoidCallback onToggleTheme;
  final VoidCallback onOpenAssistant;
  final VoidCallback onOpenSearch;
  final VoidCallback onOpenTimetable;
  final VoidCallback onOpenByok;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 410;
    final btnSize = compact ? 36.0 : 42.0;
    final gap = compact ? 6.0 : 8.0;

    return Row(
      children: [
        Container(
          width: compact ? 34 : 38,
          height: compact ? 34 : 38,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [AppColors.indigo, AppColors.cyan],
            ),
            borderRadius: BorderRadius.circular(11),
          ),
          child: const Icon(
            Icons.auto_stories_rounded,
            color: Colors.white,
            size: 19,
          ),
        ),
        SizedBox(width: compact ? 9 : 12),
        Expanded(
          child: Text(
            'Class Snap',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.displayMedium?.copyWith(
                  color: iconColor,
                  fontSize: compact ? 19 : 22,
                ),
          ),
        ),
        _HeaderIconButton(
          icon: Icons.search_rounded,
          tooltip: 'Instant Search',
          size: btnSize,
          onTap: onOpenSearch,
        ),
        SizedBox(width: gap),
        _HeaderIconButton(
          icon: Icons.calendar_today_rounded,
          tooltip: 'Weekly Timetable Auto-Matcher',
          size: btnSize,
          onTap: onOpenTimetable,
        ),
        SizedBox(width: gap),
        _HeaderIconButton(
          icon: isDark ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
          tooltip: isDark ? 'Switch to Light Mode' : 'Switch to Dark Mode',
          size: btnSize,
          animatedKey: ValueKey(isDark),
          onTap: onToggleTheme,
        ),
        SizedBox(width: gap),
        _HeaderIconButton(
          icon: Icons.key_rounded,
          tooltip: 'AI & Privacy (₹0 BYOK)',
          size: btnSize,
          onTap: onOpenByok,
        ),
      ],
    );
  }
}

class _ActiveSpotlightCard extends StatelessWidget {
  const _ActiveSpotlightCard({
    required this.subject,
    required this.accent,
    required this.onOpenFolder,
    required this.onRevise,
    required this.onAskNotes,
    required this.onSnapPhoto,
  });

  final Subject subject;
  final Color accent;
  final VoidCallback onOpenFolder;
  final VoidCallback onRevise;
  final VoidCallback onAskNotes;
  final VoidCallback onSnapPhoto;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final reduced = AppMotion.reduceMotion(context);
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;

    return BentoGlowCard(
      accent: accent,
      glowIntensity: isDark ? 0.16 : 0.09,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppColors.mint.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                    border: Border.all(
                      color: AppColors.mint.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: const BoxDecoration(
                          color: AppColors.mint,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      const Flexible(
                        child: Text(
                          'ACTIVE STUDY FOCUS',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppColors.mint,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.6,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${subject.revisionPercent}% mastered',
                style: AppTypography.tabular(
                  TextStyle(
                    color: accent,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            subject.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.headlineMedium,
          ),
          const SizedBox(height: 4),
          Text(
            '${subject.masteredCount} of ${subject.slideCount} slides mastered in your study sequence',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          if (subject.examCountdownLabel() case final examLabel?) ...[
            const SizedBox(height: 8),
            Builder(
              builder: (context) {
                final days = subject.daysUntilExam();
                final color = days != null && days < 0
                    ? AppColors.darkTextMuted
                    : (days != null && days <= 3
                        ? AppColors.coral
                        : (days != null && days <= 7
                            ? AppColors.amber
                            : accent));
                return Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                    border: Border.all(color: color.withValues(alpha: 0.45)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.event_rounded, size: 12, color: color),
                      const SizedBox(width: 5),
                      Text(
                        examLabel,
                        style: AppTypography.tabular(
                          TextStyle(
                            color: color,
                            fontSize: 11.5,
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
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppTheme.pillRadius),
            child: SizedBox(
              height: 5,
              child: Stack(
                children: [
                  Container(color: border.withValues(alpha: 0.7)),
                  TweenAnimationBuilder<double>(
                    tween: Tween(
                      begin: 0,
                      end: subject.revisionProgress.clamp(0.0, 1.0),
                    ),
                    duration: reduced
                        ? Duration.zero
                        : const Duration(milliseconds: 650),
                    curve: AppMotion.easeOutCubic,
                    builder: (context, val, _) => FractionallySizedBox(
                      widthFactor: val,
                      child: Container(color: accent),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _SpotlightPillButton(
                icon: Icons.folder_open_rounded,
                label: 'Open Folder',
                accent: accent,
                filled: true,
                onTap: onOpenFolder,
              ),
              _SpotlightPillButton(
                icon: Icons.psychology_rounded,
                label: 'Revise',
                accent: AppColors.mint,
                onTap: onRevise,
              ),
              _SpotlightPillButton(
                icon: Icons.auto_awesome_rounded,
                label: 'Ask Notes',
                accent: AppColors.cyan,
                onTap: onAskNotes,
              ),
              _SpotlightPillButton(
                icon: Icons.camera_alt_rounded,
                label: 'Snap Photo',
                accent: accent,
                onTap: onSnapPhoto,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SpotlightPillButton extends StatelessWidget {
  const _SpotlightPillButton({
    required this.icon,
    required this.label,
    required this.accent,
    required this.onTap,
    this.filled = false,
  });

  final IconData icon;
  final String label;
  final Color accent;
  final VoidCallback onTap;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    return SpringTactile(
      onTap: onTap,
      hoverLift: -1.0,
      focusBorderRadius: AppTheme.pillRadius,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        decoration: BoxDecoration(
          color: filled ? accent : accent.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(AppTheme.pillRadius),
          border: Border.all(
            color: filled ? accent : accent.withValues(alpha: 0.36),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 15,
              color: filled ? Colors.white : accent,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: filled ? Colors.white : accent,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VaultSummaryBentoCard extends StatelessWidget {
  const _VaultSummaryBentoCard({
    required this.subjectCount,
    required this.totalSlides,
    required this.overallProgress,
    required this.overallPercent,
    required this.accent,
  });

  final int subjectCount;
  final int totalSlides;
  final double overallProgress;
  final int overallPercent;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final primary =
        isDark ? AppColors.darkTextPrimary : AppColors.lightTextPrimary;

    return BentoGlowCard(
      accent: accent,
      glowIntensity: isDark ? 0.11 : 0.06,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Text(
                'Vault Mastery',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const Spacer(),
              const Icon(Icons.lock_outline_rounded, size: 15, color: AppColors.mint),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              RevisionProgressRing(
                progress: overallProgress,
                percent: overallPercent,
                accent: accent,
                trackColor: border,
                textColor: primary,
                size: 56,
                strokeWidth: 4.5,
                fontSize: 13,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '$totalSlides Slides',
                      style: AppTypography.tabular(
                        Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    Text(
                      'Across $subjectCount subjects',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text(
                  '100% private on-device SQLite + FTS5',
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              const SizedBox(width: 8),
              ValueListenableBuilder<StudyStreakState>(
                valueListenable: StudyStreakService.instance.state,
                builder: (context, streak, _) {
                  final days = streak.effectiveStreak();
                  final color =
                      days > 0 ? AppColors.amber : AppColors.darkTextMuted;
                  return Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                      border: Border.all(color: color.withValues(alpha: 0.35)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.local_fire_department_rounded,
                          size: 12,
                          color: color,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '${days}d streak',
                          style: AppTypography.tabular(
                            TextStyle(
                              color: color,
                              fontSize: 11,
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
    );
  }
}

class _CompactVaultStrip extends StatelessWidget {
  const _CompactVaultStrip({
    required this.subjectCount,
    required this.totalSlides,
    required this.overallPercent,
    required this.onOpenTimetable,
    required this.onOpenPortability,
    required this.onOpenVaultSupport,
  });

  final int subjectCount;
  final int totalSlides;
  final int overallPercent;
  final VoidCallback onOpenTimetable;
  final VoidCallback onOpenPortability;
  final VoidCallback onOpenVaultSupport;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
        border: Border.all(color: border),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: [
          ValueListenableBuilder<StudyStreakState>(
            valueListenable: StudyStreakService.instance.state,
            builder: (context, streak, _) {
              final days = streak.effectiveStreak();
              return Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '$subjectCount subjects · $totalSlides slides · $overallPercent% mastered',
                    style: AppTypography.tabular(
                      Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  if (days > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.amber.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.local_fire_department_rounded,
                            size: 11,
                            color: AppColors.amber,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            '${days}d',
                            style: AppTypography.tabular(
                              const TextStyle(
                                color: AppColors.amber,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              SpringTactile(
                onTap: onOpenPortability,
                focusBorderRadius: AppTheme.pillRadius,
                semanticLabel: 'Backup Vault & Export PDF',
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: AppColors.mint.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                  ),
                  child: const Text(
                    'Backup',
                    style: TextStyle(
                      color: AppColors.mint,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              SpringTactile(
                onTap: onOpenTimetable,
                focusBorderRadius: AppTheme.pillRadius,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: AppColors.amber.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                  ),
                  child: const Text(
                    'Timetable',
                    style: TextStyle(
                      color: AppColors.amber,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              ValueListenableBuilder<UpdateCheckResult?>(
                valueListenable: AppUpdateService.instance.latestResult,
                builder: (context, updateRes, _) {
                  final hasUpdate = updateRes?.hasUpdate == true;
                  return SpringTactile(
                    onTap: onOpenVaultSupport,
                    focusBorderRadius: AppTheme.pillRadius,
                    semanticLabel: 'Open Vault and Support Hub',
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.cyan.withValues(alpha: 0.14),
                        borderRadius:
                            BorderRadius.circular(AppTheme.pillRadius),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (hasUpdate) ...[
                            Container(
                              width: 6,
                              height: 6,
                              decoration: const BoxDecoration(
                                color: AppColors.cyan,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 5),
                          ],
                          const Text(
                            'Vault & Support',
                            style: TextStyle(
                              color: AppColors.cyan,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _HeaderIconButton extends StatefulWidget {
  const _HeaderIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.animatedKey,
    this.size = 42,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final Key? animatedKey;
  final double size;

  @override
  State<_HeaderIconButton> createState() => _HeaderIconButtonState();
}

class _HeaderIconButtonState extends State<_HeaderIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final iconWidget = Icon(
      widget.icon,
      key: widget.animatedKey,
      size: 20,
    );

    return SpringTactile(
      onTap: widget.onTap,
      semanticLabel: widget.tooltip,
      focusBorderRadius: AppTheme.innerTileRadius,
      onHoverChanged: (h) => setState(() => _hovered = h),
      child: Tooltip(
        message: widget.tooltip,
        child: AnimatedContainer(
          duration: AppMotion.hoverTransition,
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            color: isDark
                ? (_hovered
                    ? AppColors.darkSurfaceElevated
                    : AppColors.darkSurface)
                : (_hovered ? AppColors.lightCanvas : AppColors.lightSurface),
            borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
            border: Border.all(
              color: isDark
                  ? (_hovered
                      ? AppColors.indigo.withValues(alpha: 0.45)
                      : AppColors.darkBorder)
                  : (_hovered
                      ? AppColors.indigo.withValues(alpha: 0.45)
                      : AppColors.lightBorder),
            ),
          ),
          child: widget.animatedKey == null
              ? iconWidget
              : AnimatedSwitcher(
                  duration: const Duration(milliseconds: 240),
                  transitionBuilder: (child, anim) => RotationTransition(
                    turns: Tween<double>(begin: 0.75, end: 1.0).animate(anim),
                    child: FadeTransition(opacity: anim, child: child),
                  ),
                  child: iconWidget,
                ),
        ),
      ),
    );
  }
}
