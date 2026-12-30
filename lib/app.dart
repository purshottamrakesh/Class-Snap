import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:go_router/go_router.dart';
import 'core/notifications/notification_service.dart';
import 'core/security/app_lock_service.dart';
import 'core/security/pin_lock_dialog.dart';
import 'core/theme/app_colors.dart';
import 'core/theme/app_motion.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/bento_surface.dart';
import 'core/updates/app_update_service.dart';
import 'core/updates/app_update_sheet.dart';
import 'features/assistant/notes_assistant_screen.dart';
import 'features/camera/camera_screen.dart';
import 'features/dashboard/dashboard_screen.dart';
import 'features/folder_detail/folder_detail_screen.dart';
import 'features/revision/revision_mode_screen.dart';
import 'features/search/vault_search_screen.dart';
import 'features/slide_viewer/slide_viewer_screen.dart';
import 'features/timetable/timetable_screen.dart';

final _rootNavigatorKey = GlobalKey<NavigatorState>(debugLabel: 'rootNav');

final _router = GoRouter(
  navigatorKey: _rootNavigatorKey,
  initialLocation: '/',
  routes: [
    GoRoute(
      path: '/',
      pageBuilder: (context, state) => _fadeSlidePage(
        key: state.pageKey,
        child: const DashboardScreen(),
      ),
    ),
    GoRoute(
      path: '/camera',
      pageBuilder: (context, state) {
        final lockedSubjectId = state.extra as int?;
        return _fadeSlidePage(
          key: state.pageKey,
          child: CameraScreen(lockedSubjectId: lockedSubjectId),
        );
      },
    ),
    GoRoute(
      path: '/folder/:subjectId',
      pageBuilder: (context, state) {
        final subjectId = int.parse(state.pathParameters['subjectId']!);
        return _fadeSlidePage(
          key: state.pageKey,
          child: FolderDetailScreen(subjectId: subjectId),
        );
      },
    ),
    GoRoute(
      path: '/viewer/:subjectId',
      pageBuilder: (context, state) {
        final subjectId = int.parse(state.pathParameters['subjectId']!);
        final initialIndex = (state.extra as int?) ?? 0;
        return _fadeSlidePage(
          key: state.pageKey,
          child: SlideViewerScreen(
            subjectId: subjectId,
            initialIndex: initialIndex,
          ),
        );
      },
    ),
    GoRoute(
      path: '/assistant/:subjectId',
      pageBuilder: (context, state) {
        final subjectId = int.parse(state.pathParameters['subjectId']!);
        return _fadeSlidePage(
          key: state.pageKey,
          child: NotesAssistantScreen(subjectId: subjectId),
        );
      },
    ),
    GoRoute(
      path: '/search',
      pageBuilder: (context, state) => _fadeSlidePage(
        key: state.pageKey,
        child: const VaultSearchScreen(),
      ),
    ),
    GoRoute(
      path: '/timetable',
      pageBuilder: (context, state) => _fadeSlidePage(
        key: state.pageKey,
        child: const TimetableScreen(),
      ),
    ),
    GoRoute(
      path: '/revision/:subjectId',
      pageBuilder: (context, state) {
        final subjectId = int.parse(state.pathParameters['subjectId']!);
        return _fadeSlidePage(
          key: state.pageKey,
          child: RevisionModeScreen(subjectId: subjectId),
        );
      },
    ),
  ],
);

CustomTransitionPage<void> _fadeSlidePage({
  required LocalKey key,
  required Widget child,
}) {
  return CustomTransitionPage<void>(
    key: key,
    transitionDuration: const Duration(milliseconds: 320),
    reverseTransitionDuration: const Duration(milliseconds: 260),
    child: child,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      if (AppMotion.reduceMotion(context)) {
        return child;
      }
      final curved = CurvedAnimation(
        parent: animation,
        curve: AppMotion.easeOutCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.97, end: 1.0).animate(curved),
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.022),
              end: Offset.zero,
            ).animate(curved),
            child: child,
          ),
        ),
      );
    },
  );
}

final themeModeProvider = StateProvider<ThemeMode>((ref) => ThemeMode.dark);

class ClassSnapApp extends ConsumerStatefulWidget {
  const ClassSnapApp({super.key});

  @override
  ConsumerState<ClassSnapApp> createState() => _ClassSnapAppState();
}

class _ClassSnapAppState extends ConsumerState<ClassSnapApp>
    with WidgetsBindingObserver {
  static const _themeKey = 'class_snap_theme_mode';
  static const _prefs = FlutterSecureStorage();
  String? _dismissedUpdateTag;

  bool get _isMobileNative {
    if (kIsWeb) return false;
    final bindingName = WidgetsBinding.instance.runtimeType.toString();
    if (bindingName.contains('Test')) return false;
    return Platform.isAndroid || Platform.isIOS;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    NotificationService.instance.openUpdateRequested.addListener(
      _handleNotificationUpdateTap,
    );
    if (_isMobileNative) {
      unawaited(_restoreSavedTheme());
    }
  }

  @override
  void dispose() {
    NotificationService.instance.openUpdateRequested.removeListener(
      _handleNotificationUpdateTap,
    );
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      AppLockService.instance.onAppBackgrounded();
    } else if (state == AppLifecycleState.resumed) {
      AppLockService.instance.onAppResumed();
    }
  }

  void _handleNotificationUpdateTap() {
    if (!NotificationService.instance.openUpdateRequested.value) return;
    NotificationService.instance.openUpdateRequested.value = false;
    _openUpdateSheetFromRoot(AppUpdateService.instance.latestResult.value);
  }

  void _openUpdateSheetFromRoot(UpdateCheckResult? initialResult) {
    final navCtx = _rootNavigatorKey.currentContext;
    if (navCtx == null || !navCtx.mounted) return;
    AppUpdateSheet.show(navCtx, initialResult: initialResult);
  }

  Future<void> _restoreSavedTheme() async {
    try {
      final raw = await _prefs.read(key: _themeKey);
      if (!mounted || raw == null) return;
      final restored = raw == 'light' ? ThemeMode.light : ThemeMode.dark;
      ref.read(themeModeProvider.notifier).state = restored;
    } catch (_) {}
  }

  Future<void> _persistTheme(ThemeMode mode) async {
    if (!_isMobileNative) return;
    try {
      await _prefs.write(
        key: _themeKey,
        value: mode == ThemeMode.light ? 'light' : 'dark',
      );
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(themeModeProvider);
    ref.listen<ThemeMode>(themeModeProvider, (_, next) {
      unawaited(_persistTheme(next));
    });

    return MaterialApp.router(
      title: 'Class Snap',
      debugShowCheckedModeBanner: false,
      themeMode: themeMode,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeAnimationDuration: const Duration(milliseconds: 340),
      themeAnimationCurve: Curves.easeInOutCubic,
      routerConfig: _router,
      builder: (context, child) {
        return ValueListenableBuilder<bool>(
          valueListenable: AppLockService.instance.isLocked,
          builder: (context, locked, _) {
            return Stack(
              children: [
                ExcludeFocus(
                  excluding: locked,
                  child: ExcludeSemantics(
                    excluding: locked,
                    child: child ?? const SizedBox.shrink(),
                  ),
                ),

                // Rule #4 Mandatory Cross-Screen Top-of-Screen Floating Update Pill
                if (!locked)
                  ValueListenableBuilder<UpdateCheckResult?>(
                    valueListenable: AppUpdateService.instance.latestResult,
                    builder: (context, updateRes, _) {
                      final rel = updateRes?.release;
                      final showPill = updateRes != null &&
                          updateRes.hasUpdate &&
                          rel != null &&
                          _dismissedUpdateTag != rel.tagName;
                      if (!showPill) return const SizedBox.shrink();

                      return Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: SafeArea(
                          bottom: false,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                            child: Align(
                              alignment: Alignment.topCenter,
                              child: ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 520),
                                child: TopUpdateNotificationPill(
                                  release: rel,
                                  onTap: () =>
                                      _openUpdateSheetFromRoot(updateRes),
                                  onDismiss: () {
                                    setState(
                                      () => _dismissedUpdateTag = rel.tagName,
                                    );
                                  },
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),

                // Opt-in Salted SHA-256 App PIN Lock Overlay
                if (locked)
                  const Positioned.fill(
                    child: FocusScope(
                      autofocus: true,
                      child: BlockSemantics(
                        child: AppLockOverlay(),
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

/// Interactive floating top-of-screen glass notification pill displayed across
/// routes whenever a newer Class Snap release is detected.
class TopUpdateNotificationPill extends StatelessWidget {
  const TopUpdateNotificationPill({
    super.key,
    required this.release,
    required this.onTap,
    required this.onDismiss,
  });

  final AppReleaseInfo release;
  final VoidCallback onTap;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final accent = release.requiredUpdate ? AppColors.coral : AppColors.cyan;
    return Material(
      type: MaterialType.transparency,
      child: FrostedGlassPill(
        forceDark: true,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Semantics(
                button: true,
                label: 'Update ${release.tagName} is available. Tap to update.',
                excludeSemantics: true,
                child: InkWell(
                  borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    onTap();
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 8,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.2),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: accent.withValues(alpha: 0.55),
                            ),
                          ),
                          child: Icon(
                            Icons.system_update_rounded,
                            size: 16,
                            color: accent,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Flexible(
                          child: Text(
                            'Update ${release.tagName} is available · Tap to update',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Dismiss update banner',
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              padding: EdgeInsets.zero,
              onPressed: onDismiss,
              icon: const Icon(
                Icons.close_rounded,
                size: 18,
                color: Colors.white70,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
