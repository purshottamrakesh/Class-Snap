import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'app.dart';
import 'core/notifications/notification_service.dart';
import 'core/security/app_lock_service.dart';
import 'core/theme/app_colors.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Global crash boundary: never expose stack traces, DB names, or file paths.
  FlutterError.onError = (FlutterErrorDetails details) {
    if (kDebugMode) {
      FlutterError.presentError(details);
    }
  };
  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    if (kDebugMode) {
      debugPrint('Uncaught platform error (${error.runtimeType})');
    }
    return true;
  };
  ErrorWidget.builder = (FlutterErrorDetails details) {
    return const Material(
      color: AppColors.darkCanvas,
      child: Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.shield_outlined,
                color: AppColors.coral,
                size: 38,
              ),
              SizedBox(height: 12),
              Text(
                'Something went wrong',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: AppColors.darkTextPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              SizedBox(height: 6),
              Text(
                'This view hit an unexpected error. Your saved slides and notes remain safe offline.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: AppColors.darkTextMuted,
                  fontSize: 13.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  };

  unawaited(NotificationService.instance.initialize());
  unawaited(AppLockService.instance.loadIfNeeded());
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Color(0xFF0B0D12),
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );
  runApp(const ProviderScope(child: ClassSnapApp()));
}
