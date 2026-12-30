import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../platform/platform_bridge.dart';
import '../security/safe_error_formatter.dart';

class AppReleaseInfo {
  const AppReleaseInfo({
    required this.version,
    required this.tagName,
    required this.title,
    required this.notes,
    required this.releasePageUri,
    this.apkDownloadUri,
    this.apkSha256Uri,
    this.apkSizeBytes,
    this.ipaDownloadUri,
    this.minSupportedVersion,
    this.requiredUpdate = false,
    this.billingAvailable = false,
  });

  final String version;
  final String tagName;
  final String title;
  final String notes;
  final Uri releasePageUri;
  final Uri? apkDownloadUri;
  final Uri? apkSha256Uri;
  final int? apkSizeBytes;
  final Uri? ipaDownloadUri;
  final String? minSupportedVersion;
  final bool requiredUpdate;
  final bool billingAvailable;

  Uri get preferredActionUri {
    if (!kIsWeb && Platform.isIOS) {
      return ipaDownloadUri ?? releasePageUri;
    }
    return apkDownloadUri ?? releasePageUri;
  }
}

enum UpdateCheckStatus {
  upToDate,
  updateAvailable,
  updateRequired,
  noPublishedRelease,
  offlineOrUnavailable,
}

class UpdateCheckResult {
  const UpdateCheckResult({
    required this.status,
    required this.message,
    this.release,
  });

  final UpdateCheckStatus status;
  final String message;
  final AppReleaseInfo? release;

  bool get hasUpdate =>
      status == UpdateCheckStatus.updateAvailable ||
      status == UpdateCheckStatus.updateRequired;
}

enum UpdateDownloadPhase {
  idle,
  fetchingChecksum,
  downloading,
  paused,
  verifying,
  readyToInstall,
  error,
}

@immutable
class UpdateDownloadState {
  const UpdateDownloadState({
    required this.phase,
    this.tagName,
    this.downloadedBytes = 0,
    this.totalBytes,
    this.expectedSha256,
    this.localApkPath,
    this.statusHint,
    this.errorMessage,
    this.attemptCount = 0,
    this.needsInstallPermission = false,
  });

  const UpdateDownloadState.idle() : this(phase: UpdateDownloadPhase.idle);

  final UpdateDownloadPhase phase;
  final String? tagName;
  final int downloadedBytes;
  final int? totalBytes;
  final String? expectedSha256;
  final String? localApkPath;
  final String? statusHint;
  final String? errorMessage;
  final int attemptCount;
  final bool needsInstallPermission;

  bool get isBusy =>
      phase == UpdateDownloadPhase.fetchingChecksum ||
      phase == UpdateDownloadPhase.downloading ||
      phase == UpdateDownloadPhase.verifying;

  double? get progressFraction {
    if (totalBytes == null || totalBytes! <= 0) return null;
    return (downloadedBytes / totalBytes!).clamp(0.0, 1.0);
  }

  UpdateDownloadState copyWith({
    UpdateDownloadPhase? phase,
    String? tagName,
    int? downloadedBytes,
    int? totalBytes,
    String? expectedSha256,
    String? localApkPath,
    String? statusHint,
    String? errorMessage,
    bool clearStatusHint = false,
    bool clearError = false,
    int? attemptCount,
    bool? needsInstallPermission,
  }) {
    return UpdateDownloadState(
      phase: phase ?? this.phase,
      tagName: tagName ?? this.tagName,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      expectedSha256: expectedSha256 ?? this.expectedSha256,
      localApkPath: localApkPath ?? this.localApkPath,
      statusHint: clearStatusHint ? null : (statusHint ?? this.statusHint),
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      attemptCount: attemptCount ?? this.attemptCount,
      needsInstallPermission:
          needsInstallPermission ?? this.needsInstallPermission,
    );
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

class _RetryableTransferException implements Exception {
  const _RetryableTransferException(this.message);
  final String message;

  @override
  String toString() => message;
}

class _FatalTransferException implements Exception {
  const _FatalTransferException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Safe, zero-telemetry GitHub Releases update checker and resumable,
/// SHA-256-verified in-place Android APK updater for Class Snap.
class AppUpdateService {
  AppUpdateService._();
  static final AppUpdateService instance = AppUpdateService._();

  static const String currentVersion = '1.4.0';
  static const int currentBuild = 8;
  static const String repoOwner = 'purshottamrakesh';
  static const String repoName = 'Class-Snap';

  static final Uri releasesPageUri = Uri.parse(
    'https://github.com/$repoOwner/$repoName/releases/latest',
  );
  static final Uri latestReleaseApiUri = Uri.parse(
    'https://api.github.com/repos/$repoOwner/$repoName/releases/latest',
  );

  static const String _autoCheckPrefKey = 'class_snap_auto_update_check';
  static const Duration _autoCheckCooldown = Duration(minutes: 2);
  static const FlutterSecureStorage _prefs = FlutterSecureStorage();
  DateTime? _lastAutoCheckAt;
  bool _autoCheckInFlight = false;
  String? _lastPromptedTag;
  bool _webAutoCheckEnabled = true;

  bool _pauseRequested = false;
  bool _cancelRequested = false;
  http.Client? _activeDownloadClient;
  Future<File?>? _activeDownloadFuture;

  /// Reactive latest update state observed by Dashboard banner & chips.
  final ValueNotifier<UpdateCheckResult?> latestResult =
      ValueNotifier<UpdateCheckResult?>(null);

  /// Reactive in-app APK download + SHA-256 verification state.
  final ValueNotifier<UpdateDownloadState> downloadState =
      ValueNotifier<UpdateDownloadState>(const UpdateDownloadState.idle());

  /// Normalizes a version string such as `v1.2.3+4` -> `[1, 2, 3]`.
  static List<int> parseSemverParts(String raw) {
    var clean = raw.trim();
    if (clean.startsWith('v') || clean.startsWith('V')) {
      clean = clean.substring(1);
    }
    final plusIdx = clean.indexOf('+');
    if (plusIdx != -1) clean = clean.substring(0, plusIdx);
    final dashIdx = clean.indexOf('-');
    if (dashIdx != -1) clean = clean.substring(0, dashIdx);

    final segments = clean.split('.');
    return [
      for (var i = 0; i < 3; i++)
        i < segments.length ? (int.tryParse(segments[i].trim()) ?? 0) : 0,
    ];
  }

  /// Returns `1` if [candidate] > [baseline], `0` if equal, `-1` if older.
  static int compareSemver(String candidate, String baseline) {
    final a = parseSemverParts(candidate);
    final b = parseSemverParts(baseline);
    for (var i = 0; i < 3; i++) {
      if (a[i] > b[i]) return 1;
      if (a[i] < b[i]) return -1;
    }
    return 0;
  }

  /// Strict supply-chain & open-redirect guard: permits HTTPS URLs hosted only
  /// on this repository's GitHub domain or official GitHub release asset CDNs.
  static bool isAllowedReleaseUri(Uri? uri) {
    if (uri == null || uri.scheme.toLowerCase() != 'https') return false;
    final host = uri.host.toLowerCase();
    if (host == 'github.com') {
      return uri.path.startsWith('/$repoOwner/$repoName/') ||
          uri.path.startsWith('/thisissaditya/$repoName/');
    }
    return host == 'objects.githubusercontent.com' ||
        host == 'release-assets.githubusercontent.com';
  }

  /// Parses optional forward-compatibility JSON metadata from release notes:
  /// `<!-- class_snap_meta:{"min_version":"1.1.0","required":true,"billing_available":true} -->`
  static Map<String, dynamic> extractUpdateMetadata(String body) {
    final match = RegExp(
      r'<!--\s*class_snap_meta:\s*(\{.*?\})\s*-->',
      dotAll: true,
    ).firstMatch(body);
    if (match == null) return const {};
    try {
      final decoded = jsonDecode(match.group(1)!);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    return const {};
  }

  /// Strips embedded HTML metadata comments so users read clean release notes.
  static String cleanReleaseNotes(String body) {
    return body
        .replaceAll(
          RegExp(r'<!--\s*class_snap_meta:\s*\{.*?\}\s*-->', dotAll: true),
          '',
        )
        .trim();
  }

  /// Extracts a lowercase 64-character SHA-256 hex digest from `.sha256` files.
  @visibleForTesting
  static String? parseSha256FileContent(String raw) {
    final match = RegExp(r'\b([a-fA-F0-9]{64})\b').firstMatch(raw);
    return match?.group(1)?.toLowerCase();
  }

  /// Verifies APK ZIP container magic bytes (`PK\x03\x04`) so truncated HTML or
  /// non-APK payloads are rejected before invoking Android's package installer.
  @visibleForTesting
  static bool hasApkZipMagicHeader(List<int> bytes) {
    return bytes.length >= 4 &&
        bytes[0] == 0x50 &&
        bytes[1] == 0x4B &&
        bytes[2] == 0x03 &&
        bytes[3] == 0x04;
  }

  /// Parses total byte length from an HTTP `Content-Range: bytes start-end/total` header.
  @visibleForTesting
  static int? parseTotalBytesFromContentRange(String? contentRange) {
    if (contentRange == null) return null;
    final match = RegExp(r'bytes\s+\d+-\d+/(\d+)').firstMatch(contentRange);
    if (match == null) return null;
    return int.tryParse(match.group(1)!);
  }

  static int? _parseRangeStartFromContentRange(String? contentRange) {
    if (contentRange == null) return null;
    final match = RegExp(r'bytes\s+(\d+)-\d+/(?:\d+|\*)').firstMatch(
      contentRange,
    );
    if (match == null) return null;
    return int.tryParse(match.group(1)!);
  }

  /// Computes streaming SHA-256 digest of [file] without buffering whole file in RAM.
  @visibleForTesting
  static Future<String> computeFileSha256(File file) async {
    final digestSink = _DigestSink();
    final hasher = sha256.startChunkedConversion(digestSink);
    await for (final chunk in file.openRead()) {
      hasher.add(chunk);
    }
    hasher.close();
    final digest = digestSink.value;
    if (digest == null) {
      throw const FormatException('Unable to compute SHA-256 digest.');
    }
    return digest.toString().toLowerCase();
  }

  /// Parses a GitHub Releases API JSON payload safely into [AppReleaseInfo].
  static AppReleaseInfo parseGitHubReleaseJson(Map<String, dynamic> json) {
    final tagName = (json['tag_name'] as String?)?.trim() ?? '';
    final normalizedVersion =
        tagName.replaceFirst(RegExp(r'^[vV]'), '').trim();
    final title = (json['name'] as String?)?.trim();
    final body = (json['body'] as String?) ?? '';

    final rawHtmlUrl = (json['html_url'] as String?)?.trim();
    final parsedHtml = rawHtmlUrl != null ? Uri.tryParse(rawHtmlUrl) : null;
    final releasePageUri =
        isAllowedReleaseUri(parsedHtml) ? parsedHtml! : releasesPageUri;

    Uri? apkUri;
    Uri? apkSha256Uri;
    int? apkSizeBytes;
    Uri? ipaUri;
    final assets = json['assets'];
    if (assets is List) {
      for (final asset in assets) {
        if (asset is! Map) continue;
        final name = ((asset['name'] as String?) ?? '').toLowerCase();
        final urlStr = (asset['browser_download_url'] as String?)?.trim();
        if (urlStr == null) continue;
        final parsed = Uri.tryParse(urlStr);
        if (!isAllowedReleaseUri(parsed)) continue;
        if (name.endsWith('.apk.sha256') && apkSha256Uri == null) {
          apkSha256Uri = parsed;
        } else if (name.endsWith('.apk') && apkUri == null) {
          apkUri = parsed;
          final rawSize = asset['size'];
          if (rawSize is int && rawSize > 0) {
            apkSizeBytes = rawSize;
          }
        } else if (name.endsWith('.ipa') && ipaUri == null) {
          ipaUri = parsed;
        }
      }
    }

    final meta = extractUpdateMetadata(body);
    final minVersion = (meta['min_version'] as String?)?.trim();
    final forceFlag = meta['required'] == true;
    final billingAvailable = meta['billing_available'] == true;
    final belowMinimum = minVersion != null &&
        minVersion.isNotEmpty &&
        compareSemver(minVersion, currentVersion) > 0;

    return AppReleaseInfo(
      version: normalizedVersion.isEmpty ? currentVersion : normalizedVersion,
      tagName: tagName.isEmpty ? 'v$currentVersion' : tagName,
      title: (title == null || title.isEmpty) ? 'Class Snap $tagName' : title,
      notes: cleanReleaseNotes(body),
      releasePageUri: releasePageUri,
      apkDownloadUri: apkUri,
      apkSha256Uri: apkSha256Uri,
      apkSizeBytes: apkSizeBytes,
      ipaDownloadUri: ipaUri,
      minSupportedVersion: minVersion,
      requiredUpdate: forceFlag || belowMinimum,
      billingAvailable: billingAvailable,
    );
  }

  Future<bool> isAutoCheckEnabled() async {
    if (kIsWeb) return _webAutoCheckEnabled;
    try {
      final raw = await _prefs.read(key: _autoCheckPrefKey);
      if (raw == null) return true;
      return raw == 'true';
    } catch (_) {
      return true;
    }
  }

  Future<void> setAutoCheckEnabled(bool enabled) async {
    if (kIsWeb) {
      _webAutoCheckEnabled = enabled;
      return;
    }
    try {
      await _prefs.write(
        key: _autoCheckPrefKey,
        value: enabled ? 'true' : 'false',
      );
    } catch (_) {}
  }

  /// Queries GitHub Releases cleanly on startup and when returning from background.
  Future<UpdateCheckResult?> checkOncePerSession({
    bool forceOnResume = false,
  }) async {
    if (_autoCheckInFlight) return null;
    if (!await isAutoCheckEnabled()) return null;

    final now = DateTime.now();
    final prev = latestResult.value;
    final cooldownElapsed = _lastAutoCheckAt == null ||
        now.difference(_lastAutoCheckAt!) >= _autoCheckCooldown ||
        (prev != null &&
            prev.status == UpdateCheckStatus.offlineOrUnavailable);

    if (!forceOnResume && _lastAutoCheckAt != null && !cooldownElapsed) {
      return null;
    }
    if (forceOnResume && !cooldownElapsed) {
      return null;
    }

    _autoCheckInFlight = true;
    try {
      final res = await checkForUpdates();
      _lastAutoCheckAt = DateTime.now();
      if (!res.hasUpdate) return null;
      final tag = res.release?.tagName;
      if (tag != null && tag == _lastPromptedTag) {
        return null;
      }
      _lastPromptedTag = tag;
      return res;
    } finally {
      _autoCheckInFlight = false;
    }
  }

  /// Fetches the latest published GitHub Release without crashing offline.
  Future<UpdateCheckResult> checkForUpdates({http.Client? client}) async {
    final ownsClient = client == null;
    final httpClient = client ?? http.Client();

    try {
      final response = await httpClient.get(
        latestReleaseApiUri,
        headers: const {
          'Accept': 'application/vnd.github+json',
          'User-Agent': '$repoName/$currentVersion',
        },
      ).timeout(const Duration(seconds: 6));

      if (response.statusCode == 404) {
        return const UpdateCheckResult(
          status: UpdateCheckStatus.noPublishedRelease,
          message:
              'You are running v$currentVersion. No newer GitHub release is published yet.',
        );
      }
      if (response.statusCode != 200) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.offlineOrUnavailable,
          message:
              'Could not reach GitHub Releases (HTTP ${response.statusCode}). You can still check the repo directly.',
        );
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        return const UpdateCheckResult(
          status: UpdateCheckStatus.offlineOrUnavailable,
          message: 'Unexpected response from GitHub Releases.',
        );
      }

      final release = parseGitHubReleaseJson(decoded);
      final cmp = compareSemver(release.version, currentVersion);
      if (cmp <= 0) {
        final upToDate = UpdateCheckResult(
          status: UpdateCheckStatus.upToDate,
          message: 'Class Snap v$currentVersion is up to date.',
          release: release,
        );
        latestResult.value = upToDate;
        return upToDate;
      }

      final available = UpdateCheckResult(
        status: release.requiredUpdate
            ? UpdateCheckStatus.updateRequired
            : UpdateCheckStatus.updateAvailable,
        message: release.requiredUpdate
            ? 'Version ${release.version} is required for new features & compatibility.'
            : 'Version ${release.version} is ready to download.',
        release: release,
      );
      latestResult.value = available;
      return available;
    } catch (_) {
      return const UpdateCheckResult(
        status: UpdateCheckStatus.offlineOrUnavailable,
        message:
            'Offline or unable to reach GitHub right now. All offline vault features continue working normally.',
      );
    } finally {
      if (ownsClient) httpClient.close();
    }
  }

  static Future<http.StreamedResponse> _sendWithVerifiedRedirects(
    http.Client client,
    Uri initialUri, {
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 25),
  }) async {
    var current = initialUri;
    for (var hop = 0; hop < 6; hop++) {
      if (!isAllowedReleaseUri(current)) {
        throw _FatalTransferException(
          'Blocked unverified download host: ${current.host}',
        );
      }
      final req = http.Request('GET', current)
        ..followRedirects = false
        ..headers['User-Agent'] = '$repoName/$currentVersion'
        ..headers.addAll(headers);

      final res = await client.send(req).timeout(timeout);
      if (res.statusCode == 301 ||
          res.statusCode == 302 ||
          res.statusCode == 303 ||
          res.statusCode == 307 ||
          res.statusCode == 308) {
        await res.stream.drain<void>();
        final location = res.headers['location'];
        if (location == null || location.trim().isEmpty) {
          throw const _RetryableTransferException(
            'Redirect missing target Location header.',
          );
        }
        current = current.resolve(location.trim());
        continue;
      }
      return res;
    }
    throw const _RetryableTransferException('Too many download redirects.');
  }

  static Future<String?> _fetchExpectedSha256(
    http.Client client,
    Uri shaUri,
  ) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final streamed = await _sendWithVerifiedRedirects(
          client,
          shaUri,
          timeout: const Duration(seconds: 12),
        );
        final bodyBytes = await streamed.stream.toBytes().timeout(
              const Duration(seconds: 12),
            );
        if (streamed.statusCode != 200) {
          throw _RetryableTransferException(
            'Checksum HTTP ${streamed.statusCode}',
          );
        }
        final parsed = parseSha256FileContent(utf8.decode(bodyBytes));
        if (parsed == null) {
          throw const _FatalTransferException(
            'Published .sha256 file has an invalid digest format.',
          );
        }
        return parsed;
      } on _FatalTransferException {
        rethrow;
      } catch (e) {
        if (attempt == 2) {
          throw _RetryableTransferException(
            SafeErrorFormatter.format(
              e,
              fallback: 'Could not verify release checksum. Please check your connection.',
            ),
          );
        }
        await Future<void>.delayed(Duration(milliseconds: 600 * (attempt + 1)));
      }
    }
    return null;
  }

  static Future<bool> _verifyApkFile(
    File file, {
    int? expectedSizeBytes,
    String? expectedSha256,
  }) async {
    if (!await file.exists()) return false;
    final len = await file.length();
    if (len < 64) return false;
    if (expectedSizeBytes != null &&
        expectedSizeBytes > 0 &&
        len != expectedSizeBytes) {
      return false;
    }
    final raf = await file.open();
    try {
      final header = await raf.read(4);
      if (!hasApkZipMagicHeader(header)) return false;
    } finally {
      await raf.close();
    }
    if (expectedSha256 != null) {
      final actual = await computeFileSha256(file);
      if (actual != expectedSha256.toLowerCase()) return false;
    }
    return true;
  }

  static Future<Directory> _resolveUpdatesDir(Directory? overrideDir) async {
    if (overrideDir != null) {
      if (!await overrideDir.exists()) {
        await overrideDir.create(recursive: true);
      }
      return overrideDir;
    }
    final tempDir = await getTemporaryDirectory();
    final updatesDir = Directory(p.join(tempDir.path, 'updates'));
    if (!await updatesDir.exists()) {
      await updatesDir.create(recursive: true);
    }
    return updatesDir;
  }

  static Future<void> _cleanupOldApkFiles(
    Directory updatesDir,
    String keepFileName,
  ) async {
    try {
      await for (final entity in updatesDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (name == keepFileName || name == '$keepFileName.part') continue;
        if (name.endsWith('.apk') || name.endsWith('.apk.part')) {
          await entity.delete();
        }
      }
    } catch (_) {}
  }

  /// Downloads [release]'s Android APK into app cache using resumable HTTP Range
  /// requests, auto-retries across Wi-Fi/mobile drops, verifies ZIP header +
  /// SHA-256 checksum, and transitions [downloadState] to `readyToInstall`.
  Future<File?> downloadAndVerifyApk(
    AppReleaseInfo release, {
    http.Client? client,
    Directory? overrideDir,
    int maxRetries = 5,
    Duration retryBaseDelay = const Duration(milliseconds: 900),
    Duration chunkInactivityTimeout = const Duration(seconds: 25),
  }) async {
    if (_activeDownloadFuture != null) {
      return _activeDownloadFuture!;
    }
    final future = _performDownloadAndVerifyApk(
      release,
      client: client,
      overrideDir: overrideDir,
      maxRetries: maxRetries,
      retryBaseDelay: retryBaseDelay,
      chunkInactivityTimeout: chunkInactivityTimeout,
    );
    _activeDownloadFuture = future;
    try {
      return await future;
    } finally {
      _activeDownloadFuture = null;
    }
  }

  Future<File?> _performDownloadAndVerifyApk(
    AppReleaseInfo release, {
    http.Client? client,
    Directory? overrideDir,
    required int maxRetries,
    required Duration retryBaseDelay,
    required Duration chunkInactivityTimeout,
  }) async {
    if (kIsWeb) return null;
    final apkUri = release.apkDownloadUri;
    if (apkUri == null || !isAllowedReleaseUri(apkUri)) {
      downloadState.value = UpdateDownloadState(
        phase: UpdateDownloadPhase.error,
        tagName: release.tagName,
        errorMessage: 'No verified Android APK asset found for ${release.tagName}.',
      );
      return null;
    }

    _pauseRequested = false;
    _cancelRequested = false;

    final safeTag = release.tagName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final fileName = 'Class-Snap-$safeTag.apk';
    final updatesDir = await _resolveUpdatesDir(overrideDir);
    await _cleanupOldApkFiles(updatesDir, fileName);

    final finalFile = File(p.join(updatesDir.path, fileName));
    final partFile = File(p.join(updatesDir.path, '$fileName.part'));
    final ownsClient = client == null;
    var httpClient = client ?? http.Client();
    _activeDownloadClient = httpClient;

    try {
      String? expectedSha256;
      if (release.apkSha256Uri != null) {
        downloadState.value = UpdateDownloadState(
          phase: UpdateDownloadPhase.fetchingChecksum,
          tagName: release.tagName,
          totalBytes: release.apkSizeBytes,
          statusHint: 'Fetching SHA-256 verification digest...',
        );
        expectedSha256 =
            await _fetchExpectedSha256(httpClient, release.apkSha256Uri!);
      }

      if (_cancelRequested) {
        await _deleteIfExists(partFile);
        downloadState.value = const UpdateDownloadState.idle();
        return null;
      }

      // Reuse already-downloaded, SHA-256 verified APK cleanly if present.
      if (await _verifyApkFile(
        finalFile,
        expectedSizeBytes: release.apkSizeBytes,
        expectedSha256: expectedSha256,
      )) {
        final len = await finalFile.length();
        final needsPerm = !(await PlatformBridge.canRequestPackageInstalls());
        downloadState.value = UpdateDownloadState(
          phase: UpdateDownloadPhase.readyToInstall,
          tagName: release.tagName,
          downloadedBytes: len,
          totalBytes: len,
          expectedSha256: expectedSha256,
          localApkPath: finalFile.path,
          statusHint: 'Verified & ready to install',
          needsInstallPermission: Platform.isAndroid && needsPerm,
        );
        return finalFile;
      } else {
        await _deleteIfExists(finalFile);
      }

      var attempt = 0;
      while (true) {
        if (_cancelRequested) {
          await _deleteIfExists(partFile);
          downloadState.value = const UpdateDownloadState.idle();
          return null;
        }
        if (_pauseRequested) {
          final existing = await partFile.exists() ? await partFile.length() : 0;
          downloadState.value = UpdateDownloadState(
            phase: UpdateDownloadPhase.paused,
            tagName: release.tagName,
            downloadedBytes: existing,
            totalBytes: release.apkSizeBytes,
            expectedSha256: expectedSha256,
            statusHint: 'Paused — tap Resume to continue',
          );
          return null;
        }

        var existingLen = await partFile.exists() ? await partFile.length() : 0;
        if (release.apkSizeBytes != null &&
            release.apkSizeBytes! > 0 &&
            existingLen > release.apkSizeBytes!) {
          await _deleteIfExists(partFile);
          existingLen = 0;
        }

        if (release.apkSizeBytes != null &&
            release.apkSizeBytes! > 0 &&
            existingLen == release.apkSizeBytes) {
          break;
        }

        try {
          downloadState.value = UpdateDownloadState(
            phase: UpdateDownloadPhase.downloading,
            tagName: release.tagName,
            downloadedBytes: existingLen,
            totalBytes: release.apkSizeBytes,
            expectedSha256: expectedSha256,
            attemptCount: attempt + 1,
            statusHint: attempt > 0
                ? 'Network reconnected — resuming from ${(existingLen / (1024 * 1024)).toStringAsFixed(1)} MB...'
                : (existingLen > 0
                    ? 'Resuming download...'
                    : 'Downloading ${release.tagName} APK...'),
          );

          final headers = <String, String>{};
          if (existingLen > 0) {
            headers['Range'] = 'bytes=$existingLen-';
          }

          final response = await _sendWithVerifiedRedirects(
            httpClient,
            apkUri,
            headers: headers,
            timeout: chunkInactivityTimeout,
          );

          if (response.statusCode == 416 && existingLen > 0) {
            await response.stream.drain<void>();
            final validAlready = await _verifyApkFile(
              partFile,
              expectedSizeBytes: release.apkSizeBytes,
              expectedSha256: expectedSha256,
            );
            if (validAlready) break;
            await _deleteIfExists(partFile);
            throw const _RetryableTransferException(
              'Resetting partial file for clean re-download...',
            );
          }

          final bool appending;
          int received;
          int? totalBytes = release.apkSizeBytes;

          if (response.statusCode == 206) {
            final contentRange = response.headers['content-range'];
            final rangeStart = _parseRangeStartFromContentRange(contentRange);
            if (rangeStart != null && rangeStart != existingLen) {
              await response.stream.drain<void>();
              await _deleteIfExists(partFile);
              throw const _RetryableTransferException(
                'Server range offset mismatch — restarting cleanly.',
              );
            }
            appending = existingLen > 0;
            received = existingLen;
            totalBytes =
                parseTotalBytesFromContentRange(contentRange) ?? totalBytes;
          } else if (response.statusCode == 200) {
            appending = false;
            received = 0;
            if (response.contentLength != null && response.contentLength! > 0) {
              totalBytes = response.contentLength;
            }
          } else if (response.statusCode >= 500 || response.statusCode == 429) {
            await response.stream.drain<void>();
            throw _RetryableTransferException(
              'Temporary server error (HTTP ${response.statusCode}).',
            );
          } else {
            await response.stream.drain<void>();
            throw _FatalTransferException(
              'Download rejected (HTTP ${response.statusCode}).',
            );
          }

          final sink = partFile.openWrite(
            mode: appending ? FileMode.append : FileMode.write,
          );
          final iterator = StreamIterator<List<int>>(response.stream);
          var lastUiTick = DateTime.now();
          var unflushedBytes = 0;

          try {
            while (true) {
              if (_cancelRequested || _pauseRequested) break;
              final hasNext =
                  await iterator.moveNext().timeout(chunkInactivityTimeout);
              if (!hasNext) break;
              final chunk = iterator.current;
              if (chunk.isEmpty) continue;
              sink.add(chunk);
              received += chunk.length;
              unflushedBytes += chunk.length;
              if (unflushedBytes >= 256 * 1024) {
                await sink.flush();
                unflushedBytes = 0;
              }
              final now = DateTime.now();
              if (now.difference(lastUiTick).inMilliseconds >= 120 ||
                  (totalBytes != null && received >= totalBytes)) {
                lastUiTick = now;
                downloadState.value = downloadState.value.copyWith(
                  phase: UpdateDownloadPhase.downloading,
                  downloadedBytes: received,
                  totalBytes: totalBytes,
                  clearStatusHint: true,
                );
              }
            }
          } finally {
            await iterator.cancel();
            await sink.flush();
            await sink.close();
          }

          if (_cancelRequested) {
            await _deleteIfExists(partFile);
            downloadState.value = const UpdateDownloadState.idle();
            return null;
          }
          if (_pauseRequested) {
            downloadState.value = UpdateDownloadState(
              phase: UpdateDownloadPhase.paused,
              tagName: release.tagName,
              downloadedBytes: received,
              totalBytes: totalBytes,
              expectedSha256: expectedSha256,
              statusHint: 'Paused — tap Resume to continue',
            );
            return null;
          }

          // Guard against premature EOF without server error
          if (totalBytes != null && received < totalBytes) {
            throw _RetryableTransferException(
              'Connection interrupted at ${(received / (1024 * 1024)).toStringAsFixed(1)} MB.',
            );
          }
          break;
        } on _FatalTransferException {
          rethrow;
        } catch (err) {
          if (_cancelRequested) {
            await _deleteIfExists(partFile);
            downloadState.value = const UpdateDownloadState.idle();
            return null;
          }
          if (_pauseRequested) {
            final existing =
                await partFile.exists() ? await partFile.length() : 0;
            downloadState.value = UpdateDownloadState(
              phase: UpdateDownloadPhase.paused,
              tagName: release.tagName,
              downloadedBytes: existing,
              totalBytes: release.apkSizeBytes,
              expectedSha256: expectedSha256,
              statusHint: 'Paused — tap Resume to continue',
            );
            return null;
          }
          if (attempt >= maxRetries) {
            final safeReason = SafeErrorFormatter.format(
              err,
              fallback: 'network interrupted',
            );
            throw _RetryableTransferException(
              'Connection dropped ($safeReason). Your progress is saved — tap Resume Download.',
            );
          }
          attempt += 1;
          final existing =
              await partFile.exists() ? await partFile.length() : 0;
          downloadState.value = UpdateDownloadState(
            phase: UpdateDownloadPhase.downloading,
            tagName: release.tagName,
            downloadedBytes: existing,
            totalBytes: release.apkSizeBytes,
            expectedSha256: expectedSha256,
            attemptCount: attempt,
            statusHint:
                'Network interrupted — auto-retrying ($attempt/$maxRetries)...',
          );
          final waitMs =
              (retryBaseDelay.inMilliseconds * (1 << (attempt - 1)))
                  .clamp(250, 8000);
          await Future<void>.delayed(Duration(milliseconds: waitMs));
          // Refresh owned HTTP client after a drop so Wi-Fi <-> cellular
          // switches never reuse stale sockets bound to the previous network.
          if (ownsClient && !_cancelRequested && !_pauseRequested) {
            try {
              httpClient.close();
            } catch (_) {}
            httpClient = http.Client();
            _activeDownloadClient = httpClient;
          }
        }
      }

      // Final integrity verification before touching Android PackageInstaller
      final downloadedLen =
          await partFile.exists() ? await partFile.length() : 0;
      downloadState.value = UpdateDownloadState(
        phase: UpdateDownloadPhase.verifying,
        tagName: release.tagName,
        downloadedBytes: downloadedLen,
        totalBytes: release.apkSizeBytes ?? downloadedLen,
        expectedSha256: expectedSha256,
        statusHint: 'Verifying APK & SHA-256 checksum...',
      );

      final isValid = await _verifyApkFile(
        partFile,
        expectedSizeBytes: release.apkSizeBytes,
        expectedSha256: expectedSha256,
      );
      if (!isValid) {
        await _deleteIfExists(partFile);
        throw const _FatalTransferException(
          'Downloaded APK failed SHA-256 verification. Tap Retry to re-download cleanly.',
        );
      }

      await _deleteIfExists(finalFile);
      await partFile.rename(finalFile.path);

      final verifiedLen = await finalFile.length();
      final canInstall = !Platform.isAndroid ||
          await PlatformBridge.canRequestPackageInstalls();
      downloadState.value = UpdateDownloadState(
        phase: UpdateDownloadPhase.readyToInstall,
        tagName: release.tagName,
        downloadedBytes: verifiedLen,
        totalBytes: verifiedLen,
        expectedSha256: expectedSha256,
        localApkPath: finalFile.path,
        statusHint: 'SHA-256 verified · Ready to install in-place',
        needsInstallPermission: Platform.isAndroid && !canInstall,
      );
      return finalFile;
    } catch (e) {
      final savedLen = await partFile.exists() ? await partFile.length() : 0;
      downloadState.value = UpdateDownloadState(
        phase: UpdateDownloadPhase.error,
        tagName: release.tagName,
        downloadedBytes: savedLen,
        totalBytes: release.apkSizeBytes,
        expectedSha256: downloadState.value.expectedSha256,
        errorMessage: e.toString(),
      );
      return null;
    } finally {
      if (_activeDownloadClient == httpClient) {
        _activeDownloadClient = null;
      }
      if (ownsClient) {
        httpClient.close();
      }
    }
  }

  void pauseApkDownload() {
    _pauseRequested = true;
    _activeDownloadClient?.close();
    _activeDownloadClient = null;
  }

  Future<void> cancelApkDownload() async {
    _cancelRequested = true;
    _activeDownloadClient?.close();
    _activeDownloadClient = null;
    final tag = downloadState.value.tagName;
    if (!kIsWeb && tag != null) {
      try {
        final tempDir = await getTemporaryDirectory();
        final safeTag = tag.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
        await _deleteIfExists(
          File(p.join(tempDir.path, 'updates', 'Class-Snap-$safeTag.apk.part')),
        );
      } catch (_) {}
    }
    downloadState.value = const UpdateDownloadState.idle();
  }

  Future<ApkInstallLaunchStatus> installDownloadedApk() async {
    final path = downloadState.value.localApkPath;
    if (path == null || kIsWeb || !Platform.isAndroid) {
      return ApkInstallLaunchStatus.unsupported;
    }
    final status = await PlatformBridge.installApk(
      path,
      openSettingsIfNeeded: true,
    );
    if (status == ApkInstallLaunchStatus.needsPermission) {
      downloadState.value = downloadState.value.copyWith(
        needsInstallPermission: true,
        statusHint: 'Allow "Install unknown apps" once, then tap Install.',
      );
    } else if (status == ApkInstallLaunchStatus.launched) {
      downloadState.value = downloadState.value.copyWith(
        needsInstallPermission: false,
        statusHint: 'Installer opened — tap Update to upgrade in-place.',
      );
    }
    return status;
  }

  Future<void> refreshInstallPermissionFlag() async {
    final cur = downloadState.value;
    if (kIsWeb ||
        cur.phase != UpdateDownloadPhase.readyToInstall ||
        !Platform.isAndroid) {
      return;
    }
    final allowed = await PlatformBridge.canRequestPackageInstalls();
    if (cur.needsInstallPermission == allowed) {
      downloadState.value = cur.copyWith(needsInstallPermission: !allowed);
    }
  }

  static Future<void> _deleteIfExists(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  /// Launches a strictly verified GitHub URL in browser / external handler.
  static Future<bool> openVerifiedReleaseUrl(Uri uri) async {
    if (!isAllowedReleaseUri(uri)) return false;
    try {
      return await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      return false;
    }
  }
}
