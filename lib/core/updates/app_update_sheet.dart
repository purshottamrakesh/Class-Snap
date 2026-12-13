import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../features/portability/widgets/portability_sheet.dart';
import '../platform/platform_bridge.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import 'app_update_service.dart';

/// Modal sheet displaying current app version, future-ready GitHub release
/// checks, resumable SHA-256 verified Android APK download & in-place install,
/// and optional auto-check toggle.
class AppUpdateSheet extends StatefulWidget {
  const AppUpdateSheet({
    super.key,
    this.initialResult,
  });

  final UpdateCheckResult? initialResult;

  static Future<void> show(
    BuildContext context, {
    UpdateCheckResult? initialResult,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;

    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: bg,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetRadius),
        ),
        side: BorderSide(color: border),
      ),
      builder: (_) => AppUpdateSheet(initialResult: initialResult),
    );
  }

  @override
  State<AppUpdateSheet> createState() => _AppUpdateSheetState();
}

class _AppUpdateSheetState extends State<AppUpdateSheet>
    with WidgetsBindingObserver {
  bool _checking = false;
  bool _autoCheck = true;
  UpdateCheckResult? _result;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _result = widget.initialResult;
    _loadPrefsAndCheckIfNeeded();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(AppUpdateService.instance.refreshInstallPermissionFlag());
    }
  }

  Future<void> _loadPrefsAndCheckIfNeeded() async {
    final auto = await AppUpdateService.instance.isAutoCheckEnabled();
    if (!mounted) return;
    setState(() => _autoCheck = auto);
    if (_result == null) {
      await _runCheck();
    }
  }

  Future<void> _runCheck() async {
    if (_checking) return;
    setState(() => _checking = true);
    final res = await AppUpdateService.instance.checkForUpdates();
    if (!mounted) return;
    setState(() {
      _checking = false;
      _result = res;
    });
  }

  Future<void> _openTarget(Uri uri) async {
    HapticFeedback.selectionClick();
    final launched = await AppUpdateService.openVerifiedReleaseUrl(uri);
    if (!launched && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Visit ${uri.toString()} to download the release.'),
        ),
      );
    }
  }

  Future<void> _startOrResumeDownload(AppReleaseInfo release) async {
    HapticFeedback.mediumImpact();
    final file = await AppUpdateService.instance.downloadAndVerifyApk(release);
    if (!mounted || file == null) return;
    final canInstall = await PlatformBridge.canRequestPackageInstalls();
    if (canInstall && mounted) {
      await AppUpdateService.instance.installDownloadedApk();
    }
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final elev = isDark ? AppColors.darkSurfaceElevated : AppColors.lightCanvas;
    final muted = isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted;

    final result = _result;
    final release = result?.release;
    final hasUpdate = result?.hasUpdate ?? false;
    final isNativeAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final supportsNativeApkUpdater =
        isNativeAndroid && release?.apkDownloadUri != null;

    final accent = switch (result?.status) {
      UpdateCheckStatus.updateRequired => AppColors.coral,
      UpdateCheckStatus.updateAvailable => AppColors.amber,
      UpdateCheckStatus.upToDate ||
      UpdateCheckStatus.noPublishedRelease =>
        AppColors.mint,
      _ => AppColors.cyan,
    };

    return ValueListenableBuilder<UpdateDownloadState>(
      valueListenable: AppUpdateService.instance.downloadState,
      builder: (context, dl, _) {
        final dlForThisRelease =
            release != null && dl.tagName == release.tagName
                ? dl
                : const UpdateDownloadState.idle();

        return SafeArea(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              20,
              14,
              20,
              MediaQuery.viewInsetsOf(context).bottom + 24,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 16),
                    decoration: BoxDecoration(
                      color: border,
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
                Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(
                          color: accent.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Icon(
                        hasUpdate
                            ? Icons.system_update_rounded
                            : Icons.verified_rounded,
                        color: accent,
                        size: 19,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            hasUpdate ? 'App Update Available' : 'App Updates',
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                          Text(
                            'Installed v${AppUpdateService.currentVersion} (build ${AppUpdateService.currentBuild})',
                            style: AppTypography.tabular(
                              Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // Status Card
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: elev,
                    borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
                    border: Border.all(color: accent.withValues(alpha: 0.35)),
                  ),
                  child: _checking
                      ? const Row(
                          children: [
                            SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            SizedBox(width: 12),
                            Expanded(
                              child: Text('Checking GitHub Releases safely...'),
                            ),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              result?.message ??
                                  'Tap Check Now to inspect GitHub Releases.',
                              style: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            if (result?.release != null &&
                                result!.release!.notes.isNotEmpty &&
                                hasUpdate) ...[
                              const SizedBox(height: 8),
                              Text(
                                result.release!.notes,
                                maxLines: 10,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(color: muted),
                              ),
                            ],
                          ],
                        ),
                ),

                // Resumable Download + SHA-256 Verification Progress Card
                if (hasUpdate &&
                    dlForThisRelease.phase != UpdateDownloadPhase.idle) ...[
                  const SizedBox(height: 12),
                  _DownloadProgressCard(
                    state: dlForThisRelease,
                    elev: elev,
                    border: border,
                    muted: muted,
                    formatBytes: _formatBytes,
                    onAllowInstallUnknown: () async {
                      await PlatformBridge.openInstallUnknownAppsSettings();
                    },
                  ),
                ],

                if (hasUpdate &&
                    (kIsWeb ||
                        defaultTargetPlatform == TargetPlatform.android)) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.indigo.withValues(alpha: 0.10),
                      borderRadius:
                          BorderRadius.circular(AppTheme.innerTileRadius),
                      border: Border.all(
                        color: AppColors.indigo.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(
                              Icons.shield_rounded,
                              size: 16,
                              color: AppColors.indigo,
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                'Keep Your Data Safe While Updating',
                                style: Theme.of(context)
                                    .textTheme
                                    .titleSmall
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 5),
                        Text(
                          'Resumable in-app updates verify SHA-256 and install directly over v1.2.2+ without losing slides or notes. Still want an extra safety copy or coming from an older build? Export a .zip backup first.',
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: muted),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: () {
                            HapticFeedback.selectionClick();
                            final navContext = Navigator.of(context).context;
                            Navigator.of(context).pop();
                            if (navContext.mounted) {
                              PortabilitySheet.show(navContext);
                            }
                          },
                          icon: const Icon(Icons.archive_rounded, size: 16),
                          label: const Text('Backup Vault (.zip) First'),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 12),

                // Auto-check toggle
                Material(
                  color: elev,
                  clipBehavior: Clip.antiAlias,
                  shape: RoundedRectangleBorder(
                    borderRadius:
                        BorderRadius.circular(AppTheme.innerTileRadius),
                    side: BorderSide(color: border),
                  ),
                  child: SwitchListTile.adaptive(
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    title: Text(
                      'Notify on new GitHub Releases',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    subtitle: Text(
                      'Only reads public GitHub release metadata — zero personal data leaves your device.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    value: _autoCheck,
                    onChanged: (val) async {
                      setState(() => _autoCheck = val);
                      await AppUpdateService.instance.setAutoCheckEnabled(val);
                    },
                  ),
                ),
                const SizedBox(height: 16),

                // Actions
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    if (release != null && hasUpdate) ...[
                      if (supportsNativeApkUpdater) ...[
                        if (dlForThisRelease.phase ==
                            UpdateDownloadPhase.readyToInstall)
                          FilledButton.icon(
                            onPressed: () async {
                              HapticFeedback.mediumImpact();
                              await AppUpdateService.instance
                                  .installDownloadedApk();
                            },
                            icon: const Icon(Icons.install_mobile_rounded,
                                size: 18),
                            label: Text('Install Now (${release.tagName})'),
                          )
                        else if (dlForThisRelease.isBusy)
                          OutlinedButton.icon(
                            onPressed: dlForThisRelease.phase ==
                                    UpdateDownloadPhase.downloading
                                ? AppUpdateService.instance.pauseApkDownload
                                : null,
                            icon: const Icon(Icons.pause_rounded, size: 18),
                            label: const Text('Pause'),
                          )
                        else if (dlForThisRelease.phase ==
                                UpdateDownloadPhase.paused ||
                            dlForThisRelease.phase == UpdateDownloadPhase.error)
                          FilledButton.icon(
                            onPressed: () => _startOrResumeDownload(release),
                            icon: const Icon(Icons.play_arrow_rounded, size: 18),
                            label: Text(
                              dlForThisRelease.downloadedBytes > 0
                                  ? 'Resume (${release.tagName})'
                                  : 'Retry (${release.tagName})',
                            ),
                          )
                        else
                          FilledButton.icon(
                            onPressed: () => _startOrResumeDownload(release),
                            icon: const Icon(Icons.download_rounded, size: 18),
                            label: Text('Download (${release.tagName})'),
                          ),
                        if (dlForThisRelease.isBusy ||
                            dlForThisRelease.phase ==
                                UpdateDownloadPhase.paused ||
                            dlForThisRelease.phase ==
                                UpdateDownloadPhase.error)
                          TextButton.icon(
                            onPressed:
                                AppUpdateService.instance.cancelApkDownload,
                            icon: const Icon(Icons.close_rounded, size: 17),
                            label: const Text('Cancel'),
                          ),
                      ] else
                        FilledButton.icon(
                          onPressed: () =>
                              _openTarget(release.preferredActionUri),
                          icon: const Icon(Icons.download_rounded, size: 18),
                          label: Text(
                            release.preferredActionUri != release.releasePageUri
                                ? 'Download (${release.tagName})'
                                : 'Open GitHub Release',
                          ),
                        ),
                    ] else
                      OutlinedButton.icon(
                        onPressed: () =>
                            _openTarget(AppUpdateService.releasesPageUri),
                        icon: const Icon(Icons.open_in_new_rounded, size: 17),
                        label: const Text('GitHub Releases'),
                      ),
                    if (!dlForThisRelease.isBusy)
                      TextButton.icon(
                        onPressed: _checking ? null : _runCheck,
                        icon: const Icon(Icons.refresh_rounded, size: 17),
                        label: const Text('Check Now'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _DownloadProgressCard extends StatelessWidget {
  const _DownloadProgressCard({
    required this.state,
    required this.elev,
    required this.border,
    required this.muted,
    required this.formatBytes,
    required this.onAllowInstallUnknown,
  });

  final UpdateDownloadState state;
  final Color elev;
  final Color border;
  final Color muted;
  final String Function(int) formatBytes;
  final VoidCallback onAllowInstallUnknown;

  @override
  Widget build(BuildContext context) {
    final isError = state.phase == UpdateDownloadPhase.error;
    final isReady = state.phase == UpdateDownloadPhase.readyToInstall;
    final color = isError
        ? AppColors.coral
        : (isReady ? AppColors.mint : AppColors.cyan);
    final fraction = state.progressFraction;
    final pct = fraction != null ? '${(fraction * 100).round()}%' : null;
    final sizeText = state.totalBytes != null
        ? '${formatBytes(state.downloadedBytes)} / ${formatBytes(state.totalBytes!)}'
        : (state.downloadedBytes > 0
            ? formatBytes(state.downloadedBytes)
            : '');

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: elev,
        borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isError
                    ? Icons.error_outline_rounded
                    : (isReady
                        ? Icons.verified_user_rounded
                        : Icons.downloading_rounded),
                size: 17,
                color: color,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isError
                      ? (state.errorMessage ?? 'Download interrupted.')
                      : (state.statusHint ??
                          switch (state.phase) {
                            UpdateDownloadPhase.fetchingChecksum =>
                              'Fetching SHA-256 checksum...',
                            UpdateDownloadPhase.downloading =>
                              'Downloading verified APK...',
                            UpdateDownloadPhase.paused =>
                              'Download paused (progress saved)',
                            UpdateDownloadPhase.verifying =>
                              'Verifying SHA-256 integrity...',
                            UpdateDownloadPhase.readyToInstall =>
                              'SHA-256 verified · Ready to install',
                            _ => '',
                          }),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: isError ? AppColors.coral : null,
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ),
              if (pct != null && !isError) ...[
                const SizedBox(width: 8),
                Text(
                  pct,
                  style: AppTypography.tabular(
                    TextStyle(
                      color: color,
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (!isError &&
              (state.isBusy || state.phase == UpdateDownloadPhase.paused)) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: state.phase == UpdateDownloadPhase.verifying ||
                        state.phase == UpdateDownloadPhase.fetchingChecksum
                    ? null
                    : fraction,
                minHeight: 6,
                backgroundColor: border,
                color: color,
              ),
            ),
          ],
          if (sizeText.isNotEmpty || state.expectedSha256 != null) ...[
            const SizedBox(height: 6),
            SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 8,
                runSpacing: 4,
                children: [
                  if (sizeText.isNotEmpty)
                    Text(
                      sizeText,
                      style: AppTypography.tabular(
                        Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: muted, fontSize: 11),
                      ),
                    ),
                  if (state.expectedSha256 != null)
                    Text(
                      'SHA-256: ${state.expectedSha256!.substring(0, 12)}…',
                      style: AppTypography.tabular(
                        Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: muted, fontSize: 11),
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (isReady && state.needsInstallPermission) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.amber.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: AppColors.amber.withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.security_rounded,
                    size: 16,
                    color: AppColors.amber,
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Allow "Install unknown apps" once so Class Snap can update in-place.',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: onAllowInstallUnknown,
                    child: const Text('Allow'),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
