import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/feedback/feedback_sheet.dart';
import '../../../core/permissions/permissions_sheet.dart';
import '../../../core/security/app_lock_service.dart';
import '../../../core/security/pin_lock_dialog.dart';
import '../../../core/study/study_streak_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/updates/app_update_service.dart';
import '../../../core/updates/app_update_sheet.dart';
import '../../assistant/services/byok_ai_service.dart';
import '../../assistant/widgets/byok_settings_sheet.dart';
import '../../portability/services/zip_backup_service.dart';
import '../../portability/widgets/portability_sheet.dart';

/// Unified hub consolidating Study Streak, Last Backup status, In-App Updates,
/// Device Permissions, BYOK AI mode, and Feedback/GitHub support so the mobile
/// dashboard stays calm and uncrowded.
class VaultSupportSheet extends StatelessWidget {
  const VaultSupportSheet({
    super.key,
    this.activeSubjectId,
    this.onOpenPortability,
    this.onOpenUpdates,
    this.onOpenPermissions,
    this.onOpenByok,
    this.onOpenFeedback,
  });

  final int? activeSubjectId;
  final VoidCallback? onOpenPortability;
  final VoidCallback? onOpenUpdates;
  final VoidCallback? onOpenPermissions;
  final VoidCallback? onOpenByok;
  final VoidCallback? onOpenFeedback;

  static Future<void> show(
    BuildContext context, {
    int? activeSubjectId,
    VoidCallback? onOpenPortability,
    VoidCallback? onOpenUpdates,
    VoidCallback? onOpenPermissions,
    VoidCallback? onOpenByok,
    VoidCallback? onOpenFeedback,
  }) {
    unawaited(StudyStreakService.instance.loadIfNeeded());
    unawaited(ZipBackupService.loadLastBackupMetadata());

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final hostContext = context;

    void popAndRun(
      VoidCallback? custom,
      void Function(BuildContext) fallback, {
      bool requiresPin = false,
      String pinReason = 'Enter your Class Snap PIN to continue.',
    }) async {
      Navigator.of(hostContext).pop();
      if (requiresPin && hostContext.mounted) {
        final ok = await ensurePinVerifiedIfEnabled(
          hostContext,
          reason: pinReason,
        );
        if (!ok) return;
      }
      if (custom != null) {
        custom();
      } else if (hostContext.mounted) {
        fallback(hostContext);
      }
    }

    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: bg,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetRadius),
        ),
        side: BorderSide(color: border),
      ),
      builder: (_) => VaultSupportSheet(
        activeSubjectId: activeSubjectId,
        onOpenPortability: () => popAndRun(
          onOpenPortability,
          (ctx) => PortabilitySheet.show(
            ctx,
            initialSubjectId: activeSubjectId,
          ),
          requiresPin: true,
          pinReason: 'Enter your PIN to access Vault Backup & Restore.',
        ),
        onOpenUpdates: () => popAndRun(onOpenUpdates, AppUpdateSheet.show),
        onOpenPermissions: () =>
            popAndRun(onOpenPermissions, PermissionsSheet.show),
        onOpenByok: () => popAndRun(
          onOpenByok,
          ByokSettingsSheet.show,
          requiresPin: true,
          pinReason: 'Enter your PIN to open BYOK AI settings.',
        ),
        onOpenFeedback: () => popAndRun(onOpenFeedback, FeedbackSheet.show),
      ),
    );
  }

  static String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    }
    return '$bytes B';
  }

  static Future<ByokSettings> _loadByokSettingsSafe() async {
    try {
      if (WidgetsBinding.instance.runtimeType.toString().contains('Test')) {
        return const ByokSettings();
      }
      return await ByokAiService.instance.loadSettings();
    } catch (_) {
      return const ByokSettings();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final muted = isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted;
    final elev = isDark ? AppColors.darkSurfaceElevated : AppColors.lightCanvas;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 14),
                decoration: BoxDecoration(
                  color: border,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        'Vault & Support',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.indigo.withValues(alpha: 0.14),
                          borderRadius:
                              BorderRadius.circular(AppTheme.pillRadius),
                          border: Border.all(
                            color: AppColors.indigo.withValues(alpha: 0.4),
                          ),
                        ),
                        child: Text(
                          'v${AppUpdateService.currentVersion}',
                          style: AppTypography.tabular(
                            const TextStyle(
                              color: AppColors.indigo,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // 1. Offline Daily Study Streak Summary
            ValueListenableBuilder<StudyStreakState>(
              valueListenable: StudyStreakService.instance.state,
              builder: (context, streak, _) {
                final activeDays = streak.effectiveStreak();
                final todayCount = streak.effectiveTodayCount();
                final hasStreak = activeDays > 0;
                final flameColor =
                    hasStreak ? AppColors.amber : muted;

                return Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: elev,
                    borderRadius:
                        BorderRadius.circular(AppTheme.innerTileRadius),
                    border: Border.all(
                      color: hasStreak
                          ? AppColors.amber.withValues(alpha: 0.45)
                          : border,
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: flameColor.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(11),
                        ),
                        child: Icon(
                          Icons.local_fire_department_rounded,
                          color: flameColor,
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Study Streak · $activeDays ${activeDays == 1 ? 'day' : 'days'}',
                              style: AppTypography.tabular(
                                Theme.of(context)
                                    .textTheme
                                    .titleSmall
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Today: $todayCount ${todayCount == 1 ? 'activity' : 'activities'} · Best: ${streak.longestStreakDays}d',
                              style: AppTypography.tabular(
                                Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(color: muted),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            const SizedBox(height: 10),

            // 2. Last Backup Status + 1-tap launch into PortabilitySheet
            ValueListenableBuilder<BackupMetadata?>(
              valueListenable: ZipBackupService.lastBackupMetadata,
              builder: (context, meta, _) {
                return _HubActionTile(
                  icon: Icons.archive_outlined,
                  accent: AppColors.mint,
                  title: 'Last Backup & Restore',
                  subtitle: meta != null
                      ? '${meta.formattedWhen} · ${_formatBytes(meta.zipBytesLength)} · ${meta.displayPath}'
                      : 'No device .zip backup recorded yet · Tap to back up or restore',
                  badgeLabel: meta != null ? 'Saved' : 'Backup Now',
                  onTap: () {
                    HapticFeedback.selectionClick();
                    if (onOpenPortability != null) {
                      onOpenPortability!();
                    } else {
                      PortabilitySheet.show(
                        context,
                        initialSubjectId: activeSubjectId,
                      );
                    }
                  },
                );
              },
            ),
            const SizedBox(height: 8),

            // 3. App Updates & Resumable APK Installer
            ValueListenableBuilder<UpdateCheckResult?>(
              valueListenable: AppUpdateService.instance.latestResult,
              builder: (context, updateRes, _) {
                return ValueListenableBuilder<UpdateDownloadState>(
                  valueListenable: AppUpdateService.instance.downloadState,
                  builder: (context, dlState, _) {
                    final hasUpdate = updateRes?.hasUpdate == true &&
                        updateRes?.release != null;
                    final badge = switch (dlState.phase) {
                      UpdateDownloadPhase.readyToInstall => 'Install Ready',
                      UpdateDownloadPhase.downloading => 'Downloading',
                      UpdateDownloadPhase.paused => 'Paused',
                      _ => hasUpdate
                          ? updateRes!.release!.tagName
                          : 'v${AppUpdateService.currentVersion}',
                    };
                    final subtitle = hasUpdate
                        ? 'New release ${updateRes!.release!.tagName} available with SHA-256 verification'
                        : 'Check GitHub Releases & manage APK downloads';

                    return _HubActionTile(
                      icon: Icons.system_update_rounded,
                      accent: AppColors.cyan,
                      title: 'App Updates',
                      subtitle: subtitle,
                      badgeLabel: badge,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        if (onOpenUpdates != null) {
                          onOpenUpdates!();
                        } else {
                          AppUpdateSheet.show(context);
                        }
                      },
                    );
                  },
                );
              },
            ),
            const SizedBox(height: 8),

            // 4. Device Permissions
            _HubActionTile(
              icon: Icons.verified_user_outlined,
              accent: AppColors.indigo,
              title: 'Device Permissions',
              subtitle: 'Camera, microphone, storage & timetable alerts',
              onTap: () {
                HapticFeedback.selectionClick();
                if (onOpenPermissions != null) {
                  onOpenPermissions!();
                } else {
                  PermissionsSheet.show(context);
                }
              },
            ),
            const SizedBox(height: 8),

            // 5. Privacy Controls: Opt-in App PIN Lock & Screenshot Shield
            ValueListenableBuilder<bool>(
              valueListenable: AppLockService.instance.pinEnabled,
              builder: (context, pinOn, _) {
                return Material(
                  color: elev,
                  clipBehavior: Clip.antiAlias,
                  shape: RoundedRectangleBorder(
                    borderRadius:
                        BorderRadius.circular(AppTheme.innerTileRadius),
                    side: BorderSide(color: border),
                  ),
                  child: SwitchListTile.adaptive(
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                    secondary: Icon(
                      pinOn ? Icons.lock_rounded : Icons.lock_open_rounded,
                      color: pinOn ? AppColors.mint : AppColors.indigo,
                      size: 20,
                    ),
                    title: Text(
                      'App Vault PIN Lock',
                      style: Theme.of(context)
                          .textTheme
                          .titleSmall
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(
                      pinOn
                          ? 'Active · Locks on launch, >60s idle & Backup/BYOK'
                          : 'Optional salted SHA-256 PIN with 5-try lockout',
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: muted),
                    ),
                    value: pinOn,
                    onChanged: (enable) async {
                      HapticFeedback.selectionClick();
                      if (enable) {
                        await showSetAppPinDialog(context);
                      } else {
                        final ok = await ensurePinVerifiedIfEnabled(
                          context,
                          reason: 'Enter current PIN to disable Vault Lock.',
                        );
                        if (ok) {
                          await AppLockService.instance.disablePin();
                        }
                      }
                    },
                  ),
                );
              },
            ),
            const SizedBox(height: 8),

            ValueListenableBuilder<bool>(
              valueListenable: AppLockService.instance.secureScreenEnabled,
              builder: (context, shieldOn, _) {
                return Material(
                  color: elev,
                  clipBehavior: Clip.antiAlias,
                  shape: RoundedRectangleBorder(
                    borderRadius:
                        BorderRadius.circular(AppTheme.innerTileRadius),
                    side: BorderSide(color: border),
                  ),
                  child: SwitchListTile.adaptive(
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                    secondary: Icon(
                      Icons.phonelink_lock_rounded,
                      color: shieldOn ? AppColors.mint : AppColors.cyan,
                      size: 20,
                    ),
                    title: Text(
                      'Screenshot Shield',
                      style: Theme.of(context)
                          .textTheme
                          .titleSmall
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(
                      'Blocks Android screenshots & screen recordings (FLAG_SECURE)',
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: muted),
                    ),
                    value: shieldOn,
                    onChanged: (val) async {
                      HapticFeedback.selectionClick();
                      await AppLockService.instance.setSecureScreen(val);
                    },
                  ),
                );
              },
            ),
            const SizedBox(height: 8),

            // 6. BYOK Provider Status
            FutureBuilder<ByokSettings>(
              future: _loadByokSettingsSafe(),
              builder: (context, snap) {
                final settings = snap.data;
                final providerLabel = settings == null
                    ? 'On-Device Only (₹0, Offline)'
                    : settings.provider.label;
                final badge = settings != null &&
                        (settings.isCloudConfigured ||
                            settings.provider == AiProviderType.ollama)
                    ? 'Active'
                    : 'Offline';

                return _HubActionTile(
                  icon: Icons.auto_awesome_outlined,
                  accent: AppColors.indigo,
                  title: 'AI Study Assistant (BYOK)',
                  subtitle: providerLabel,
                  badgeLabel: badge,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    if (onOpenByok != null) {
                      onOpenByok!();
                    } else {
                      ByokSettingsSheet.show(context);
                    }
                  },
                );
              },
            ),
            const SizedBox(height: 8),

            // 6. Feedback & Support
            _HubActionTile(
              icon: Icons.star_outline_rounded,
              accent: AppColors.amber,
              title: 'Share Feedback & Support',
              subtitle: 'Suggest features, report bugs, or star on GitHub',
              onTap: () {
                HapticFeedback.selectionClick();
                if (onOpenFeedback != null) {
                  onOpenFeedback!();
                } else {
                  FeedbackSheet.show(context);
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _HubActionTile extends StatelessWidget {
  const _HubActionTile({
    required this.icon,
    required this.accent,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.badgeLabel,
  });

  final IconData icon;
  final Color accent;
  final String title;
  final String subtitle;
  final String? badgeLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final muted = isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted;
    final elev = isDark ? AppColors.darkSurfaceElevated : AppColors.lightCanvas;

    return Material(
      color: elev,
      borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
            border: Border.all(color: border),
          ),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: accent, size: 19),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          title,
                          style: Theme.of(context)
                              .textTheme
                              .titleSmall
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        if (badgeLabel != null)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: accent.withValues(alpha: 0.14),
                              borderRadius:
                                  BorderRadius.circular(AppTheme.pillRadius),
                            ),
                            child: Text(
                              badgeLabel!,
                              style: AppTypography.tabular(
                                TextStyle(
                                  color: Theme.of(context).brightness ==
                                          Brightness.dark
                                      ? accent
                                      : (accent == AppColors.mint
                                          ? const Color(0xFF047857)
                                          : accent == AppColors.cyan
                                              ? const Color(0xFF0E7490)
                                              : accent == AppColors.amber
                                                  ? const Color(0xFFB45309)
                                                  : const Color(0xFF4F46E5)),
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right_rounded, size: 18, color: muted),
            ],
          ),
        ),
      ),
    );
  }
}
