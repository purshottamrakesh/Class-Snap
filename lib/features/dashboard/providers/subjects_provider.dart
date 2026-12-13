import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/database/db_helper.dart';
import '../../../core/database/models/subject.dart';
import '../../../core/storage/local_file_service.dart';
import '../../ocr/services/ocr_queue_service.dart';
import '../../timetable/providers/timetable_provider.dart';

/// Holds the currently selected subject ID for quick camera capture.
final selectedSubjectIdProvider = StateProvider<int?>((ref) => null);

/// Reactive provider for all subjects along with slide & mastered counts.
final subjectsProvider =
    AsyncNotifierProvider<SubjectsNotifier, List<Subject>>(
  SubjectsNotifier.new,
);

class SubjectsNotifier extends AsyncNotifier<List<Subject>> {
  final _db = DbHelper.instance;
  final _files = LocalFileService.instance;

  final List<Subject> _webSubjects = [];
  int _nextWebSubjectId = 1;

  @override
  Future<List<Subject>> build() async {
    final subjects = kIsWeb
        ? List<Subject>.from(_webSubjects)
        : await _db.getSubjectsWithStats();

    if (subjects.isNotEmpty && ref.read(selectedSubjectIdProvider) == null) {
      final matchedSlot = ref.read(activeTimetableMatchProvider);
      final matchedValid = matchedSlot != null &&
          subjects.any((s) => s.id == matchedSlot.subjectId);
      final targetId =
          matchedValid ? matchedSlot.subjectId : subjects.first.id;
      Future.microtask(() {
        ref.read(selectedSubjectIdProvider.notifier).state = targetId;
      });
    }
    if (!kIsWeb) {
      unawaited(OcrQueueService.instance.resumePending());
    }
    return subjects;
  }

  Future<void> refresh() async {
    if (kIsWeb) {
      state = AsyncData(List<Subject>.from(_webSubjects));
      return;
    }
    state = await AsyncValue.guard(_db.getSubjectsWithStats);
  }

  void updateWebSlideStats(
    int subjectId, {
    required int slideCount,
    required int masteredCount,
  }) {
    if (!kIsWeb) return;
    final idx = _webSubjects.indexWhere((s) => s.id == subjectId);
    if (idx == -1) return;
    _webSubjects[idx] = _webSubjects[idx].copyWith(
      slideCount: slideCount,
      masteredCount: masteredCount,
    );
    state = AsyncData(List<Subject>.from(_webSubjects));
  }

  void replaceWebSubjects(List<Subject> next) {
    _webSubjects
      ..clear()
      ..addAll(next);
    var maxId = 0;
    for (final s in _webSubjects) {
      if ((s.id ?? 0) > maxId) maxId = s.id!;
    }
    _nextWebSubjectId = maxId + 1;
    state = AsyncData(List<Subject>.from(_webSubjects));
    ref.read(selectedSubjectIdProvider.notifier).state =
        _webSubjects.isNotEmpty ? _webSubjects.first.id : null;
  }

  Future<Subject> createSubject({
    required String name,
    required String colorHex,
    String iconKey = 'book',
    int? examDateMs,
  }) async {
    if (kIsWeb) {
      final created = Subject(
        id: _nextWebSubjectId++,
        name: name.trim(),
        colorHex: colorHex,
        iconKey: iconKey,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        examDateMs: examDateMs,
      );
      _webSubjects.add(created);
      ref.read(selectedSubjectIdProvider.notifier).state = created.id;
      await refresh();
      return created;
    }

    final subject = Subject(
      name: name.trim(),
      colorHex: colorHex,
      iconKey: iconKey,
      createdAt: DateTime.now().millisecondsSinceEpoch,
      examDateMs: examDateMs,
    );
    final inserted = await _db.insertSubject(subject);
    ref.read(selectedSubjectIdProvider.notifier).state = inserted.id;
    await refresh();
    return inserted;
  }

  Future<void> updateExamDate(Subject subject, int? examDateMs) async {
    final updated = examDateMs == null
        ? subject.copyWith(clearExamDate: true)
        : subject.copyWith(examDateMs: examDateMs);
    if (kIsWeb) {
      final idx = _webSubjects.indexWhere((s) => s.id == subject.id);
      if (idx != -1) {
        _webSubjects[idx] = updated;
      }
      await refresh();
      return;
    }
    await _db.updateSubject(updated);
    await refresh();
  }

  Future<void> renameSubject(Subject subject, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return;
    if (kIsWeb) {
      final idx = _webSubjects.indexWhere((s) => s.id == subject.id);
      if (idx != -1) {
        _webSubjects[idx] = _webSubjects[idx].copyWith(name: trimmed);
      }
      await refresh();
      return;
    }
    await _db.updateSubject(subject.copyWith(name: trimmed));
    await refresh();
  }

  Future<void> deleteSubject(int subjectId) async {
    if (kIsWeb) {
      _webSubjects.removeWhere((s) => s.id == subjectId);
      if (ref.read(selectedSubjectIdProvider) == subjectId) {
        ref.read(selectedSubjectIdProvider.notifier).state =
            _webSubjects.isNotEmpty ? _webSubjects.first.id : null;
      }
      await refresh();
      return;
    }

    await _db.deleteSubject(subjectId);
    await _files.deleteSubjectFolder(subjectId);
    final remaining = await _db.getSubjectsWithStats();
    if (ref.read(selectedSubjectIdProvider) == subjectId) {
      ref.read(selectedSubjectIdProvider.notifier).state =
          remaining.isNotEmpty ? remaining.first.id : null;
    }
    state = AsyncData(remaining);
  }
}
