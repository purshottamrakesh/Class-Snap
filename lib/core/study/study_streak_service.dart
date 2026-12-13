import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

@immutable
class StudyStreakState {
  const StudyStreakState({
    this.currentStreakDays = 0,
    this.longestStreakDays = 0,
    this.todayActivityCount = 0,
    this.lastActiveDay,
  });

  final int currentStreakDays;
  final int longestStreakDays;
  final int todayActivityCount;
  final String? lastActiveDay;

  /// Effective active streak taking today's date into account (returns `0` if
  /// neither today nor yesterday had recorded study activity).
  int effectiveStreak({DateTime? now}) {
    if (lastActiveDay == null || currentStreakDays <= 0) return 0;
    final ref = now ?? DateTime.now();
    final today = StudyStreakService.formatDayKey(ref);
    final yesterday = StudyStreakService.formatDayKey(
      DateTime(ref.year, ref.month, ref.day).subtract(const Duration(days: 1)),
    );
    if (lastActiveDay == today || lastActiveDay == yesterday) {
      return currentStreakDays;
    }
    return 0;
  }

  int effectiveTodayCount({DateTime? now}) {
    if (lastActiveDay == null) return 0;
    final today = StudyStreakService.formatDayKey(now ?? DateTime.now());
    return lastActiveDay == today ? todayActivityCount : 0;
  }

  Map<String, dynamic> toJson() => {
        'currentStreakDays': currentStreakDays,
        'longestStreakDays': longestStreakDays,
        'todayActivityCount': todayActivityCount,
        'lastActiveDay': lastActiveDay,
      };

  factory StudyStreakState.fromJson(Map<String, dynamic> json) {
    return StudyStreakState(
      currentStreakDays: (json['currentStreakDays'] as int?) ?? 0,
      longestStreakDays: (json['longestStreakDays'] as int?) ?? 0,
      todayActivityCount: (json['todayActivityCount'] as int?) ?? 0,
      lastActiveDay: json['lastActiveDay'] as String?,
    );
  }
}

/// Offline daily study streak tracker (slide capture, revision triage, notes).
class StudyStreakService {
  StudyStreakService._();
  static final StudyStreakService instance = StudyStreakService._();

  static const _storageKey = 'class_snap_study_streak_v1';
  static const _storage = FlutterSecureStorage();

  final ValueNotifier<StudyStreakState> state =
      ValueNotifier<StudyStreakState>(const StudyStreakState());

  bool _loaded = false;

  bool get _isMobileNative {
    if (kIsWeb) return false;
    try {
      if (WidgetsBinding.instance.runtimeType.toString().contains('Test')) {
        return false;
      }
    } catch (_) {}
    return Platform.isAndroid || Platform.isIOS;
  }

  static String formatDayKey(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  /// Pure streak transition rule used on every study action.
  @visibleForTesting
  static StudyStreakState computeNextStreak(
    StudyStreakState prev,
    DateTime now,
  ) {
    final todayKey = formatDayKey(now);
    final yesterdayKey = formatDayKey(
      DateTime(now.year, now.month, now.day).subtract(const Duration(days: 1)),
    );

    if (prev.lastActiveDay == todayKey) {
      final streak = prev.currentStreakDays < 1 ? 1 : prev.currentStreakDays;
      return StudyStreakState(
        currentStreakDays: streak,
        longestStreakDays:
            prev.longestStreakDays < streak ? streak : prev.longestStreakDays,
        todayActivityCount: prev.todayActivityCount + 1,
        lastActiveDay: todayKey,
      );
    }

    if (prev.lastActiveDay == yesterdayKey) {
      final nextStreak = prev.currentStreakDays + 1;
      return StudyStreakState(
        currentStreakDays: nextStreak,
        longestStreakDays: prev.longestStreakDays < nextStreak
            ? nextStreak
            : prev.longestStreakDays,
        todayActivityCount: 1,
        lastActiveDay: todayKey,
      );
    }

    return StudyStreakState(
      currentStreakDays: 1,
      longestStreakDays: prev.longestStreakDays < 1 ? 1 : prev.longestStreakDays,
      todayActivityCount: 1,
      lastActiveDay: todayKey,
    );
  }

  Future<void> loadIfNeeded() async {
    if (_loaded) return;
    _loaded = true;
    if (!_isMobileNative) return;
    try {
      final raw = await _storage.read(key: _storageKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        state.value = StudyStreakState.fromJson(decoded);
      }
    } catch (_) {}
  }

  Future<void> recordStudyActivity({DateTime? now}) async {
    await loadIfNeeded();
    final next = computeNextStreak(state.value, now ?? DateTime.now());
    state.value = next;
    if (_isMobileNative) {
      try {
        await _storage.write(
          key: _storageKey,
          value: jsonEncode(next.toJson()),
        );
      } catch (_) {}
    }
  }

  Future<void> restoreFromBackup(
    Map<String, dynamic>? rawMeta, {
    required bool merge,
  }) async {
    if (rawMeta == null) return;
    await loadIfNeeded();
    final incoming = StudyStreakState.fromJson(rawMeta);
    final StudyStreakState target;
    if (!merge) {
      target = incoming;
    } else {
      final cur = state.value;
      final useIncomingDate = (incoming.lastActiveDay ?? '')
              .compareTo(cur.lastActiveDay ?? '') >
          0;
      target = StudyStreakState(
        currentStreakDays: incoming.currentStreakDays > cur.currentStreakDays
            ? incoming.currentStreakDays
            : cur.currentStreakDays,
        longestStreakDays: incoming.longestStreakDays > cur.longestStreakDays
            ? incoming.longestStreakDays
            : cur.longestStreakDays,
        todayActivityCount: useIncomingDate
            ? incoming.todayActivityCount
            : cur.todayActivityCount,
        lastActiveDay:
            useIncomingDate ? incoming.lastActiveDay : cur.lastActiveDay,
      );
    }
    state.value = target;
    if (_isMobileNative) {
      try {
        await _storage.write(
          key: _storageKey,
          value: jsonEncode(target.toJson()),
        );
      } catch (_) {}
    }
  }
}
