import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:permission_handler/permission_handler.dart';

import '../notifications/notification_service.dart';

enum AppPermissionKind {
  camera,
  microphone,
  storage,
  notifications,
}

class AppPermissionSnapshot {
  const AppPermissionSnapshot({
    required this.camera,
    required this.microphone,
    required this.storage,
    required this.notifications,
  });

  final PermissionStatus camera;
  final PermissionStatus microphone;
  final PermissionStatus storage;
  final PermissionStatus notifications;

  bool get cameraReady => camera.isGranted || camera.isLimited;
  bool get microphoneReady => microphone.isGranted || microphone.isLimited;
  bool get storageReady => storage.isGranted || storage.isLimited;
  bool get notificationsReady =>
      notifications.isGranted || notifications.isProvisional;

  bool get allReady =>
      cameraReady && microphoneReady && storageReady && notificationsReady;

  bool isReady(AppPermissionKind kind) => switch (kind) {
        AppPermissionKind.camera => cameraReady,
        AppPermissionKind.microphone => microphoneReady,
        AppPermissionKind.storage => storageReady,
        AppPermissionKind.notifications => notificationsReady,
      };

  PermissionStatus statusFor(AppPermissionKind kind) => switch (kind) {
        AppPermissionKind.camera => camera,
        AppPermissionKind.microphone => microphone,
        AppPermissionKind.storage => storage,
        AppPermissionKind.notifications => notifications,
      };
}

/// Centralized runtime permission manager for Android, iOS, Web, and tests.
///
/// Requests **Camera**, **Microphone (voice notes)**, **Local Storage / Photos**
/// (PDF/ZIP/slide import & export), and **Notifications** (class timetable
/// reminders) cleanly on-device, with Settings deep-link support if denied.
class PermissionService {
  PermissionService._();
  static final PermissionService instance = PermissionService._();

  static const _storage = FlutterSecureStorage();
  static const _promptedKey = 'class_snap_permissions_prompted_v1';

  bool get _isWidgetTest {
    try {
      return WidgetsBinding.instance.runtimeType.toString().contains('Test');
    } catch (_) {
      return false;
    }
  }

  bool get _isMobileNative =>
      !kIsWeb && !_isWidgetTest && (Platform.isAndroid || Platform.isIOS);

  Future<bool> hasCompletedInitialPrompt() async {
    if (!_isMobileNative) return true;
    try {
      final raw = await _storage.read(key: _promptedKey);
      return raw == 'true';
    } catch (_) {
      return false;
    }
  }

  Future<void> markInitialPromptCompleted() async {
    if (!_isMobileNative) return;
    try {
      await _storage.write(key: _promptedKey, value: 'true');
    } catch (_) {}
  }

  Future<AppPermissionSnapshot> checkAll() async {
    if (!_isMobileNative) {
      return const AppPermissionSnapshot(
        camera: PermissionStatus.granted,
        microphone: PermissionStatus.granted,
        storage: PermissionStatus.granted,
        notifications: PermissionStatus.granted,
      );
    }

    final cam = await Permission.camera.status;
    final mic = await Permission.microphone.status;
    final storage = await _checkStorageStatus();
    final notif = await Permission.notification.status;

    return AppPermissionSnapshot(
      camera: cam,
      microphone: mic,
      storage: storage,
      notifications: notif,
    );
  }

  Future<PermissionStatus> _checkStorageStatus() async {
    final photos = await Permission.photos.status;
    if (photos.isGranted || photos.isLimited) return photos;
    if (Platform.isAndroid) {
      final legacy = await Permission.storage.status;
      if (legacy.isGranted) return legacy;
      // On Android <= 12, storage is the actionable permission.
      if (legacy.isDenied || legacy.isPermanentlyDenied) {
        return photos.isPermanentlyDenied ? photos : legacy;
      }
    }
    return photos;
  }

  Future<bool> ensureCameraPermission() async {
    if (!_isMobileNative) return true;
    final status = await Permission.camera.status;
    if (status.isGranted) return true;
    final next = await Permission.camera.request();
    return next.isGranted;
  }

  Future<bool> ensureMicrophonePermission() async {
    if (!_isMobileNative) return true;
    final status = await Permission.microphone.status;
    if (status.isGranted) return true;
    final next = await Permission.microphone.request();
    return next.isGranted;
  }

  Future<bool> ensureStoragePermission() async {
    if (!_isMobileNative) return true;
    final current = await _checkStorageStatus();
    if (current.isGranted || current.isLimited) return true;

    final photosNext = await Permission.photos.request();
    if (photosNext.isGranted || photosNext.isLimited) return true;

    if (Platform.isAndroid) {
      final legacyNext = await Permission.storage.request();
      if (legacyNext.isGranted) return true;
    }
    return false;
  }

  Future<bool> ensureNotificationPermission() async {
    if (!_isMobileNative) return true;
    await NotificationService.instance.initialize();
    if (Platform.isIOS) {
      await NotificationService.instance.requestOsPermission();
    }
    final status = await Permission.notification.status;
    if (status.isGranted || status.isProvisional) return true;
    final next = await Permission.notification.request();
    final granted = next.isGranted || next.isProvisional;
    if (granted) {
      await NotificationService.instance
          .scheduleFirstInstallFeedbackReminder();
    }
    return granted;
  }

  Future<PermissionStatus> requestSingle(AppPermissionKind kind) async {
    if (!_isMobileNative) return PermissionStatus.granted;
    switch (kind) {
      case AppPermissionKind.camera:
        return Permission.camera.request();
      case AppPermissionKind.microphone:
        return Permission.microphone.request();
      case AppPermissionKind.storage:
        await ensureStoragePermission();
        return _checkStorageStatus();
      case AppPermissionKind.notifications:
        await ensureNotificationPermission();
        return Permission.notification.status;
    }
  }

  /// Sequentially requests all 4 core permissions (OS dialogs cannot overlap).
  Future<AppPermissionSnapshot> requestAllEssential() async {
    if (!_isMobileNative) return checkAll();

    await ensureCameraPermission();
    await ensureMicrophonePermission();
    await ensureStoragePermission();
    await ensureNotificationPermission();
    await NotificationService.instance.scheduleFirstInstallFeedbackReminder();
    await markInitialPromptCompleted();
    return checkAll();
  }

  Future<bool> openSystemSettings() async {
    if (!_isMobileNative) return false;
    return openAppSettings();
  }
}
