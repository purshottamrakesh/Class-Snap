import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/models/note_item.dart';
import '../../../core/database/models/slide_item.dart';
import '../../../core/database/models/subject.dart';
import '../../../core/security/safe_error_formatter.dart';
import '../../../core/database/models/timetable_slot.dart';
import '../../../core/permissions/permissions_sheet.dart';
import '../../../core/platform/platform_bridge.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/updates/app_update_service.dart';
import '../../../core/updates/app_update_sheet.dart';
import '../../assistant/providers/assistant_provider.dart';
import '../../assistant/services/rag_engine.dart';
import '../../dashboard/providers/subjects_provider.dart';
import '../../folder_detail/providers/slides_provider.dart';
import '../../ocr/services/ocr_queue_service.dart';
import '../../timetable/providers/timetable_provider.dart';
import '../services/pdf_export_service.dart';
import '../services/zip_backup_service.dart';

enum _BusyAction { none, exportPdf, exportZip, restoreZip }

/// Modal sheet for Phase 3 Portability & v1.3.0 Device Backup/Resume:
/// - 1-Tap Subject Notes & Slides-to-PDF Export
/// - 1-Tap Auto-Saved Offline Backup (.zip to Downloads/ClassSnap/ + Share)
/// - Previewed, Zip-Slip/Zip-Bomb-verified Replace or Merge Restore + Full Resume
class PortabilitySheet extends ConsumerStatefulWidget {
  const PortabilitySheet({super.key, this.initialSubjectId});

  final int? initialSubjectId;

  static Future<void> show(
    BuildContext context, {
    int? initialSubjectId,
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
      builder: (_) => PortabilitySheet(initialSubjectId: initialSubjectId),
    );
  }

  @override
  ConsumerState<PortabilitySheet> createState() => _PortabilitySheetState();
}

class _PortabilitySheetState extends ConsumerState<PortabilitySheet> {
  _BusyAction _busy = _BusyAction.none;
  int? _selectedSubjectId;
  String? _statusMessage;
  bool _statusIsError = false;
  BackupMetadata? _latestExportedMeta;

  @override
  void initState() {
    super.initState();
    _selectedSubjectId = widget.initialSubjectId;
    unawaited(ZipBackupService.loadLastBackupMetadata());
  }

  Future<Map<String, dynamic>> _buildWebDatabaseSnapshot() async {
    final subjects = ref.read(subjectsProvider).valueOrNull ?? const <Subject>[];
    final timetable = ref.read(timetableProvider).valueOrNull ?? const [];

    final subjectRows = <Map<String, dynamic>>[];
    final slideRows = <Map<String, dynamic>>[];
    final noteRows = <Map<String, dynamic>>[];
    final chunkRows = <Map<String, dynamic>>[];
    final chatRows = <Map<String, dynamic>>[];
    var nextChunkId = 1;
    var nextChatId = 1;

    for (final s in subjects) {
      if (s.id == null) continue;
      subjectRows.add(s.toMap().map((k, v) => MapEntry(k, v)));

      final slides = await ref.read(slidesBySubjectProvider(s.id!).future);
      for (final slide in slides) {
        if (slide.id == null) continue;
        slideRows.add(slide.toMap().map((k, v) => MapEntry(k, v)));
      }

      final notes = await ref.read(notesBySubjectProvider(s.id!).future);
      for (final note in notes) {
        if (note.id == null) continue;
        noteRows.add(<String, dynamic>{
          'id': note.id,
          ...note.toMap(),
        });
        final parts = RagEngine.chunkText(note.content);
        for (var idx = 0; idx < parts.length; idx++) {
          chunkRows.add(<String, dynamic>{
            'id': nextChunkId++,
            'note_id': note.id,
            'subject_id': s.id,
            'chunk_index': idx,
            'page_number': 1,
            'content': parts[idx],
          });
        }
      }

      final chats = await ref.read(chatHistoryProvider(s.id!).future);
      for (final msg in chats) {
        chatRows.add(<String, dynamic>{
          'id': msg.id ?? nextChatId++,
          ...msg.toMap(),
        });
      }
    }

    final timetableRows = timetable
        .where((slot) => slot.id != null)
        .map((slot) => <String, dynamic>{
              'id': slot.id,
              ...slot.toInsertMap(),
            })
        .toList();

    return {
      'subjects': subjectRows,
      'timetable': timetableRows,
      'slides': slideRows,
      'notes': noteRows,
      'note_chunks': chunkRows,
      'chat_messages': chatRows,
    };
  }

  Future<void> _applyWebRestorePackage(
    DecodedBackupPackage package,
    RestoreMode mode,
  ) async {
    final currentSubjects =
        mode == RestoreMode.merge
            ? (ref.read(subjectsProvider).valueOrNull ?? const <Subject>[])
            : const <Subject>[];

    final rawSubjects = package.database['subjects'] ?? const [];
    final rawSlides = package.database['slides'] ?? const [];
    final rawNotes = package.database['notes'] ?? const [];
    final rawChunks = package.database['note_chunks'] ?? const [];
    final rawChats = package.database['chat_messages'] ?? const [];
    final rawTimetable = package.database['timetable'] ?? const [];

    if (mode == RestoreMode.replace || currentSubjects.isEmpty) {
      final slidesBySubject = <int, List<SlideItem>>{};
      for (final row in rawSlides) {
        final slide = SlideItem.fromMap(row);
        slidesBySubject.putIfAbsent(slide.subjectId, () => []).add(slide);
      }

      final noteTitles = <int, String>{};
      final noteSourceTypes = <int, NoteSourceType>{};
      final notesBySubject = <int, List<NoteItem>>{};
      for (final row in rawNotes) {
        final note = NoteItem.fromMap(row);
        if (note.id != null) {
          noteTitles[note.id!] = note.title;
          noteSourceTypes[note.id!] = note.sourceType;
        }
        notesBySubject.putIfAbsent(note.subjectId, () => []).add(note);
      }

      final chunksBySubject = <int, List<NoteChunk>>{};
      for (final row in rawChunks) {
        final enriched = Map<String, Object?>.from(row);
        final noteId = row['note_id'] as int;
        enriched['note_title'] = noteTitles[noteId] ?? 'Course Note';
        enriched['source_type'] =
            (noteSourceTypes[noteId] ?? NoteSourceType.text).code;
        final chunk = NoteChunk.fromMap(enriched);
        chunksBySubject.putIfAbsent(chunk.subjectId, () => []).add(chunk);
      }

      final chatsBySubject = <int, List<ChatMessage>>{};
      for (final row in rawChats) {
        final msg = ChatMessage.fromMap(row);
        chatsBySubject.putIfAbsent(msg.subjectId, () => []).add(msg);
      }

      final subjects = rawSubjects.map((row) {
        final base = Subject.fromMap(row);
        final subSlides = slidesBySubject[base.id] ?? const <SlideItem>[];
        final mastered = subSlides
            .where((s) => s.revisionStatus == RevisionStatus.mastered)
            .length;
        return base.copyWith(
          slideCount: subSlides.length,
          masteredCount: mastered,
        );
      }).toList();

      final slots = rawTimetable.map(TimetableSlot.fromMap).toList();

      ref.read(subjectsProvider.notifier).replaceWebSubjects(subjects);
      ref.read(timetableProvider.notifier).replaceWebSlots(slots);

      for (final sub in subjects) {
        final sid = sub.id;
        if (sid == null) continue;
        final subSlides = slidesBySubject[sid] ?? const <SlideItem>[];
        final subNotes = notesBySubject[sid] ?? const <NoteItem>[];
        var subChunks = chunksBySubject[sid] ?? const <NoteChunk>[];
        if (subChunks.isEmpty && subNotes.isNotEmpty) {
          subChunks = [
            for (final note in subNotes)
              for (final entry in RagEngine.chunkText(note.content).asMap().entries)
                NoteChunk(
                  id: (note.id ?? 0) * 100 + entry.key + 1,
                  noteId: note.id ?? 0,
                  subjectId: sid,
                  noteTitle: note.title,
                  sourceType: note.sourceType,
                  chunkIndex: entry.key,
                  content: entry.value,
                ),
          ];
        }
        ref.read(slidesBySubjectProvider(sid).notifier).replaceWebSlides(subSlides);
        ref
            .read(notesBySubjectProvider(sid).notifier)
            .replaceWebNotesAndChunks(subNotes, subChunks);
        ref
            .read(chatHistoryProvider(sid).notifier)
            .replaceWebMessages(chatsBySubject[sid] ?? const []);
      }
      return;
    }

    // Web merge mode
    var nextSubId = currentSubjects.fold<int>(
            0, (m, s) => (s.id ?? 0) > m ? s.id! : m) +
        1;
    final mergedSubjects = List<Subject>.from(currentSubjects);
    final subjectIdMap = <int, int>{};

    for (final row in rawSubjects) {
      final sub = Subject.fromMap(row);
      final oldId = sub.id ?? 0;
      final existing = mergedSubjects
          .where((e) =>
              e.name.trim().toLowerCase() == sub.name.trim().toLowerCase() &&
              e.createdAt == sub.createdAt)
          .firstOrNull;
      if (existing?.id != null) {
        subjectIdMap[oldId] = existing!.id!;
      } else {
        final assigned = nextSubId++;
        subjectIdMap[oldId] = assigned;
        mergedSubjects.add(sub.copyWith(id: assigned));
      }
    }

    ref.read(subjectsProvider.notifier).replaceWebSubjects(mergedSubjects);

    for (final newSid in subjectIdMap.values.toSet()) {
      final existingSlides =
          await ref.read(slidesBySubjectProvider(newSid).future);
      final mergedSlides = List<SlideItem>.from(existingSlides);
      var maxSlideId =
          mergedSlides.fold<int>(0, (m, s) => (s.id ?? 0) > m ? s.id! : m);

      for (final row in rawSlides) {
        final s = SlideItem.fromMap(row);
        if (subjectIdMap[s.subjectId] != newSid) continue;
        final dup = mergedSlides.any((e) =>
            e.capturedAt == s.capturedAt &&
            e.topicLabel.trim() == s.topicLabel.trim());
        if (!dup) {
          maxSlideId += 1;
          mergedSlides.add(
            s.copyWith(
              id: maxSlideId,
              subjectId: newSid,
              sortOrder: mergedSlides.length,
            ),
          );
        }
      }
      ref.read(slidesBySubjectProvider(newSid).notifier).replaceWebSlides(mergedSlides);
    }
  }

  Future<void> _exportSubjectPdf(Subject? subject) async {
    if (_busy != _BusyAction.none || subject?.id == null) return;
    setState(() {
      _busy = _BusyAction.exportPdf;
      _statusMessage = null;
      _statusIsError = false;
    });
    HapticFeedback.selectionClick();

    try {
      final slides = await ref.read(slidesBySubjectProvider(subject!.id!).future);
      List<NoteItem> notes = const [];
      try {
        notes = await ref.read(notesBySubjectProvider(subject.id!).future);
      } catch (_) {
        notes = const [];
      }

      if (slides.isEmpty && notes.isEmpty) {
        if (!mounted) return;
        setState(() {
          _busy = _BusyAction.none;
          _statusMessage =
              'No slides or notes found in "${subject.name}" yet.';
          _statusIsError = true;
        });
        return;
      }

      final bytes = await PdfExportService.buildSubjectPdfBytes(
        subject: subject,
        slides: slides,
        notes: notes,
      );
      final fileName = PdfExportService.sanitizeFileName(
        '${subject.name}_notes',
        extension: 'pdf',
      );
      final savedUri = await PdfExportService.saveExportBytes(
        bytes: bytes,
        fileName: fileName,
        mimeType: 'application/pdf',
        dialogTitle: 'Export Subject Notes (.pdf)',
      );
      if (!mounted) return;
      setState(() {
        _busy = _BusyAction.none;
        _statusIsError = false;
        _statusMessage = savedUri == null
            ? 'PDF export canceled.'
            : 'Saved $fileName (${(bytes.length / 1024).toStringAsFixed(0)} KB).';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = _BusyAction.none;
        _statusIsError = true;
        _statusMessage = SafeErrorFormatter.format(
          e,
          fallback: 'PDF export failed. Please try again.',
        );
      });
    }
  }

  Future<void> _exportZipBackup() async {
    if (_busy != _BusyAction.none) return;
    setState(() {
      _busy = _BusyAction.exportZip;
      _statusMessage = null;
      _statusIsError = false;
      _latestExportedMeta = null;
    });
    HapticFeedback.mediumImpact();

    try {
      final meta = await ZipBackupService.exportVaultZip(
        webDatabaseBuilder: kIsWeb ? _buildWebDatabaseSnapshot : null,
      );
      if (!mounted) return;
      setState(() {
        _busy = _BusyAction.none;
        _statusIsError = false;
        _latestExportedMeta = meta;
        _statusMessage = meta == null
            ? 'Backup export canceled.'
            : 'Saved to ${meta.displayPath} (${(meta.zipBytesLength / 1024).toStringAsFixed(0)} KB · ${meta.assetCount} files). BYOK keys excluded.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = _BusyAction.none;
        _statusIsError = true;
        _statusMessage = SafeErrorFormatter.format(
          e,
          fallback: 'Backup export failed. Please check available storage and try again.',
        );
      });
    }
  }

  Future<void> _shareExportedBackup(BackupMetadata meta) async {
    final path = meta.localSharePath;
    if (path == null) return;
    HapticFeedback.selectionClick();
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      final shared = await PlatformBridge.shareFile(
        path: path,
        mimeType: 'application/zip',
        title: 'Save or Share Class Snap Backup',
        text: 'Class Snap offline vault backup (${meta.fileName})',
      );
      if (shared) return;
    }
    if (!kIsWeb) {
      final bytes = await File(path).readAsBytes();
      await FilePicker.saveFile(
        fileName: meta.fileName,
        bytes: bytes,
        mimeType: 'application/zip',
        dialogTitle: 'Save Backup Copy (.zip)',
      );
    }
  }

  Future<void> _pickPreviewAndRestoreZip() async {
    if (_busy != _BusyAction.none) return;

    setState(() {
      _busy = _BusyAction.restoreZip;
      _statusMessage = null;
      _statusIsError = false;
      _latestExportedMeta = null;
    });
    HapticFeedback.mediumImpact();

    InspectedBackupSession? session;
    try {
      session = await ZipBackupService.pickAndInspectBackupZip();
      if (!mounted) {
        await session?.cleanup();
        return;
      }
      if (session == null) {
        setState(() {
          _busy = _BusyAction.none;
          _statusMessage = 'Restore canceled.';
          _statusIsError = false;
        });
        return;
      }

      final hasExistingSubjects =
          (ref.read(subjectsProvider).valueOrNull ?? const []).isNotEmpty;
      final mode = await _showBackupPreviewDialog(
        session,
        hasExistingSubjects: hasExistingSubjects,
      );
      if (mode == null || !mounted) {
        await session.cleanup();
        setState(() {
          _busy = _BusyAction.none;
          _statusMessage = 'Restore canceled.';
          _statusIsError = false;
        });
        return;
      }

      final result = await ZipBackupService.applyInspectedBackup(
        session,
        mode: mode,
        onWebRestore: kIsWeb ? _applyWebRestorePackage : null,
      );
      session = null; // already cleaned inside applyInspectedBackup

      if (!mounted) return;
      if (!kIsWeb) {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        ref.read(selectedSubjectIdProvider.notifier).state = null;
        ref.invalidate(subjectsProvider);
        ref.invalidate(timetableProvider);
        ref.invalidate(slidesBySubjectProvider);
        ref.invalidate(notesBySubjectProvider);
        ref.invalidate(chatHistoryProvider);
        unawaited(OcrQueueService.instance.resumePending());
        unawaited(ref.read(timetableProvider.notifier).refreshReminders());
      }

      setState(() {
        _busy = _BusyAction.none;
        _statusIsError = false;
        _statusMessage = mode == RestoreMode.merge
            ? 'Merged +${result.subjects} subjects, +${result.slides} slides, +${result.notes} notes (${result.files} files).'
            : 'Restored ${result.subjects} subjects, ${result.slides} slides, ${result.notes} notes (${result.files} files).';
      });
    } catch (e) {
      await session?.cleanup();
      if (!mounted) return;
      setState(() {
        _busy = _BusyAction.none;
        _statusIsError = true;
        _statusMessage = 'Restore blocked: ${SafeErrorFormatter.format(e, fallback: 'Backup file could not be verified.')}';
      });
    }
  }

  Future<RestoreMode?> _showBackupPreviewDialog(
    InspectedBackupSession session, {
    required bool hasExistingSubjects,
  }) {
    final names = session.subjectNames;
    final previewNames = names.take(6).join(', ') +
        (names.length > 6 ? ' +${names.length - 6} more' : '');

    return showDialog<RestoreMode>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Verified Backup Ready'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Exported: ${session.exportedAtLabel}',
              style: AppTypography.tabular(
                Theme.of(ctx).textTheme.bodySmall,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '${session.subjectCount} Subjects · ${session.slideCount} Slides · ${session.noteCount} Notes · ${session.vaultFileCount} Media Files',
              style: AppTypography.tabular(
                Theme.of(ctx)
                    .textTheme
                    .bodyMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            if (previewNames.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                'Folders: $previewNames',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 12),
            Text(
              hasExistingSubjects
                  ? 'Choose Merge to keep your current slides and add everything from this backup, or Replace to wipe and load this backup.'
                  : 'All Zip-Slip, Zip-Bomb, and schema security checks passed. Your BYOK keys stay untouched.',
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          if (hasExistingSubjects)
            OutlinedButton(
              onPressed: () => Navigator.pop(ctx, RestoreMode.replace),
              child: const Text('Replace All'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(
              ctx,
              hasExistingSubjects ? RestoreMode.merge : RestoreMode.replace,
            ),
            child: Text(hasExistingSubjects ? 'Merge (Safe)' : 'Restore Vault'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final elev = isDark ? AppColors.darkSurfaceElevated : AppColors.lightCanvas;
    final primary =
        isDark ? AppColors.darkTextPrimary : AppColors.lightTextPrimary;
    final muted =
        isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted;

    final subjects = ref.watch(subjectsProvider).valueOrNull ?? const <Subject>[];
    final Subject? targetSubject = subjects.isEmpty
        ? null
        : subjects.firstWhere(
            (s) => s.id == _selectedSubjectId,
            orElse: () => subjects.first,
          );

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
                    color: AppColors.mint.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(
                      color: AppColors.mint.withValues(alpha: 0.35),
                    ),
                  ),
                  child: const Icon(
                    Icons.inventory_2_rounded,
                    color: AppColors.mint,
                    size: 19,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Portability & Offline Backup',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      Text(
                        'Auto-saved to Downloads/ClassSnap · Hardened ZIP · PDF',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),

            ValueListenableBuilder<BackupMetadata?>(
              valueListenable: ZipBackupService.lastBackupMetadata,
              builder: (context, lastMeta, _) {
                if (lastMeta == null) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.mint.withValues(alpha: 0.08),
                      borderRadius:
                          BorderRadius.circular(AppTheme.innerTileRadius),
                      border: Border.all(
                        color: AppColors.mint.withValues(alpha: 0.28),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.history_rounded,
                          size: 16,
                          color: AppColors.mint,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Last backup: ${lastMeta.formattedWhen} · ${lastMeta.displayPath}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.tabular(
                              Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(color: primary),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),

            // Security callout pill
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: elev,
                borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
                border: Border.all(color: border),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.verified_user_rounded,
                    size: 16,
                    color: AppColors.mint,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'BYOK API keys stay in Android Keystore / iOS Keychain and are never exported.',
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: muted),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            // Card 1: 1-Tap Notes & Slides-to-PDF Export
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: elev,
                borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
                border: Border.all(color: border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.picture_as_pdf_rounded,
                        color: AppColors.amber,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '1-Tap Notes & Slides to PDF',
                          style: Theme.of(context).textTheme.titleSmall?.copyWith(
                                color: primary,
                                fontWeight: FontWeight.w700,
                              ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (subjects.isNotEmpty)
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final dropdown = DropdownButtonFormField<int>(
                          initialValue: targetSubject?.id,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            isDense: true,
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                          ),
                          items: subjects
                              .where((s) => s.id != null)
                              .map(
                                (s) => DropdownMenuItem<int>(
                                  value: s.id,
                                  child: Text(
                                    s.name,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              )
                              .toList(),
                          onChanged: _busy == _BusyAction.none
                              ? (id) => setState(() => _selectedSubjectId = id)
                              : null,
                        );
                        final exportBtn = FilledButton.icon(
                          onPressed: _busy == _BusyAction.none
                              ? () => _exportSubjectPdf(targetSubject)
                              : null,
                          icon: _busy == _BusyAction.exportPdf
                              ? const SizedBox(
                                  width: 15,
                                  height: 15,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.download_rounded, size: 17),
                          label: const Text('Export PDF'),
                        );

                        if (constraints.maxWidth < 400) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              dropdown,
                              const SizedBox(height: 10),
                              exportBtn,
                            ],
                          );
                        }
                        return Row(
                          children: [
                            Expanded(child: dropdown),
                            const SizedBox(width: 10),
                            exportBtn,
                          ],
                        );
                      },
                    )
                  else
                    Text(
                      'Create a subject and snap slides first to generate a study PDF.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // Card 2: Offline ZIP Backup & Previewed Restore
            Row(
              children: [
                Expanded(
                  child: _PortabilityActionCard(
                    title: 'Export Vault (.zip)',
                    subtitle: 'Auto-saves to Downloads',
                    icon: Icons.archive_rounded,
                    accent: AppColors.mint,
                    busy: _busy == _BusyAction.exportZip,
                    disabled: _busy != _BusyAction.none,
                    onTap: _exportZipBackup,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _PortabilityActionCard(
                    title: 'Restore (.zip)',
                    subtitle: 'Preview, Merge or Replace',
                    icon: Icons.unarchive_rounded,
                    accent: AppColors.indigo,
                    busy: _busy == _BusyAction.restoreZip,
                    disabled: _busy != _BusyAction.none,
                    onTap: _pickPreviewAndRestoreZip,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Card 3: App Version & GitHub Releases Update Checker
            InkWell(
              borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
              onTap: _busy == _BusyAction.none
                  ? () => AppUpdateSheet.show(context)
                  : null,
              child: Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                decoration: BoxDecoration(
                  color: elev,
                  borderRadius:
                      BorderRadius.circular(AppTheme.innerTileRadius),
                  border: Border.all(color: border),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.system_update_rounded,
                      size: 18,
                      color: AppColors.cyan,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Check App Updates (v${AppUpdateService.currentVersion})',
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context)
                            .textTheme
                            .titleSmall
                            ?.copyWith(color: primary),
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: muted,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            InkWell(
              borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
              onTap: _busy == _BusyAction.none
                  ? () => PermissionsSheet.show(context)
                  : null,
              child: Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                decoration: BoxDecoration(
                  color: elev,
                  borderRadius:
                      BorderRadius.circular(AppTheme.innerTileRadius),
                  border: Border.all(color: border),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.verified_user_rounded,
                      size: 18,
                      color: AppColors.indigo,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Device Permissions (Camera, Mic, Storage, Alerts)',
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context)
                            .textTheme
                            .titleSmall
                            ?.copyWith(color: primary),
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: muted,
                    ),
                  ],
                ),
              ),
            ),

            if (_statusMessage != null) ...[
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: (_statusIsError ? AppColors.coral : AppColors.mint)
                      .withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
                  border: Border.all(
                    color: (_statusIsError ? AppColors.coral : AppColors.mint)
                        .withValues(alpha: 0.4),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _statusMessage!,
                      style: AppTypography.tabular(
                        Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: _statusIsError
                                  ? AppColors.coral
                                  : AppColors.mint,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                    if (_latestExportedMeta?.localSharePath != null) ...[
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: () =>
                            _shareExportedBackup(_latestExportedMeta!),
                        icon: const Icon(Icons.share_rounded, size: 16),
                        label: const Text('Share / Save to Drive'),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PortabilityActionCard extends StatelessWidget {
  const _PortabilityActionCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.accent,
    required this.busy,
    required this.disabled,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Color accent;
  final bool busy;
  final bool disabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final elev = isDark ? AppColors.darkSurfaceElevated : AppColors.lightCanvas;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final primary =
        isDark ? AppColors.darkTextPrimary : AppColors.lightTextPrimary;

    return SpringTactile(
      onTap: disabled ? null : onTap,
      focusBorderRadius: AppTheme.innerTileRadius,
      child: AnimatedOpacity(
        duration: AppMotion.hoverTransition,
        opacity: disabled && !busy ? 0.55 : 1.0,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: elev,
            borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
            border: Border.all(color: border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: busy
                        ? Padding(
                            padding: const EdgeInsets.all(8),
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: accent,
                            ),
                          )
                        : Icon(icon, color: accent, size: 18),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                title,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      color: primary,
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
