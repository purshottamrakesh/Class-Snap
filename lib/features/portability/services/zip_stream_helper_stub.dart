import 'dart:typed_data';

class StagedZipInspectResult {
  const StagedZipInspectResult({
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
}

Future<({String zipPath, int zipBytesLength, int assetCount})>
    streamVaultBackupToTempFile({
  required String vaultDirPath,
  required String outputZipPath,
  required String manifestJson,
  required String databaseJson,
  required String Function(String raw) normalizeEntryPath,
}) {
  throw UnsupportedError('Native file streaming unavailable on Web.');
}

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
}) {
  throw UnsupportedError('Native disk ZIP restore unavailable on Web.');
}
