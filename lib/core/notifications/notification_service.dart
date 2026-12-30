import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../database/models/subject.dart';
import '../database/models/timetable_slot.dart';
import '../updates/app_update_service.dart';

/// Local notification engine for weekly class timetable reminders & alerts
/// across Android (`POST_NOTIFICATIONS`) and iOS (`UNUserNotificationCenter`).
class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  static const String _channelId = 'class_snap_lectures';
  static const String _channelName = 'Lecture Reminders';
  static const String _channelDesc =
      'Reminds you 5 minutes before scheduled classes so you can snap slides.';
  static const String _feedbackChannelId = 'class_snap_feedback';
  static const String _feedbackChannelName = 'App Feedback & Support';
  static const String _feedbackChannelDesc =
      'One-time reminder to share feedback and support Class Snap on GitHub.';
  static const String _updateChannelId = 'class_snap_updates';
  static const String _updateChannelName = 'App Updates';
  static const String _updateChannelDesc =
      'Heads-up alert when a newer Class Snap release is ready to install.';
  static const String _remindersEnabledKey =
      'class_snap_lecture_reminders_enabled';
  static const String _feedbackScheduledKey =
      'class_snap_feedback_notif_scheduled_v1';

  static const int _timetableIdBase = 1000;
  static const int _maxTimetableNotifications = 50;
  static const int _feedbackNotificationId = 9002;
  static const int _updateNotificationId = 9003;
  static const Duration feedbackDelay = Duration(hours: 12);

  /// Fires `true` when the user taps the 12-hour feedback/star notification.
  final ValueNotifier<bool> openFeedbackRequested = ValueNotifier<bool>(false);

  /// Fires `true` when the user taps a top-of-screen App Update notification.
  final ValueNotifier<bool> openUpdateRequested = ValueNotifier<bool>(false);

  String? _lastNotifiedUpdateTag;

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  static const _prefs = FlutterSecureStorage();

  bool _initialized = false;
  bool _webRemindersEnabled = true;

  bool get _isWidgetTest {
    try {
      return WidgetsBinding.instance.runtimeType.toString().contains('Test');
    } catch (_) {
      return false;
    }
  }

  bool get _isMobileNative =>
      !kIsWeb && !_isWidgetTest && (Platform.isAndroid || Platform.isIOS);

  Future<void> initialize() async {
    if (_initialized || !_isMobileNative) return;
    _initLocalTimezone();

    const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
    // Delay iOS system alert until user taps Allow in Permissions / Timetable.
    const darwinSettings = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );

    await _plugin.initialize(
      settings: const InitializationSettings(
        android: androidSettings,
        iOS: darwinSettings,
      ),
      onDidReceiveNotificationResponse: (response) {
        if (response.payload == 'feedback') {
          openFeedbackRequested.value = true;
        } else if (response.payload == 'app_update') {
          openUpdateRequested.value = true;
        }
      },
    );

    if (Platform.isAndroid) {
      final androidPlugin = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await androidPlugin?.createNotificationChannel(
        const AndroidNotificationChannel(
          _channelId,
          _channelName,
          description: _channelDesc,
          importance: Importance.high,
        ),
      );
      await androidPlugin?.createNotificationChannel(
        const AndroidNotificationChannel(
          _feedbackChannelId,
          _feedbackChannelName,
          description: _feedbackChannelDesc,
          importance: Importance.defaultImportance,
        ),
      );
      await androidPlugin?.createNotificationChannel(
        const AndroidNotificationChannel(
          _updateChannelId,
          _updateChannelName,
          description: _updateChannelDesc,
          importance: Importance.max,
        ),
      );
    }

    try {
      final launchDetails = await _plugin.getNotificationAppLaunchDetails();
      if (launchDetails?.didNotificationLaunchApp ?? false) {
        final payload = launchDetails?.notificationResponse?.payload;
        if (payload == 'feedback') {
          openFeedbackRequested.value = true;
        } else if (payload == 'app_update') {
          openUpdateRequested.value = true;
        }
      }
    } catch (_) {}

    _initialized = true;
  }

  void _initLocalTimezone() {
    tz_data.initializeTimeZones();
    final now = DateTime.now();
    final targetOffsetMs = now.timeZoneOffset.inMilliseconds;

    tz.Location? matched;
    for (final loc in tz.timeZoneDatabase.locations.values) {
      if (loc.currentTimeZone.offset.inMilliseconds == targetOffsetMs) {
        matched = loc;
        break;
      }
    }
    tz.setLocalLocation(matched ?? tz.UTC);
  }

  Future<bool> requestOsPermission() async {
    if (!_isMobileNative) return true;
    await initialize();

    if (Platform.isAndroid) {
      final androidPlugin = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      return (await androidPlugin?.requestNotificationsPermission()) ?? false;
    }
    if (Platform.isIOS) {
      final iosPlugin = _plugin.resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin>();
      return (await iosPlugin?.requestPermissions(
            alert: true,
            badge: true,
            sound: true,
          )) ??
          false;
    }
    return false;
  }

  Future<bool> areRemindersEnabled() async {
    if (!_isMobileNative) return _webRemindersEnabled;
    try {
      final raw = await _prefs.read(key: _remindersEnabledKey);
      if (raw == null) return true;
      return raw == 'true';
    } catch (_) {
      return true;
    }
  }

  Future<void> setRemindersEnabled(bool enabled) async {
    if (!_isMobileNative) {
      _webRemindersEnabled = enabled;
      return;
    }
    try {
      await _prefs.write(
        key: _remindersEnabledKey,
        value: enabled ? 'true' : 'false',
      );
    } catch (_) {}
    if (!enabled) {
      await _cancelTimetableNotifications();
    }
  }

  NotificationDetails _buildDetails() {
    return const NotificationDetails(
      android: AndroidNotificationDetails(
        _channelId,
        _channelName,
        channelDescription: _channelDesc,
        importance: Importance.high,
        priority: Priority.high,
        icon: '@mipmap/ic_launcher',
      ),
      iOS: DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentBanner: true,
        presentList: true,
        presentSound: true,
      ),
    );
  }

  /// Schedules weekly repeating notifications 5 minutes prior to each class slot.
  Future<void> syncTimetableReminders({
    required List<TimetableSlot> slots,
    required List<Subject> subjects,
  }) async {
    if (!_isMobileNative) return;
    await initialize();
    await _cancelTimetableNotifications();

    if (!await areRemindersEnabled() || slots.isEmpty) return;

    final subjectMap = <int, Subject>{
      for (final s in subjects)
        if (s.id != null) s.id!: s,
    };

    final limited = slots.take(_maxTimetableNotifications).toList();
    for (var i = 0; i < limited.length; i++) {
      final slot = limited[i];
      final subjectName =
          subjectMap[slot.subjectId]?.name ?? 'Lecture #${slot.subjectId}';
      final scheduled = _nextWeeklyInstance(
        dayOfWeek: slot.dayOfWeek,
        minuteOfDay: (slot.startMinutes - 5).clamp(0, 1439),
      );

      try {
        await _plugin.zonedSchedule(
          id: _timetableIdBase + i,
          scheduledDate: scheduled,
          notificationDetails: _buildDetails(),
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          matchDateTimeComponents: DateTimeComponents.dayOfWeekAndTime,
          title: '$subjectName starts in 5 min',
          body:
              'Class window ${slot.timeRangeLabel}. Open Class Snap to auto-file slide photos.',
          payload: 'timetable:${slot.subjectId}',
        );
      } catch (_) {
        // Ignore OS scheduling restrictions when permission is withheld.
      }
    }
  }

  Future<void> _cancelTimetableNotifications() async {
    if (!_isMobileNative) return;
    for (var i = 0; i < _maxTimetableNotifications; i++) {
      try {
        await _plugin.cancel(id: _timetableIdBase + i);
      } catch (_) {}
    }
  }

  /// Sends an immediate confirmation notification so users can verify OS alerts.
  Future<void> sendTestReminder() async {
    if (!_isMobileNative) return;
    await initialize();
    await _plugin.show(
      id: 9001,
      title: 'Class Snap Alerts Active',
      body: 'Weekly lecture reminders & voice/capture notifications are ready.',
      notificationDetails: _buildDetails(),
      payload: 'test',
    );
  }

  NotificationDetails _buildFeedbackDetails() {
    return const NotificationDetails(
      android: AndroidNotificationDetails(
        _feedbackChannelId,
        _feedbackChannelName,
        channelDescription: _feedbackChannelDesc,
        importance: Importance.defaultImportance,
        priority: Priority.defaultPriority,
        icon: '@mipmap/ic_launcher',
      ),
      iOS: DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: false,
        presentBanner: true,
        presentList: true,
        presentSound: true,
      ),
    );
  }

  /// Schedules a single friendly feedback & GitHub star notification 12 hours
  /// after initial install for new users (only once per device install).
  Future<void> scheduleFirstInstallFeedbackReminder() async {
    if (!_isMobileNative) return;
    try {
      final alreadyScheduled = await _prefs.read(key: _feedbackScheduledKey);
      if (alreadyScheduled == 'true') return;

      final perm = await Permission.notification.status;
      if (!perm.isGranted && !perm.isProvisional) return;

      await initialize();
      final scheduledTime =
          computeFeedbackScheduleTime(tz.TZDateTime.now(tz.local));
      await _plugin.zonedSchedule(
        id: _feedbackNotificationId,
        scheduledDate: scheduledTime,
        notificationDetails: _buildFeedbackDetails(),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        title: 'Like Class Snap?',
        body: 'Give us your feedback and support us with a star on GitHub!',
        payload: 'feedback',
      );
      await _prefs.write(key: _feedbackScheduledKey, value: 'true');
    } catch (_) {
      // Never crash startup or permission setup if OS rejects background alarms.
    }
  }

  NotificationDetails _buildUpdateDetails() {
    return const NotificationDetails(
      android: AndroidNotificationDetails(
        _updateChannelId,
        _updateChannelName,
        channelDescription: _updateChannelDesc,
        importance: Importance.max,
        priority: Priority.max,
        category: AndroidNotificationCategory.status,
        ticker: 'Class Snap update available',
        icon: '@mipmap/ic_launcher',
      ),
      iOS: DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentBanner: true,
        presentList: true,
        presentSound: true,
        interruptionLevel: InterruptionLevel.timeSensitive,
      ),
    );
  }

  /// Displays a high-priority heads-up notification at the top of the device
  /// screen when a newer GitHub release is detected (deduplicated per tag).
  Future<void> showUpdateAvailableNotification(AppReleaseInfo release) async {
    if (_lastNotifiedUpdateTag == release.tagName) return;
    _lastNotifiedUpdateTag = release.tagName;
    if (!_isMobileNative) return;
    try {
      final perm = await Permission.notification.status;
      if (!perm.isGranted && !perm.isProvisional) return;

      await initialize();
      await _plugin.show(
        id: _updateNotificationId,
        title: 'Class Snap ${release.tagName} Update Available',
        body: 'Tap to update to the latest version safely.',
        notificationDetails: _buildUpdateDetails(),
        payload: 'app_update',
      );
    } catch (_) {
      // Never crash if OS suppresses heads-up notifications.
    }
  }

  /// Computes exact 12-hour post-install reminder timestamp for testing & scheduling.
  @visibleForTesting
  static tz.TZDateTime computeFeedbackScheduleTime(tz.TZDateTime installedAt) {
    return installedAt.add(feedbackDelay);
  }

  static tz.TZDateTime _nextWeeklyInstance({
    required int dayOfWeek,
    required int minuteOfDay,
  }) {
    final now = tz.TZDateTime.now(tz.local);
    final hour = minuteOfDay ~/ 60;
    final minute = minuteOfDay % 60;
    var scheduled =
        tz.TZDateTime(tz.local, now.year, now.month, now.day, hour, minute);

    while (scheduled.weekday != dayOfWeek || !scheduled.isAfter(now)) {
      scheduled = scheduled.add(const Duration(days: 1));
    }
    return scheduled;
  }
}
