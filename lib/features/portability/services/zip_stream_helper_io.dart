import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

import 'zip_stream_helper_stub.dart' show StagedZipInspectResult;

export 'zip_stream_helper_stub.dart' show StagedZipInspectResult;

/// Streams SQLite JSON metadata + `app_vault/` files straight to disk via
/// [ZipFileEncoder] without holding multi-hundred-MB buffers in RAM.
Future<({String zipPath, int zipBytesLength, int assetCount})>
    streamVaultBackupToTempFile({
  required String vaultDirPath,
  required String outputZipPath,
  required String manifestJson,
  required String databaseJson,
  required String Function(String raw) normalizeEntryPath,
}) async {
  final outFile = File(outputZipPath);
  if (!await outFile.parent.exists()) {
    await outFile.parent.create(recursive: true);
  }
  if (await outFile.exists()) {
    await outFile.delete();
  }

  final vaultDir = Directory(vaultDirPath);
  final vaultRoot = p.canonicalize(vaultDir.path);
  final encoder = ZipFileEncoder()..create(outputZipPath);
  var assetCount = 0;

  try {
    encoder.addArchiveFile(ArchiveFile.string('manifest.json', manifestJson));
    encoder.addArchiveFile(ArchiveFile.string('database.json', databaseJson));

    if (await vaultDir.exists()) {
      final filesToPack = <({File file, String entryName})>[];
      await for (final entity
          in vaultDir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final canonical = p.canonicalize(entity.path);
        if (!p.isWithin(vaultRoot, canonical)) continue;
        final relNative = p.relative(canonical, from: vaultRoot);
        final relPosix = p.posix.joinAll(p.split(relNative));
        final safeRel = normalizeEntryPath(relPosix);
        filesToPack.add((file: entity, entryName: 'app_vault/$safeRel'));
      }
      filesToPack.sort((a, b) => a.entryName.compareTo(b.entryName));
      for (final item in filesToPack) {
        await encoder.addFile(item.file, item.entryName);
        assetCount++;
      }
    }
  } finally {
    await encoder.close();
  }

  final zipLen = await File(outputZipPath).length();
  return (
    zipPath: outputZipPath,
    zipBytesLength: zipLen,
    assetCount: assetCount,
  );
}

/// Validates a `.zip` file on disk using [InputFileStream] and streams
/// `app_vault/` entries into [stageDirPath] while enforcing Zip-Slip & Zip-Bomb
/// ceilings against actual decompressed byte lengths.
Future<StagedZipInspectResult> inspectAndStageZipFromDisk({
  required String zipPath,
  required String stageDirPath,
  required int maxZipInputBytes,
  required int maxJsonEntryBytes,
  required int maxEntryBytes,
  required int maxTotalUncompressedBytes,
  required int maxArchiveEntries,
  required String Function(String raw, {bool allowDirectoryTrailingSlash})
      normalizeEntryPath,
  required Map<String, dynamic> Function(String rawJson) validateManifestJson,
  required Map<String, List<Map<String, dynamic>>> Function(dynamic rawDb)
      validateDatabasePayload,
}) async {
  final zipFile = File(zipPath);
  if (!await zipFile.exists()) {
    throw const FormatException('Selected backup ZIP file does not exist.');
  }
  final zipLen = await zipFile.length();
  if (zipLen <= 0) {
    throw const FormatException('Selected backup ZIP file is empty.');
  }
  if (zipLen > maxZipInputBytes) {
    throw FormatException(
      'Backup ZIP exceeds ${(maxZipInputBytes / (1024 * 1024)).round()} MB limit.',
    );
  }

  final stageDir = Directory(stageDirPath);
  await stageDir.create(recursive: true);
  final stageRoot = p.canonicalize(stageDir.path);

  final inputStream = InputFileStream(zipPath);
  try {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeStream(inputStream, verify: true);
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('Invalid or corrupted ZIP backup.');
    }

    if (archive.length > maxArchiveEntries) {
      throw FormatException(
        'Zip-Bomb guard triggered: too many entries (${archive.length} > $maxArchiveEntries).',
      );
    }

    Map<String, dynamic>? manifest;
    Map<String, List<Map<String, dynamic>>>? database;
    final unexpectedEntries = <String>[];
    var vaultFileCount = 0;
    var runningUncompressed = 0;

    for (final file in archive) {
      if (file.isSymbolicLink || file.isHardLink) {
        throw FormatException(
          'Symbolic/hard links in backup archives are rejected: ${file.name}',
        );
      }

      final normalizedPath = normalizeEntryPath(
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

      if (normalizedPath == 'manifest.json') {
        final bytes = file.readBytes() ?? const <int>[];
        if (bytes.length > maxJsonEntryBytes || bytes.length > maxEntryBytes) {
          throw const FormatException('manifest.json exceeds JSON size limit.');
        }
        runningUncompressed += bytes.length;
        if (runningUncompressed > maxTotalUncompressedBytes) {
          throw const FormatException(
            'Zip-Bomb guard triggered: total decompressed size exceeds safe cap.',
          );
        }
        manifest = validateManifestJson(utf8.decode(bytes));
        file.clear();
      } else if (normalizedPath == 'database.json') {
        final bytes = file.readBytes() ?? const <int>[];
        if (bytes.length > maxJsonEntryBytes || bytes.length > maxEntryBytes) {
          throw const FormatException('database.json exceeds JSON size limit.');
        }
        runningUncompressed += bytes.length;
        if (runningUncompressed > maxTotalUncompressedBytes) {
          throw const FormatException(
            'Zip-Bomb guard triggered: total decompressed size exceeds safe cap.',
          );
        }
        final decodedJson = jsonDecode(utf8.decode(bytes));
        database = validateDatabasePayload(decodedJson);
        file.clear();
      } else if (normalizedPath.startsWith('app_vault/')) {
        if (!p.posix.isWithin('app_vault', normalizedPath)) {
          throw FormatException(
            'Vault entry escaped app_vault/ root: $normalizedPath',
          );
        }
        final relPath = p.posix.relative(normalizedPath, from: 'app_vault');
        final safeRel = normalizeEntryPath(relPath);
        final targetPath = p.joinAll([stageRoot, ...p.posix.split(safeRel)]);
        final canonicalTarget = p.canonicalize(targetPath);
        if (!p.isWithin(stageRoot, canonicalTarget)) {
          throw FormatException(
            'Staging path escaped sandbox boundary: $safeRel',
          );
        }

        final outFile = File(canonicalTarget);
        await outFile.parent.create(recursive: true);
        final outputStream = OutputFileStream(canonicalTarget);
        try {
          file.writeContent(outputStream, freeMemory: true);
        } finally {
          await outputStream.close();
          file.clear();
        }

        final actualSize = await outFile.length();
        if (actualSize > maxEntryBytes) {
          throw FormatException(
            'Zip-Bomb guard triggered: actual size of "$normalizedPath" exceeds limit.',
          );
        }
        runningUncompressed += actualSize;
        if (runningUncompressed > maxTotalUncompressedBytes) {
          throw const FormatException(
            'Zip-Bomb guard triggered: total decompressed size exceeds safe cap.',
          );
        }
        vaultFileCount++;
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

    return StagedZipInspectResult(
      manifest: manifest,
      database: database,
      vaultFileCount: vaultFileCount,
      stagedDirPath: stageRoot,
    );
  } catch (_) {
    try {
      if (await stageDir.exists()) {
        await stageDir.delete(recursive: true);
      }
    } catch (_) {}
    rethrow;
  } finally {
    await inputStream.close();
  }
}
