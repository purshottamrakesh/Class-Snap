import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/database/db_helper.dart';
import '../../../core/database/models/slide_item.dart';
import '../../../core/permissions/permission_service.dart';
import '../../../core/platform/platform_bridge.dart';
import '../../../core/security/safe_error_formatter.dart';
import '../../../core/storage/local_file_service.dart';
import '../../../core/study/study_streak_service.dart';
import 'pdf_export_service.dart';
import 'zip_stream_helper_stub.dart'
    if (dart.library.io) 'zip_stream_helper_io.dart';

enum RestoreMode { replace, merge }

class DecodedBackupPackage {
  const DecodedBackupPackage({
    required this.manifest,
    required this.database,
    required this.vaultFiles,
  });

  final Map<String, dynamic> manifest;
  final Map<String, List<Map<String, dynamic>>> database;
  final Map<String, Uint8List> vaultFiles;

  int get subjectCount => database['subjects']?.length ?? 0;
  int get slideCount => database['slides']?.length ?? 0;
  int get noteCount => database['notes']?.length ?? 0;
  int get vaultFileCount => vaultFiles.length;
}

class InspectedBackupSession {
  const InspectedBackupSession({
    required this.manifest,
    required this.database,
    required this.vaultFileCount,
    this.stagedDirPath,
    this.vaultFiles = const {},
  });

  final Map<String, dynamic> manifest;
  final Map<String, List<Map<String, dynamic>>> database;
  final int vaultFileCount;
  final String? stagedDirPath;
  final Map<String, Uint8List> vaultFiles;

  int get subjectCount => database['subjects']?.length ?? 0;
  int get slideCount => database['slides']?.length ?? 0;
  int get noteCount => database['notes']?.length ?? 0;

  List<String> get subjectNames => [
        for (final row in database['subjects'] ?? const [])
          if ((row['name'] as String?)?.trim().isNotEmpty ?? false)
            (row['name'] as String).trim(),
      ];

  String get exportedAtLabel {
    final raw = manifest['exportedAt'] as String?;
    if (raw == null || raw.isEmpty) return 'Unknown date';
    final dt = DateTime.tryParse(raw)?.toLocal();
    if (dt == null) return raw;
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$y-$m-$d $hh:$mm';
  }

  Future<void> cleanup() async {
    if (kIsWeb || stagedDirPath == null) return;
    try {
      final dir = Directory(stagedDirPath!);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {}
  }
}

@immutable
class BackupMetadata {
  const BackupMetadata({
    required this.exportedAtIso,
    required this.fileName,
    required this.displayPath,
    required this.zipBytesLength,
    required this.assetCount,
    this.localSharePath,
  });

  final String exportedAtIso;
  final String fileName;
  final String displayPath;
  final int zipBytesLength;
  final int assetCount;
  final String? localSharePath;

  String get formattedWhen {
    final dt = DateTime.tryParse(exportedAtIso)?.toLocal();
    if (dt == null) return exportedAtIso;
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$y-$m-$d $hh:$mm';
  }

  Map<String, dynamic> toJson() => {
        'exportedAtIso': exportedAtIso,
        'fileName': fileName,
        'displayPath': displayPath,
        'zipBytesLength': zipBytesLength,
        'assetCount': assetCount,
        'localSharePath': localSharePath,
      };

  factory BackupMetadata.fromJson(Map<String, dynamic> json) {
    return BackupMetadata(
      exportedAtIso: (json['exportedAtIso'] as String?) ?? '',
      fileName: (json['fileName'] as String?) ?? 'class_snap_vault.zip',
      displayPath: (json['displayPath'] as String?) ?? 'Downloads/ClassSnap',
      zipBytesLength: (json['zipBytesLength'] as int?) ?? 0,
      assetCount: (json['assetCount'] as int?) ?? 0,
      localSharePath: json['localSharePath'] as String?,
    );
  }
}

/// Hardened local `.zip` Vault Backup & Restore service.
///
/// Security guarantees:
/// - **Zero secret leakage:** BYOK keys stay isolated in Android Keystore and
///   are never included in `manifest.json` or `database.json`.
/// - **Zip-Slip defense:** Rejects `\`, leading `/`, drive prefixes (`C:`), NUL
///   bytes, `.`/`..` traversal segments, symbolic/hard links, and any target
///   escaping `app_vault/`.
/// - **Zip-Bomb defense:** Enforces compressed input cap, entry count cap,
///   per-entry cap, and running actual-decompressed byte ceiling.
/// - **Atomic restore & collision-free merge:** Validates everything before
///   staging files and executing an all-or-nothing SQLite transaction.
class ZipBackupService {
  ZipBackupService._();

  static const int currentFormatVersion = 1;
  static const int supportedSchemaVersion = 4;

  static const int defaultMaxZipInputBytes = 750 * 1024 * 1024; // 750 MB
  static const int defaultMaxJsonEntryBytes = 64 * 1024 * 1024; // 64 MB
  static const int defaultMaxEntryBytes = 150 * 1024 * 1024; // 150 MB
  static const int defaultMaxTotalUncompressedBytes = 1024 * 1024 * 1024; // 1 GB
  static const int defaultMaxArchiveEntries = 15000;

  static const _metaStorageKey = 'class_snap_last_backup_meta_v1';
  static const _storage = FlutterSecureStorage();
  static bool _metaLoaded = false;

  static final ValueNotifier<BackupMetadata?> lastBackupMetadata =
      ValueNotifier<BackupMetadata?>(null);

  static Future<void> loadLastBackupMetadata() async {
    if (_metaLoaded) return;
    _metaLoaded = true;
    if (kIsWeb) return;
    try {
      final raw = await _storage.read(key: _metaStorageKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        lastBackupMetadata.value = BackupMetadata.fromJson(decoded);
      }
    } catch (_) {}
  }

  static Future<void> _saveBackupMetadata(BackupMetadata meta) async {
    lastBackupMetadata.value = meta;
    if (kIsWeb) return;
    try {
      await _storage.write(
        key: _metaStorageKey,
        value: jsonEncode(meta.toJson()),
      );
    } catch (_) {}
  }

  /// Normalizes and validates an archive entry path against Zip-Slip patterns.
  static String normalizeAndValidateEntryPath(
    String rawPath, {
    bool allowDirectoryTrailingSlash = false,
  }) {
    if (rawPath.isEmpty) {
      throw const FormatException('Zip archive contains an empty entry path.');
    }
    if (rawPath.contains('\x00') ||
        RegExp(r'[\x00-\x1F\x7F]').hasMatch(rawPath)) {
      throw const FormatException('Zip archive path contains control chars.');
    }
    if (rawPath.contains('\\')) {
      throw FormatException(
        'Unsafe backslash path in archive rejected: $rawPath',
      );
    }
    if (rawPath.startsWith('/') || RegExp(r'^[a-zA-Z]:').hasMatch(rawPath)) {
      throw FormatException(
        'Absolute path in archive rejected (Zip-Slip guard): $rawPath',
      );
    }

    var trimmed = rawPath;
    if (allowDirectoryTrailingSlash && trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
      if (trimmed.isEmpty) {
        throw const FormatException('Invalid root directory entry in archive.');
      }
    }

    final segments = trimmed.split('/');
    for (final seg in segments) {
      if (seg.isEmpty || seg == '.' || seg == '..') {
        throw FormatException(
          'Unsafe traversal segment in archive rejected (Zip-Slip guard): $rawPath',
        );
      }
    }

    final normalized = p.posix.normalize(trimmed);
    if (normalized.isEmpty ||
        normalized == '.' ||
        normalized.startsWith('/') ||
        normalized == '..' ||
        normalized.startsWith('../') ||
        normalized.contains('/../')) {
      throw FormatException(
        'Normalized archive path escaped root (Zip-Slip guard): $rawPath',
      );
    }
    return normalized;
  }

  /// Validates a stored SQLite relative asset path (`image_rel_path` /
  /// `audio_rel_path`) or safe browser session `blob:` / `data:` media URI.
  static String validateStoredAssetRelPath(
    String rawPath, {
    required String fieldName,
  }) {
    if (rawPath.isEmpty) {
      throw FormatException('Backup field "$fieldName" cannot be empty.');
    }
    if (RegExp(r'[\x00-\x1F\x7F]').hasMatch(rawPath)) {
      throw FormatException('Malformed control char in "$fieldName".');
    }

    if (rawPath.startsWith('blob:http://') ||
        rawPath.startsWith('blob:https://')) {
      if (rawPath.length > 512 ||
          rawPath.contains('..') ||
          RegExp(r'\s').hasMatch(rawPath)) {
        throw FormatException('Malformed blob URI in "$fieldName".');
      }
      return rawPath;
    }

    if (rawPath.startsWith('data:image/') ||
        rawPath.startsWith('data:audio/')) {
      if (rawPath.length > 20 * 1024 * 1024 || rawPath.contains('..')) {
        throw FormatException('Data URI exceeds safety limit in "$fieldName".');
      }
      return rawPath;
    }

    if (rawPath.startsWith('demo://')) {
      if (rawPath.length > 256) {
        throw FormatException('Malformed demo asset URI in "$fieldName".');
      }
      return rawPath;
    }
    return normalizeAndValidateEntryPath(rawPath);
  }

  static Map<String, dynamic> _buildManifest({
    required Map<String, List<Map<String, dynamic>>> validatedDb,
    required int vaultFileCount,
    DateTime? exportedAt,
    Map<String, dynamic>? studyMeta,
  }) {
    final timestamp = (exportedAt ?? DateTime.now().toUtc()).toIso8601String();
    return <String, dynamic>{
      'app': 'Class Snap',
      'formatVersion': currentFormatVersion,
      'schemaVersion': supportedSchemaVersion,
      'exportedAt': timestamp,
      'includesByokSecrets': false,
      if (studyMeta != null) 'studyMeta': studyMeta,
      'counts': <String, int>{
        'subjects': validatedDb['subjects']!.length,
        'timetable': validatedDb['timetable']!.length,
        'slides': validatedDb['slides']!.length,
        'notes': validatedDb['notes']!.length,
        'note_chunks': validatedDb['note_chunks']!.length,
        'chat_messages': validatedDb['chat_messages']!.length,
        'vault_files': vaultFileCount,
      },
    };
  }

  /// Builds `.zip` bytes containing `manifest.json`, `database.json`, and
  /// `app_vault/<relPath>` assets. Never includes BYOK secrets.
  static Uint8List buildBackupZipBytes({
    required Map<String, dynamic> databaseMap,
    Map<String, Uint8List> vaultFiles = const {},
    DateTime? exportedAt,
    Map<String, dynamic>? studyMeta,
  }) {
    final validatedDb = validateDatabasePayload(databaseMap);
    final safeVaultFiles = <String, Uint8List>{};
    for (final entry in vaultFiles.entries) {
      final safeRel = normalizeAndValidateEntryPath(entry.key);
      safeVaultFiles[safeRel] = entry.value;
    }

    final manifest = _buildManifest(
      validatedDb: validatedDb,
      vaultFileCount: safeVaultFiles.length,
      exportedAt: exportedAt,
      studyMeta: studyMeta,
    );

    final archive = Archive();
    archive.addFile(
      ArchiveFile.string('manifest.json', jsonEncode(manifest)),
    );
    archive.addFile(
      ArchiveFile.string('database.json', jsonEncode(validatedDb)),
    );

    final sortedPaths = safeVaultFiles.keys.toList()..sort();
    for (final relPath in sortedPaths) {
      archive.addFile(
        ArchiveFile.bytes('app_vault/$relPath', safeVaultFiles[relPath]!),
      );
    }

    final encoded = ZipEncoder().encode(archive);
    return Uint8List.fromList(encoded);
  }

  /// Decodes and validates a backup `.zip` buffer before any disk or DB write.
  static DecodedBackupPackage decodeAndValidateBackupZip(
    Uint8List zipBytes, {
    int maxZipInputBytes = defaultMaxZipInputBytes,
    int maxJsonEntryBytes = defaultMaxJsonEntryBytes,
    int maxEntryBytes = defaultMaxEntryBytes,
    int maxTotalUncompressedBytes = defaultMaxTotalUncompressedBytes,
    int maxArchiveEntries = defaultMaxArchiveEntries,
  }) {
    if (zipBytes.isEmpty) {
      throw const FormatException('Selected backup ZIP file is empty.');
    }
    if (zipBytes.length > maxZipInputBytes) {
      throw FormatException(
        'Backup ZIP exceeds ${(maxZipInputBytes / (1024 * 1024)).round()} MB limit.',
      );
    }

    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(zipBytes, verify: true);
    } on FormatException {
      rethrow;
    } catch (e) {
      throw FormatException(
        SafeErrorFormatter.format(
          e,
          fallback: 'Invalid or corrupted ZIP backup.',
        ),
      );
    }

    if (archive.length > maxArchiveEntries) {
      throw FormatException(
        'Zip-Bomb guard triggered: too many entries (${archive.length} > $maxArchiveEntries).',
      );
    }

    Map<String, dynamic>? manifest;
    Map<String, List<Map<String, dynamic>>>? database;
    final vaultFiles = <String, Uint8List>{};
    final unexpectedEntries = <String>[];
    var runningUncompressed = 0;

    for (final file in archive) {
      if (file.isSymbolicLink || file.isHardLink) {
        throw FormatException(
          'Symbolic/hard links in backup archives are rejected: ${file.name}',
        );
      }

      final normalizedPath = normalizeAndValidateEntryPath(
        file.name,
        allowDirectoryTrailingSlash: !file.isFile,
      );

      if (!file.isFile) continue;

      if (file.size < 0 || file.size > maxEntryBytes) {
        throw FormatException(
          'Zip-Bomb guard triggered: entry "$normalizedPath" exceeds per-file limit.',
        );
      }
      if (runningUncompressed + file.size > maxTotalUncompressedBytes) {
        throw const FormatException(
          'Zip-Bomb guard triggered: declared uncompressed size exceeds safe cap.',
        );
      }

      final decompressed = file.readBytes() ?? Uint8List(0);
      if (decompressed.length > maxEntryBytes) {
        throw FormatException(
          'Zip-Bomb guard triggered: actual size of "$normalizedPath" exceeds limit.',
        );
      }
      runningUncompressed += decompressed.length;
      if (runningUncompressed > maxTotalUncompressedBytes) {
        throw const FormatException(
          'Zip-Bomb guard triggered: total decompressed size exceeds safe cap.',
        );
      }

      if (normalizedPath == 'manifest.json') {
        if (decompressed.length > maxJsonEntryBytes) {
          throw const FormatException('manifest.json exceeds JSON size limit.');
        }
        manifest = validateManifestJson(utf8.decode(decompressed));
      } else if (normalizedPath == 'database.json') {
        if (decompressed.length > maxJsonEntryBytes) {
          throw const FormatException('database.json exceeds JSON size limit.');
        }
        final decodedJson = jsonDecode(utf8.decode(decompressed));
        database = validateDatabasePayload(decodedJson);
      } else if (normalizedPath.startsWith('app_vault/')) {
        if (!p.posix.isWithin('app_vault', normalizedPath)) {
          throw FormatException(
            'Vault entry escaped app_vault/ root: $normalizedPath',
          );
        }
        final relPath = p.posix.relative(normalizedPath, from: 'app_vault');
        final safeRel = normalizeAndValidateEntryPath(relPath);
        vaultFiles[safeRel] = decompressed;
      } else {
        unexpectedEntries.add(normalizedPath);
      }
    }

    if (manifest == null || database == null) {
      throw const FormatException(
        'Not a valid Class Snap backup (.zip). Please select an archive exported from Class Snap.',
      );
    }

    if (unexpectedEntries.isNotEmpty) {
      throw FormatException(
        'Unexpected entry "${unexpectedEntries.first}" rejected by backup allowlist.',
      );
    }

    return DecodedBackupPackage(
      manifest: manifest,
      database: database,
      vaultFiles: vaultFiles,
    );
  }

  static Map<String, dynamic> validateManifestJson(String rawJson) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('manifest.json must be a JSON object.');
    }
    if (decoded['app'] != 'Class Snap') {
      throw const FormatException('Archive is not a Class Snap backup.');
    }
    final formatVersion = decoded['formatVersion'];
    final schemaVersion = decoded['schemaVersion'];
    if (formatVersion is! int || formatVersion != currentFormatVersion) {
      throw FormatException('Unsupported backup format version: $formatVersion');
    }
    if (schemaVersion is! int ||
        schemaVersion < 1 ||
        schemaVersion > supportedSchemaVersion) {
      throw FormatException('Unsupported database schema version: $schemaVersion');
    }
    return decoded;
  }

  /// Validates and strictly allowlists every table and column for SQLite restore.
  static Map<String, List<Map<String, dynamic>>> validateDatabasePayload(
    dynamic rawDb,
  ) {
    if (rawDb is! Map) {
      throw const FormatException('database.json must be a JSON object.');
    }

    int reqInt(Map row, String key) {
      final v = row[key];
      if (v is int) return v;
      throw FormatException('Invalid integer field "$key" in backup.');
    }

    int? optInt(Map row, String key) {
      final v = row[key];
      if (v == null) return null;
      if (v is int) return v;
      throw FormatException('Invalid nullable integer field "$key" in backup.');
    }

    String reqStr(Map row, String key, {bool allowEmpty = true}) {
      final v = row[key];
      if (v is! String) {
        throw FormatException('Invalid string field "$key" in backup.');
      }
      if (!allowEmpty && v.trim().isEmpty) {
        throw FormatException('Required field "$key" cannot be empty.');
      }
      return v;
    }

    String? optStr(Map row, String key) {
      final v = row[key];
      if (v == null) return null;
      if (v is String) return v;
      throw FormatException('Invalid nullable string field "$key" in backup.');
    }

    List<Map<String, dynamic>> readRows(String key) {
      final list = rawDb[key];
      if (list == null) return const [];
      if (list is! List) {
        throw FormatException('Table "$key" must be a JSON array.');
      }
      return list.map((e) {
        if (e is! Map) {
          throw FormatException('Row in "$key" must be a JSON object.');
        }
        return Map<String, dynamic>.from(e);
      }).toList();
    }

    final subjectIds = <int>{};
    final subjectsOut = <Map<String, dynamic>>[];
    for (final row in readRows('subjects')) {
      final id = reqInt(row, 'id');
      if (!subjectIds.add(id)) {
        throw FormatException('Duplicate subject id $id in backup.');
      }
      subjectsOut.add({
        'id': id,
        'name': reqStr(row, 'name', allowEmpty: false),
        'color_hex': reqStr(row, 'color_hex', allowEmpty: false),
        'icon_key': optStr(row, 'icon_key') ?? 'book',
        'created_at': reqInt(row, 'created_at'),
        'exam_date': optInt(row, 'exam_date'),
      });
    }

    final timetableOut = <Map<String, dynamic>>[];
    for (final row in readRows('timetable')) {
      final id = reqInt(row, 'id');
      final subjectId = reqInt(row, 'subject_id');
      if (!subjectIds.contains(subjectId)) {
        throw FormatException(
          'Timetable slot $id references missing subject $subjectId.',
        );
      }
      timetableOut.add({
        'id': id,
        'subject_id': subjectId,
        'day_of_week': reqInt(row, 'day_of_week').clamp(1, 7),
        'start_minutes': reqInt(row, 'start_minutes').clamp(0, 1439),
        'end_minutes': reqInt(row, 'end_minutes').clamp(1, 1440),
      });
    }

    final slidesOut = <Map<String, dynamic>>[];
    for (final row in readRows('slides')) {
      final id = reqInt(row, 'id');
      final subjectId = reqInt(row, 'subject_id');
      if (!subjectIds.contains(subjectId)) {
        throw FormatException(
          'Slide $id references missing subject $subjectId.',
        );
      }
      final imageRelPath = validateStoredAssetRelPath(
        reqStr(row, 'image_rel_path', allowEmpty: false),
        fieldName: 'slides.image_rel_path',
      );
      final rawAudio = optStr(row, 'audio_rel_path');
      final audioRelPath = (rawAudio == null || rawAudio.isEmpty)
          ? null
          : validateStoredAssetRelPath(
              rawAudio,
              fieldName: 'slides.audio_rel_path',
            );
      final cleanTags = SlideItem.sanitizeTags(optStr(row, 'tags') ?? '');
      final rawSourceUrl = optStr(row, 'source_url') ?? '';
      final validatedSourceUrl = SlideItem.validateSourceUrl(rawSourceUrl);
      if (validatedSourceUrl == null) {
        throw FormatException(
          'Slide $id contains an invalid source link (HTTPS required).',
        );
      }

      slidesOut.add({
        'id': id,
        'subject_id': subjectId,
        'topic_label': optStr(row, 'topic_label') ?? '',
        'image_rel_path': imageRelPath,
        'sort_order': reqInt(row, 'sort_order'),
        'ocr_text': optStr(row, 'ocr_text') ?? '',
        'ocr_status': (optInt(row, 'ocr_status') ?? 0).clamp(0, 2),
        'revision_status': (optInt(row, 'revision_status') ?? 0).clamp(0, 2),
        'note_text': optStr(row, 'note_text') ?? '',
        'audio_rel_path': audioRelPath,
        'tags': cleanTags,
        'source_url': validatedSourceUrl,
        'captured_at': reqInt(row, 'captured_at'),
      });
    }

    final noteIds = <int>{};
    final notesOut = <Map<String, dynamic>>[];
    for (final row in readRows('notes')) {
      final id = reqInt(row, 'id');
      final subjectId = reqInt(row, 'subject_id');
      if (!subjectIds.contains(subjectId)) {
        throw FormatException('Note $id references missing subject $subjectId.');
      }
      if (!noteIds.add(id)) {
        throw FormatException('Duplicate note id $id in backup.');
      }
      notesOut.add({
        'id': id,
        'subject_id': subjectId,
        'title': reqStr(row, 'title', allowEmpty: false),
        'content': optStr(row, 'content') ?? '',
        'source_type': (optInt(row, 'source_type') ?? 0).clamp(0, 2),
        'page_count': (optInt(row, 'page_count') ?? 1).clamp(1, 5000),
        'created_at': reqInt(row, 'created_at'),
        'updated_at': reqInt(row, 'updated_at'),
      });
    }

    final chunksOut = <Map<String, dynamic>>[];
    for (final row in readRows('note_chunks')) {
      final id = reqInt(row, 'id');
      final noteId = reqInt(row, 'note_id');
      final subjectId = reqInt(row, 'subject_id');
      if (!noteIds.contains(noteId) || !subjectIds.contains(subjectId)) {
        throw FormatException(
          'Note chunk $id references missing note $noteId or subject $subjectId.',
        );
      }
      chunksOut.add({
        'id': id,
        'note_id': noteId,
        'subject_id': subjectId,
        'chunk_index': reqInt(row, 'chunk_index'),
        'page_number': optInt(row, 'page_number'),
        'content': optStr(row, 'content') ?? '',
      });
    }

    final messagesOut = <Map<String, dynamic>>[];
    for (final row in readRows('chat_messages')) {
      final id = reqInt(row, 'id');
      final subjectId = reqInt(row, 'subject_id');
      if (!subjectIds.contains(subjectId)) {
        throw FormatException(
          'Chat message $id references missing subject $subjectId.',
        );
      }
      messagesOut.add({
        'id': id,
        'subject_id': subjectId,
        'role': reqInt(row, 'role').clamp(0, 2),
        'content': optStr(row, 'content') ?? '',
        'citations_json': optStr(row, 'citations_json') ?? '[]',
        'is_no_answer': (optInt(row, 'is_no_answer') ?? 0).clamp(0, 1),
        'created_at': reqInt(row, 'created_at'),
      });
    }

    return {
      'subjects': subjectsOut,
      'timetable': timetableOut,
      'slides': slidesOut,
      'notes': notesOut,
      'note_chunks': chunksOut,
      'chat_messages': messagesOut,
    };
  }

  /// Collects SQLite tables + `app_vault/` files (streamed directly to disk on
  /// native Android/iOS) and saves straight into `Downloads/ClassSnap/*.zip` on
  /// Android, `ClassSnapBackups/` in Files on iOS, or Save dialog on Desktop/Web.
  static Future<BackupMetadata?> exportVaultZip({
    Future<Map<String, dynamic>> Function()? webDatabaseBuilder,
  }) async {
    await StudyStreakService.instance.loadIfNeeded();
    final studyMeta = StudyStreakService.instance.state.value.toJson();
    final now = DateTime.now();
    final stamp =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
    final fileName = PdfExportService.sanitizeFileName(
      'class_snap_vault_$stamp',
      extension: 'zip',
    );
    final exportedAtIso = now.toUtc().toIso8601String();

    if (kIsWeb) {
      final dbMap = webDatabaseBuilder != null
          ? await webDatabaseBuilder()
          : const <String, dynamic>{
              'subjects': [],
              'timetable': [],
              'slides': [],
              'notes': [],
              'note_chunks': [],
              'chat_messages': [],
            };
      final zipBytes = buildBackupZipBytes(
        databaseMap: dbMap,
        exportedAt: now.toUtc(),
        studyMeta: studyMeta,
      );
      final savedUri = await PdfExportService.saveExportBytes(
        bytes: zipBytes,
        fileName: fileName,
        mimeType: 'application/zip',
        dialogTitle: 'Save Offline Vault Backup (.zip)',
      );
      if (savedUri == null) return null;
      final meta = BackupMetadata(
        exportedAtIso: exportedAtIso,
        fileName: fileName,
        displayPath: fileName,
        zipBytesLength: zipBytes.length,
        assetCount: 0,
      );
      await _saveBackupMetadata(meta);
      return meta;
    }

    // Native streamed ZIP creation (zero giant in-memory vault buffer)
    final dbMap = await DbHelper.instance.exportFullBackupMap();
    final validatedDb = validateDatabasePayload(dbMap);
    final vaultDir = await LocalFileService.instance.vaultDirectory;

    var fileCount = 0;
    if (await vaultDir.exists()) {
      await for (final entity
          in vaultDir.list(recursive: true, followLinks: false)) {
        if (entity is File) fileCount++;
      }
    }

    final manifest = _buildManifest(
      validatedDb: validatedDb,
      vaultFileCount: fileCount,
      exportedAt: now.toUtc(),
      studyMeta: studyMeta,
    );

    final tempDir = await getTemporaryDirectory();
    final exportsCacheDir = Directory(p.join(tempDir.path, 'exports'));
    if (await exportsCacheDir.exists()) {
      await for (final old in exportsCacheDir.list(followLinks: false)) {
        if (old is File && old.path.endsWith('.zip')) {
          try {
            await old.delete();
          } catch (_) {}
        }
      }
    } else {
      await exportsCacheDir.create(recursive: true);
    }

    final tempZipPath = p.join(exportsCacheDir.path, fileName);
    final streamed = await streamVaultBackupToTempFile(
      vaultDirPath: vaultDir.path,
      outputZipPath: tempZipPath,
      manifestJson: jsonEncode(manifest),
      databaseJson: jsonEncode(validatedDb),
      normalizeEntryPath: (raw) => normalizeAndValidateEntryPath(raw),
    );

    if (Platform.isAndroid) {
      final saved = await PlatformBridge.saveFileToDownloads(
        sourcePath: streamed.zipPath,
        fileName: fileName,
        mimeType: 'application/zip',
        subFolder: 'ClassSnap',
      );
      if (saved == null) {
        final fallbackBytes = await File(streamed.zipPath).readAsBytes();
        final uri = await PdfExportService.saveExportBytes(
          bytes: fallbackBytes,
          fileName: fileName,
          mimeType: 'application/zip',
          dialogTitle: 'Save Offline Vault Backup (.zip)',
        );
        if (uri == null) return null;
      }
      final meta = BackupMetadata(
        exportedAtIso: exportedAtIso,
        fileName: fileName,
        displayPath: saved?.displayPath ?? fileName,
        zipBytesLength: streamed.zipBytesLength,
        assetCount: streamed.assetCount,
        localSharePath: streamed.zipPath,
      );
      await _saveBackupMetadata(meta);
      return meta;
    }

    if (Platform.isIOS) {
      final docsDir = await getApplicationDocumentsDirectory();
      final backupDir = Directory(p.join(docsDir.path, 'ClassSnapBackups'));
      if (!await backupDir.exists()) {
        await backupDir.create(recursive: true);
      }
      final destPath = p.join(backupDir.path, fileName);
      await File(streamed.zipPath).copy(destPath);
      final meta = BackupMetadata(
        exportedAtIso: exportedAtIso,
        fileName: fileName,
        displayPath: 'Files/Class Snap/ClassSnapBackups/$fileName',
        zipBytesLength: streamed.zipBytesLength,
        assetCount: streamed.assetCount,
        localSharePath: destPath,
      );
      await _saveBackupMetadata(meta);
      return meta;
    }

    // Desktop fallback
    final bytes = await File(streamed.zipPath).readAsBytes();
    final savedUri = await PdfExportService.saveExportBytes(
      bytes: bytes,
      fileName: fileName,
      mimeType: 'application/zip',
      dialogTitle: 'Save Offline Vault Backup (.zip)',
    );
    if (savedUri == null) return null;
    final meta = BackupMetadata(
      exportedAtIso: exportedAtIso,
      fileName: fileName,
      displayPath: savedUri.toFilePath(),
      zipBytesLength: streamed.zipBytesLength,
      assetCount: streamed.assetCount,
      localSharePath: streamed.zipPath,
    );
    await _saveBackupMetadata(meta);
    return meta;
  }

  /// Phase 1 of Restore: Picks `.zip`, runs Zip-Slip / Zip-Bomb / schema
  /// validation, and returns an [InspectedBackupSession] for user preview.
  static Future<InspectedBackupSession?> pickAndInspectBackupZip() async {
    await PermissionService.instance.ensureStoragePermission();
    final picked = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['zip'],
    );
    if (picked == null) return null;
    if (!kIsWeb && picked.path != null && picked.path!.isNotEmpty) {
      final vaultDir = await LocalFileService.instance.vaultDirectory;
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final stagePath = p.join(vaultDir.parent.path, 'app_vault_stage_$stamp');
      final staged = await inspectAndStageZipFromDisk(
        zipPath: picked.path!,
        stageDirPath: stagePath,
        maxZipInputBytes: defaultMaxZipInputBytes,
        maxJsonEntryBytes: defaultMaxJsonEntryBytes,
        maxEntryBytes: defaultMaxEntryBytes,
        maxTotalUncompressedBytes: defaultMaxTotalUncompressedBytes,
        maxArchiveEntries: defaultMaxArchiveEntries,
        normalizeEntryPath: normalizeAndValidateEntryPath,
        validateManifestJson: validateManifestJson,
        validateDatabasePayload: validateDatabasePayload,
      );
      return InspectedBackupSession(
        manifest: staged.manifest,
        database: staged.database,
        vaultFileCount: staged.vaultFileCount,
        stagedDirPath: staged.stagedDirPath,
      );
    }

    final zipBytes = await picked.readAsBytes();
    final pkg = decodeAndValidateBackupZip(zipBytes);
    return InspectedBackupSession(
      manifest: pkg.manifest,
      database: pkg.database,
      vaultFileCount: pkg.vaultFileCount,
      vaultFiles: pkg.vaultFiles,
    );
  }

  /// Phase 2 of Restore: Applies a validated [InspectedBackupSession] using
  /// either [RestoreMode.replace] (atomic wipe-and-swap) or [RestoreMode.merge]
  /// (collision-safe ID/asset remap into current vault).
  static Future<({int subjects, int slides, int notes, int files})>
      applyInspectedBackup(
    InspectedBackupSession session, {
    required RestoreMode mode,
    Future<void> Function(DecodedBackupPackage pkg, RestoreMode mode)?
        onWebRestore,
  }) async {
    try {
      if (kIsWeb) {
        final pkg = DecodedBackupPackage(
          manifest: session.manifest,
          database: session.database,
          vaultFiles: session.vaultFiles,
        );
        if (onWebRestore != null) {
          await onWebRestore(pkg, mode);
        }
        await _restoreStudyMeta(session.manifest, mode: mode);
        return (
          subjects: session.subjectCount,
          slides: session.slideCount,
          notes: session.noteCount,
          files: session.vaultFileCount,
        );
      }

      if (session.stagedDirPath != null) {
        final res = await _applyStagedNativeDir(session, mode: mode);
        await _restoreStudyMeta(session.manifest, mode: mode);
        return res;
      }

      // Memory-backed fallback on native (when FilePicker returns bytes only)
      final vaultDir = await LocalFileService.instance.vaultDirectory;
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final stageDir =
          Directory(p.join(vaultDir.parent.path, 'app_vault_stage_$stamp'));
      await stageDir.create(recursive: true);
      final stageRoot = p.canonicalize(stageDir.path);
      for (final entry in session.vaultFiles.entries) {
        final targetPath = p.joinAll([stageRoot, ...p.posix.split(entry.key)]);
        final canonicalTarget = p.canonicalize(targetPath);
        if (!p.isWithin(stageRoot, canonicalTarget)) {
          throw FormatException(
            'Staging path escaped sandbox boundary: ${entry.key}',
          );
        }
        final outFile = File(canonicalTarget);
        await outFile.parent.create(recursive: true);
        await outFile.writeAsBytes(entry.value, flush: true);
      }
      final materialized = InspectedBackupSession(
        manifest: session.manifest,
        database: session.database,
        vaultFileCount: session.vaultFileCount,
        stagedDirPath: stageRoot,
      );
      final res = await _applyStagedNativeDir(materialized, mode: mode);
      await _restoreStudyMeta(session.manifest, mode: mode);
      return res;
    } finally {
      await session.cleanup();
    }
  }

  static Future<void> _restoreStudyMeta(
    Map<String, dynamic> manifest, {
    required RestoreMode mode,
  }) async {
    final rawMeta = manifest['studyMeta'];
    if (rawMeta is Map) {
      await StudyStreakService.instance.restoreFromBackup(
        Map<String, dynamic>.from(rawMeta),
        merge: mode == RestoreMode.merge,
      );
    }
  }

  static Future<({int subjects, int slides, int notes, int files})>
      _applyStagedNativeDir(
    InspectedBackupSession session, {
    required RestoreMode mode,
  }) async {
    final vaultDir = await LocalFileService.instance.vaultDirectory;
    final vaultRoot = p.canonicalize(vaultDir.path);
    final stageDir = Directory(session.stagedDirPath!);
    final stageRoot = p.canonicalize(stageDir.path);

    if (mode == RestoreMode.replace) {
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final oldDir =
          Directory(p.join(vaultDir.parent.path, 'app_vault_old_$stamp'));

      await DbHelper.instance.restoreFullBackupMap(session.database);

      if (await vaultDir.exists()) {
        await vaultDir.rename(oldDir.path);
      }
      try {
        await stageDir.rename(vaultDir.path);
      } catch (_) {
        if (await oldDir.exists() && !await vaultDir.exists()) {
          await oldDir.rename(vaultDir.path);
        }
        rethrow;
      }

      if (await oldDir.exists()) {
        await oldDir.delete(recursive: true);
      }
      return (
        subjects: session.subjectCount,
        slides: session.slideCount,
        notes: session.noteCount,
        files: session.vaultFileCount,
      );
    }

    // RestoreMode.merge
    final existingRelPaths = <String>{};
    if (await vaultDir.exists()) {
      await for (final entity
          in vaultDir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final canonical = p.canonicalize(entity.path);
        if (!p.isWithin(vaultRoot, canonical)) continue;
        final relNative = p.relative(canonical, from: vaultRoot);
        existingRelPaths.add(p.posix.joinAll(p.split(relNative)));
      }
    }

    final merged = await DbHelper.instance.mergeBackupMap(
      session.database,
      existingVaultRelPaths: existingRelPaths,
    );

    var copiedFiles = 0;
    for (final copyJob in merged.filesToCopy) {
      final safeSrc = normalizeAndValidateEntryPath(copyJob.srcRelPath);
      final safeDest = normalizeAndValidateEntryPath(copyJob.destRelPath);
      final srcPath =
          p.canonicalize(p.joinAll([stageRoot, ...p.posix.split(safeSrc)]));
      final destPath =
          p.canonicalize(p.joinAll([vaultRoot, ...p.posix.split(safeDest)]));

      if (!p.isWithin(stageRoot, srcPath) ||
          !p.isWithin(vaultRoot, destPath)) {
        throw const FormatException('Merge file path escaped sandbox boundary.');
      }
      final srcFile = File(srcPath);
      if (!await srcFile.exists()) continue;
      final destFile = File(destPath);
      if (!await destFile.parent.exists()) {
        await destFile.parent.create(recursive: true);
      }
      await srcFile.copy(destFile.path);
      copiedFiles++;
    }

    return (
      subjects: merged.subjectsAdded,
      slides: merged.slidesAdded,
      notes: merged.notesAdded,
      files: copiedFiles,
    );
  }

  /// Legacy 1-call convenience wrapper preserved for compatibility.
  static Future<DecodedBackupPackage?> pickAndRestoreVaultZip({
    Future<void> Function(DecodedBackupPackage pkg)? onWebPreviewRestore,
  }) async {
    final session = await pickAndInspectBackupZip();
    if (session == null) return null;
    await applyInspectedBackup(
      session,
      mode: RestoreMode.replace,
      onWebRestore: onWebPreviewRestore != null
          ? (pkg, _) => onWebPreviewRestore(pkg)
          : null,
    );
    return DecodedBackupPackage(
      manifest: session.manifest,
      database: session.database,
      vaultFiles: session.vaultFiles,
    );
  }
}
