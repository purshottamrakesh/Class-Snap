import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

class AppReleaseInfo {
  const AppReleaseInfo({
    required this.version,
    required this.tagName,
    required this.title,
    required this.notes,
    required this.releasePageUri,
    this.apkDownloadUri,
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

/// Safe, zero-telemetry GitHub Releases update checker for Class Snap.
///
/// Future app updates, billing rollouts, or schema upgrades can simply ship a
/// GitHub Release (with an optional `<!-- class_snap_meta:{...} -->` JSON
/// block in release notes). Existing installs never crash if offline or if no
/// release exists yet, and all download links are restricted to verified
/// HTTPS GitHub domains for this repository.
class AppUpdateService {
  AppUpdateService._();
  static final AppUpdateService instance = AppUpdateService._();

  static const String currentVersion = '1.2.3';
  static const int currentBuild = 6;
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

  /// Reactive latest update state observed by Dashboard banner & chips.
  final ValueNotifier<UpdateCheckResult?> latestResult =
      ValueNotifier<UpdateCheckResult?>(null);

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
        if (name.endsWith('.apk') && apkUri == null) {
          apkUri = parsed;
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
  ///
  /// Uses a short 2-minute cooldown between online checks (and retries immediately
  /// if the prior attempt failed offline), and marks a tag prompted so the
  /// modal sheet auto-opens once per newly discovered release while keeping
  /// [latestResult] live for the persistent Dashboard update pill.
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
