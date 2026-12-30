import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

/// Manages app-private media directories inside `{ApplicationDocumentsDirectory}/app_vault/`.
///
/// Ensures lecture slides stay completely isolated from the device's personal
/// photo gallery and stores relative paths in SQLite for portable ZIP backups.
class LocalFileService {
  LocalFileService._();
  static final LocalFileService instance = LocalFileService._();

  static const _vaultDirName = 'app_vault';
  static const _uuid = Uuid();

  Directory? _vaultDir;

  /// Returns the cached vault path synchronously once initialized, preventing
  /// thumbnail flicker during scroll and route transitions.
  String? get cachedVaultPath => _vaultDir?.path;

  /// Resolves [relPath] synchronously when `vaultDirectory` is already cached.
  /// Applies the same traversal guards as [resolveRelativeFile].
  File? resolveRelativeFileSync(String relPath) {
    final vaultPath = _vaultDir?.path;
    if (vaultPath == null) return null;
    final trimmed = relPath.trim();
    if (trimmed.isEmpty || p.isAbsolute(trimmed)) return null;
    final normalizedRel = p.normalize(trimmed);
    if (normalizedRel == '..' ||
        normalizedRel.startsWith('..${p.separator}') ||
        normalizedRel.startsWith('../')) {
      return null;
    }
    final resolvedPath = p.normalize(p.join(vaultPath, normalizedRel));
    if (!p.isWithin(p.normalize(vaultPath), resolvedPath)) return null;
    return File(resolvedPath);
  }

  Future<Directory> get vaultDirectory async {
    if (_vaultDir != null) return _vaultDir!;
    final docsDir = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docsDir.path, _vaultDirName));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _vaultDir = dir;
    return dir;
  }

  /// Resolves a SQLite-stored relative path (e.g. `subjects/sub_1/slides/slide_abc.jpg`)
  /// into an absolute [File] inside `app_vault/`, guarding against path traversal.
  Future<File> resolveRelativeFile(String relPath) async {
    final trimmed = relPath.trim();
    if (trimmed.isEmpty || p.isAbsolute(trimmed)) {
      throw ArgumentError.value(relPath, 'relPath', 'Relative vault path required.');
    }
    final normalizedRel = p.normalize(trimmed);
    if (normalizedRel == '..' ||
        normalizedRel.startsWith('..${p.separator}') ||
        normalizedRel.startsWith('../')) {
      throw StateError('Blocked path traversal attempt outside app_vault.');
    }
    final vault = await vaultDirectory;
    final resolvedPath = p.normalize(p.join(vault.path, normalizedRel));
    if (!p.isWithin(p.normalize(vault.path), resolvedPath)) {
      throw StateError('Blocked path traversal attempt outside app_vault.');
    }
    return File(resolvedPath);
  }

  /// Copies/saves a captured JPEG into `app_vault/subjects/sub_{subjectId}/slides/`
  /// and returns its portable relative path.
  Future<String> saveSlideImage({
    required int subjectId,
    required File sourceFile,
  }) async {
    final vault = await vaultDirectory;
    final relDir = p.join('subjects', 'sub_$subjectId', 'slides');
    final absDir = Directory(p.join(vault.path, relDir));
    if (!await absDir.exists()) {
      await absDir.create(recursive: true);
    }

    final fileName = 'slide_${_uuid.v4()}.jpg';
    final relPath = p.posix.join('subjects', 'sub_$subjectId', 'slides', fileName);
    final destFile = File(p.join(vault.path, 'subjects', 'sub_$subjectId', 'slides', fileName));
    await sourceFile.copy(destFile.path);
    return relPath;
  }

  /// Writes picked image [bytes] directly into `app_vault/subjects/sub_{subjectId}/slides/`
  /// so imported gallery/Files images work identically to camera shots offline.
  Future<String> saveSlideBytes({
    required int subjectId,
    required Uint8List bytes,
    String extension = 'jpg',
  }) async {
    final safeExt = switch (extension.toLowerCase().replaceAll('.', '')) {
      'png' => 'png',
      'webp' => 'webp',
      'jpeg' || 'jpg' => 'jpg',
      'heic' => 'heic',
      _ => 'jpg',
    };
    final vault = await vaultDirectory;
    final relDir = p.join('subjects', 'sub_$subjectId', 'slides');
    final absDir = Directory(p.join(vault.path, relDir));
    if (!await absDir.exists()) {
      await absDir.create(recursive: true);
    }

    final fileName = 'slide_${_uuid.v4()}.$safeExt';
    final relPath = p.posix.join('subjects', 'sub_$subjectId', 'slides', fileName);
    final destFile = File(p.join(vault.path, 'subjects', 'sub_$subjectId', 'slides', fileName));
    await destFile.writeAsBytes(bytes, flush: true);
    return relPath;
  }

  /// Creates the target directory and returns both portable relative path and
  /// absolute path for a 5-minute max AAC voice note (`.m4a`).
  Future<({String relPath, String absPath})> createAudioMemoTarget(
    int subjectId,
  ) async {
    final vault = await vaultDirectory;
    final relDir = p.join('subjects', 'sub_$subjectId', 'audio');
    final absDir = Directory(p.join(vault.path, relDir));
    if (!await absDir.exists()) {
      await absDir.create(recursive: true);
    }

    final fileName = 'memo_${_uuid.v4()}.m4a';
    final relPath = p.posix.join('subjects', 'sub_$subjectId', 'audio', fileName);
    final absPath = p.join(vault.path, 'subjects', 'sub_$subjectId', 'audio', fileName);
    return (relPath: relPath, absPath: absPath);
  }

  /// Deletes a single slide image file safely if it exists.
  Future<void> deleteRelativeFile(String? relPath) async {
    if (relPath == null || relPath.isEmpty) return;
    final file = await resolveRelativeFile(relPath);
    if (await file.exists()) {
      await file.delete();
    }
  }

  /// Deletes the entire `sub_{subjectId}` directory when a subject is removed.
  Future<void> deleteSubjectFolder(int subjectId) async {
    final vault = await vaultDirectory;
    final subjectDir = Directory(p.join(vault.path, 'subjects', 'sub_$subjectId'));
    if (await subjectDir.exists()) {
      await subjectDir.delete(recursive: true);
    }
  }
}
