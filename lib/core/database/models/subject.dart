import 'package:flutter/foundation.dart';

@immutable
class Subject {
  const Subject({
    this.id,
    required this.name,
    required this.colorHex,
    this.iconKey = 'book',
    required this.createdAt,
    this.examDateMs,
    this.slideCount = 0,
    this.masteredCount = 0,
  });

  final int? id;
  final String name;
  final String colorHex;
  final String iconKey;
  final int createdAt;
  final int? examDateMs;
  final int slideCount;
  final int masteredCount;

  double get masteryProgress =>
      slideCount == 0 ? 0.0 : (masteredCount / slideCount).clamp(0.0, 1.0);

  int get masteryPercent => (masteryProgress * 100).round();

  double get revisionProgress => masteryProgress;
  int get revisionPercent => masteryPercent;

  /// Calendar days remaining until [examDateMs] (`0` = today, `< 0` = passed).
  int? daysUntilExam({DateTime? now}) {
    if (examDateMs == null) return null;
    final current = now ?? DateTime.now();
    final today = DateTime(current.year, current.month, current.day);
    final exam = DateTime.fromMillisecondsSinceEpoch(examDateMs!);
    final examDay = DateTime(exam.year, exam.month, exam.day);
    return examDay.difference(today).inDays;
  }

  String? examCountdownLabel({DateTime? now}) {
    final days = daysUntilExam(now: now);
    if (days == null) return null;
    if (days == 0) return 'Exam Today';
    if (days == 1) return 'Exam Tomorrow';
    if (days > 1) return 'Exam in ${days}d';
    return 'Exam passed';
  }

  Subject copyWith({
    int? id,
    String? name,
    String? colorHex,
    String? iconKey,
    int? createdAt,
    int? examDateMs,
    bool clearExamDate = false,
    int? slideCount,
    int? masteredCount,
  }) {
    return Subject(
      id: id ?? this.id,
      name: name ?? this.name,
      colorHex: colorHex ?? this.colorHex,
      iconKey: iconKey ?? this.iconKey,
      createdAt: createdAt ?? this.createdAt,
      examDateMs: clearExamDate ? null : (examDateMs ?? this.examDateMs),
      slideCount: slideCount ?? this.slideCount,
      masteredCount: masteredCount ?? this.masteredCount,
    );
  }

  factory Subject.fromMap(Map<String, Object?> map) {
    return Subject(
      id: map['id'] as int,
      name: map['name'] as String,
      colorHex: map['color_hex'] as String,
      iconKey: (map['icon_key'] as String?) ?? 'book',
      createdAt: map['created_at'] as int,
      examDateMs: map['exam_date'] as int?,
      slideCount: (map['slide_count'] as int?) ?? 0,
      masteredCount: (map['mastered_count'] as int?) ?? 0,
    );
  }

  Map<String, Object?> toInsertMap() {
    return {
      'name': name,
      'color_hex': colorHex,
      'icon_key': iconKey,
      'created_at': createdAt,
      'exam_date': examDateMs,
    };
  }

  Map<String, Object?> toMap() {
    return {
      if (id != null) 'id': id,
      'name': name,
      'color_hex': colorHex,
      'icon_key': iconKey,
      'created_at': createdAt,
      'exam_date': examDateMs,
    };
  }
}
