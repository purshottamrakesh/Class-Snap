import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/database/db_helper.dart';
import '../../../core/database/models/slide_item.dart';
import '../../../core/storage/local_file_service.dart';
import '../../../core/study/study_streak_service.dart';
import '../../dashboard/providers/subjects_provider.dart';
import '../../ocr/services/ocr_queue_service.dart';

/// Family provider loading ordered lecture slides for a given [subjectId].
final slidesBySubjectProvider = AsyncNotifierProvider.family<
    SlidesBySubjectNotifier, List<SlideItem>, int>(
  SlidesBySubjectNotifier.new,
);

class SlidesBySubjectNotifier extends FamilyAsyncNotifier<List<SlideItem>, int> {
  final List<SlideItem> _webSlides = [];
  int _nextWebSlideId = 1;

  @override
  Future<List<SlideItem>> build(int arg) async {
    if (kIsWeb) {
      return List<SlideItem>.from(_webSlides);
    }
    return DbHelper.instance.getSlidesForSubject(arg);
  }

  void _syncWebStats() {
    if (!kIsWeb) return;
    final mastered = _webSlides
        .where((s) => s.revisionStatus == RevisionStatus.mastered)
        .length;
    ref.read(subjectsProvider.notifier).updateWebSlideStats(
          arg,
          slideCount: _webSlides.length,
          masteredCount: mastered,
        );
  }

  void replaceWebSlides(List<SlideItem> next) {
    _webSlides
      ..clear()
      ..addAll(next);
    var maxId = 0;
    for (final s in _webSlides) {
      if ((s.id ?? 0) > maxId) maxId = s.id!;
    }
    _nextWebSlideId = maxId + 1;
    state = AsyncData(List<SlideItem>.from(_webSlides));
    _syncWebStats();
  }

  Future<void> refresh() async {
    if (kIsWeb) {
      state = AsyncData(List<SlideItem>.from(_webSlides));
      _syncWebStats();
      return;
    }
    state = await AsyncValue.guard(() => DbHelper.instance.getSlidesForSubject(arg));
  }

  /// Saves a captured JPEG to `app_vault/subjects/sub_{id}/slides/` and appends
  /// it to SQLite with `sort_order = MAX + 1`.
  Future<SlideItem> addCapturedSlide(
    File rawPhoto, {
    String topicLabel = '',
    String noteText = '',
    String tags = '',
    String sourceUrl = '',
  }) async {
    final relPath = await LocalFileService.instance.saveSlideImage(
      subjectId: arg,
      sourceFile: rawPhoto,
    );
    final nextOrder = await DbHelper.instance.getNextSortOrder(arg);
    final safeSource = SlideItem.validateSourceUrl(sourceUrl) ?? '';
    final inserted = await DbHelper.instance.insertSlide(
      SlideItem(
        subjectId: arg,
        topicLabel: topicLabel.trim(),
        noteText: noteText.trim(),
        tags: SlideItem.sanitizeTags(tags),
        sourceUrl: safeSource,
        imageRelPath: relPath,
        sortOrder: nextOrder,
        capturedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await refresh();
    ref.invalidate(subjectsProvider);
    unawaited(StudyStreakService.instance.recordStudyActivity());
    OcrQueueService.instance.enqueueSlide(inserted, onIndexed: refresh);
    return inserted;
  }

  /// Imports image bytes seamlessly across Android, iOS (app_vault/ file + OCR),
  /// and Web (inline `data:image/...` URI).
  Future<SlideItem> addImportedImageBytes(
    Uint8List bytes, {
    String? fileName,
    String topicLabel = '',
    String noteText = '',
    String tags = '',
    String sourceUrl = '',
  }) async {
    if (kIsWeb) {
      return addWebImageBytes(
        bytes,
        fileName: fileName,
        topicLabel: topicLabel,
        noteText: noteText,
        tags: tags,
        sourceUrl: sourceUrl,
      );
    }
    final ext = (fileName != null && fileName.contains('.'))
        ? fileName.split('.').last
        : 'jpg';
    final cleanLabel = topicLabel.trim().isNotEmpty
        ? topicLabel.trim()
        : (fileName ?? '').replaceAll(RegExp(r'\.[^.]+$'), '').trim();
    final relPath = await LocalFileService.instance.saveSlideBytes(
      subjectId: arg,
      bytes: bytes,
      extension: ext,
    );
    final nextOrder = await DbHelper.instance.getNextSortOrder(arg);
    final safeSource = SlideItem.validateSourceUrl(sourceUrl) ?? '';
    final inserted = await DbHelper.instance.insertSlide(
      SlideItem(
        subjectId: arg,
        topicLabel: cleanLabel,
        noteText: noteText.trim(),
        tags: SlideItem.sanitizeTags(tags),
        sourceUrl: safeSource,
        imageRelPath: relPath,
        sortOrder: nextOrder,
        capturedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await refresh();
    ref.invalidate(subjectsProvider);
    unawaited(StudyStreakService.instance.recordStudyActivity());
    OcrQueueService.instance.enqueueSlide(inserted, onIndexed: refresh);
    return inserted;
  }

  /// Stores a Web session slide image (`blob:` or `data:image/` URI).
  Future<SlideItem> addWebSlide({
    required String imageUrl,
    String topicLabel = '',
    String noteText = '',
    String tags = '',
    String sourceUrl = '',
  }) async {
    final nextOrder = _webSlides.length;
    final safeSource = SlideItem.validateSourceUrl(sourceUrl) ?? '';
    final inserted = SlideItem(
      id: _nextWebSlideId++,
      subjectId: arg,
      topicLabel: topicLabel.trim().isEmpty
          ? 'Slide ${nextOrder + 1}'
          : topicLabel.trim(),
      noteText: noteText.trim(),
      tags: SlideItem.sanitizeTags(tags),
      sourceUrl: safeSource,
      imageRelPath: imageUrl,
      sortOrder: nextOrder,
      capturedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _webSlides.add(inserted);
    await refresh();
    unawaited(StudyStreakService.instance.recordStudyActivity());
    return inserted;
  }

  /// Imports image bytes directly on Web as a `data:image/...;base64,...` URI.
  Future<SlideItem> addWebImageBytes(
    Uint8List bytes, {
    String? fileName,
    String topicLabel = '',
    String noteText = '',
    String tags = '',
    String sourceUrl = '',
  }) async {
    final ext = (fileName?.split('.').last ?? 'png').toLowerCase();
    final mime = switch (ext) {
      'png' => 'image/png',
      'webp' => 'image/webp',
      'gif' => 'image/gif',
      _ => 'image/jpeg',
    };
    final dataUri = 'data:$mime;base64,${base64Encode(bytes)}';
    final cleanLabel = topicLabel.trim().isNotEmpty
        ? topicLabel.trim()
        : (fileName ?? '').replaceAll(RegExp(r'\.[^.]+$'), '');
    return addWebSlide(
      imageUrl: dataUri,
      topicLabel: cleanLabel,
      noteText: noteText,
      tags: tags,
      sourceUrl: sourceUrl,
    );
  }

  /// Optimistically reorders slides in memory and persists via atomic SQLite batch.
  Future<void> reorder(int oldIndex, int newIndex) async {
    final current = List<SlideItem>.from(state.valueOrNull ?? []);
    if (oldIndex < 0 || oldIndex >= current.length) return;
    if (newIndex > oldIndex) newIndex -= 1;
    if (newIndex < 0 || newIndex >= current.length) return;

    final moved = current.removeAt(oldIndex);
    current.insert(newIndex, moved);

    final reindexed = [
      for (var i = 0; i < current.length; i++) current[i].copyWith(sortOrder: i),
    ];

    state = AsyncData(reindexed);
    if (kIsWeb) {
      _webSlides
        ..clear()
        ..addAll(reindexed);
      return;
    }
    await DbHelper.instance.batchUpdateSortOrder(reindexed);
  }

  Future<void> updateTopicLabel(SlideItem slide, String topicLabel) async {
    if (kIsWeb) {
      final idx = _webSlides.indexWhere((s) => s.id == slide.id);
      if (idx != -1) {
        _webSlides[idx] =
            _webSlides[idx].copyWith(topicLabel: topicLabel.trim());
      }
      await refresh();
      return;
    }
    await DbHelper.instance.updateSlide(slide.copyWith(topicLabel: topicLabel.trim()));
    await refresh();
  }

  Future<void> updateNoteText(SlideItem slide, String noteText) async {
    if (kIsWeb) {
      final idx = _webSlides.indexWhere((s) => s.id == slide.id);
      if (idx != -1) {
        _webSlides[idx] = _webSlides[idx].copyWith(noteText: noteText.trim());
      }
      await refresh();
      return;
    }
    await DbHelper.instance.updateSlide(slide.copyWith(noteText: noteText.trim()));
    await refresh();
  }

  Future<void> updateTopicAndNote(
    SlideItem slide, {
    required String topicLabel,
    required String noteText,
    String? tags,
    String? sourceUrl,
  }) async {
    final safeSource = sourceUrl != null
        ? (SlideItem.validateSourceUrl(sourceUrl) ?? slide.sourceUrl)
        : slide.sourceUrl;
    final updated = slide.copyWith(
      topicLabel: topicLabel.trim(),
      noteText: noteText.trim(),
      tags: tags != null ? SlideItem.sanitizeTags(tags) : slide.tags,
      sourceUrl: safeSource,
    );
    if (kIsWeb) {
      final idx = _webSlides.indexWhere((s) => s.id == slide.id);
      if (idx != -1) _webSlides[idx] = updated;
      await refresh();
      return;
    }
    await DbHelper.instance.updateSlide(updated);
    await refresh();
  }

  /// Saves user-edited OCR text for [slide] and marks OCR status complete.
  Future<void> updateOcrText(SlideItem slide, String ocrText) async {
    final clean = ocrText.trim();
    if (kIsWeb) {
      final idx = _webSlides.indexWhere((s) => s.id == slide.id);
      if (idx != -1) {
        _webSlides[idx] = _webSlides[idx].copyWith(
          ocrText: clean,
          ocrStatus: OcrStatus.complete,
        );
      }
      await refresh();
      return;
    }
    if (slide.id == null) return;
    await DbHelper.instance.updateSlideOcr(
      slideId: slide.id!,
      ocrText: clean,
      status: OcrStatus.complete,
    );
    await refresh();
  }

  /// Runs on-device ML Kit OCR immediately on [slide] and refreshes listeners.
  Future<({String ocrText, OcrStatus status})> runSlideOcrNow(
    SlideItem slide,
  ) async {
    if (kIsWeb ||
        slide.id == null ||
        !OcrQueueService.instance.isSupportedPlatform) {
      return (ocrText: slide.ocrText, status: slide.ocrStatus);
    }
    final result = await OcrQueueService.instance.processSlideNow(slide);
    await refresh();
    return result;
  }

  /// Replaces [slide]'s image bytes (e.g. after offline crop/90° rotation),
  /// clears Flutter's image cache, deletes the superseded vault file, and
  /// re-queues OCR indexing on native platforms.
  Future<SlideItem> replaceSlideImageBytes(
    SlideItem slide,
    Uint8List bytes, {
    String extension = 'png',
  }) async {
    final cleanExt = extension.replaceAll('.', '').toLowerCase();
    final safeExt = cleanExt.isEmpty ? 'png' : cleanExt;

    if (kIsWeb) {
      final mime = switch (safeExt) {
        'jpg' || 'jpeg' => 'image/jpeg',
        'webp' => 'image/webp',
        'gif' => 'image/gif',
        _ => 'image/png',
      };
      final dataUri = 'data:$mime;base64,${base64Encode(bytes)}';
      final idx = _webSlides.indexWhere((s) => s.id == slide.id);
      final updated = (idx != -1 ? _webSlides[idx] : slide).copyWith(
        imageRelPath: dataUri,
        ocrText: '',
        ocrStatus: OcrStatus.pending,
      );
      if (idx != -1) {
        _webSlides[idx] = updated;
      }
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      await refresh();
      return updated;
    }

    final oldRelPath = slide.imageRelPath;
    final newRelPath = await LocalFileService.instance.saveSlideBytes(
      subjectId: arg,
      bytes: bytes,
      extension: safeExt,
    );
    final updated = slide.copyWith(
      imageRelPath: newRelPath,
      ocrText: '',
      ocrStatus: OcrStatus.pending,
    );
    await DbHelper.instance.updateSlide(updated);
    if (updated.id != null) {
      await DbHelper.instance.updateSlideOcr(
        slideId: updated.id!,
        ocrText: '',
        status: OcrStatus.pending,
      );
    }
    if (oldRelPath.isNotEmpty &&
        oldRelPath != newRelPath &&
        !oldRelPath.startsWith('demo://') &&
        !oldRelPath.startsWith('data:') &&
        !oldRelPath.startsWith('blob:')) {
      await LocalFileService.instance.deleteRelativeFile(oldRelPath);
    }
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    await refresh();
    ref.invalidate(subjectsProvider);
    if (updated.id != null) {
      OcrQueueService.instance.enqueueSlide(updated, onIndexed: refresh);
    }
    return updated;
  }

  Future<void> attachAudioMemo(SlideItem slide, String audioRelPath) async {
    if (!kIsWeb &&
        slide.audioRelPath != null &&
        slide.audioRelPath != audioRelPath &&
        !slide.audioRelPath!.startsWith('demo://')) {
      await LocalFileService.instance.deleteRelativeFile(slide.audioRelPath);
    }

    if (kIsWeb) {
      final idx = _webSlides.indexWhere((s) => s.id == slide.id);
      if (idx != -1) {
        _webSlides[idx] = _webSlides[idx].copyWith(audioRelPath: audioRelPath);
      }
      await refresh();
      return;
    }
    await DbHelper.instance.updateSlide(slide.copyWith(audioRelPath: audioRelPath));
    await refresh();
  }

  Future<void> removeAudioMemo(SlideItem slide) async {
    if (!kIsWeb &&
        slide.audioRelPath != null &&
        !slide.audioRelPath!.startsWith('demo://') &&
        !slide.audioRelPath!.startsWith('blob:')) {
      await LocalFileService.instance.deleteRelativeFile(slide.audioRelPath);
    }

    if (kIsWeb) {
      final idx = _webSlides.indexWhere((s) => s.id == slide.id);
      if (idx != -1) {
        _webSlides[idx] = _webSlides[idx].copyWith(clearAudio: true);
      }
      await refresh();
      return;
    }
    await DbHelper.instance.updateSlide(slide.copyWith(clearAudio: true));
    await refresh();
  }

  Future<void> setRevisionStatus(SlideItem slide, RevisionStatus status) async {
    if (kIsWeb) {
      final idx = _webSlides.indexWhere((s) => s.id == slide.id);
      if (idx != -1) {
        _webSlides[idx] = _webSlides[idx].copyWith(revisionStatus: status);
      }
      await refresh();
      unawaited(StudyStreakService.instance.recordStudyActivity());
      return;
    }
    await DbHelper.instance.updateSlide(slide.copyWith(revisionStatus: status));
    await refresh();
    ref.invalidate(subjectsProvider);
    unawaited(StudyStreakService.instance.recordStudyActivity());
  }

  Future<void> deleteSlide(SlideItem slide) async {
    await deleteSlides([slide]);
  }

  /// Batch-deletes multiple slides along with their vaulted image and voice files.
  Future<void> deleteSlides(List<SlideItem> slides) async {
    final ids = slides.map((s) => s.id).whereType<int>().toSet();
    if (ids.isEmpty) return;
    if (kIsWeb) {
      _webSlides.removeWhere((s) => s.id != null && ids.contains(s.id));
      await refresh();
      return;
    }
    await DbHelper.instance.deleteSlides(ids.toList(), subjectId: arg);
    for (final slide in slides) {
      if (slide.id == null || !ids.contains(slide.id)) continue;
      await LocalFileService.instance.deleteRelativeFile(slide.imageRelPath);
      await LocalFileService.instance.deleteRelativeFile(slide.audioRelPath);
    }
    await refresh();
    ref.invalidate(subjectsProvider);
  }
}
