import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:go_router/go_router.dart';
import 'core/theme/app_motion.dart';
import 'core/theme/app_theme.dart';
import 'features/assistant/notes_assistant_screen.dart';
import 'features/camera/camera_screen.dart';
import 'features/dashboard/dashboard_screen.dart';
import 'features/folder_detail/folder_detail_screen.dart';
import 'features/revision/revision_mode_screen.dart';
import 'features/search/vault_search_screen.dart';
import 'features/slide_viewer/slide_viewer_screen.dart';
import 'features/timetable/timetable_screen.dart';

final _router = GoRouter(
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

class _ClassSnapAppState extends ConsumerState<ClassSnapApp> {
  static const _themeKey = 'class_snap_theme_mode';
  static const _prefs = FlutterSecureStorage();

  bool get _isMobileNative {
    if (kIsWeb) return false;
    final bindingName = WidgetsBinding.instance.runtimeType.toString();
    if (bindingName.contains('Test')) return false;
    return Platform.isAndroid || Platform.isIOS;
  }

  @override
  void initState() {
    super.initState();
    if (_isMobileNative) {
      unawaited(_restoreSavedTheme());
    }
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
    );
  }
}
