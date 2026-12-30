import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

enum ApkInstallLaunchStatus {
  launched,
  needsPermission,
  unsupported,
  failed,
}

class DownloadsSaveResult {
  const DownloadsSaveResult({
    required this.uri,
    required this.displayPath,
  });

  final Uri uri;
  final String displayPath;
}

/// Native platform channel bridge for Android in-place APK installs,
/// MediaStore `Downloads/ClassSnap/` writes, and FileProvider sharing.
class PlatformBridge {
  PlatformBridge._();
  static const MethodChannel _channel =
      MethodChannel('com.example.class_snap/platform');

  static bool get _isAndroidNative {
    if (kIsWeb) return false;
    try {
      if (WidgetsBinding.instance.runtimeType.toString().contains('Test')) {
        return false;
      }
    } catch (_) {}
    return Platform.isAndroid;
  }

  static Future<bool> canRequestPackageInstalls() async {
    if (!_isAndroidNative) return false;
    try {
      final res =
          await _channel.invokeMethod<bool>('canRequestPackageInstalls');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> openInstallUnknownAppsSettings() async {
    if (!_isAndroidNative) return false;
    try {
      final res = await _channel
          .invokeMethod<bool>('openInstallUnknownAppsSettings');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<ApkInstallLaunchStatus> installApk(
    String filePath, {
    bool openSettingsIfNeeded = true,
  }) async {
    if (!_isAndroidNative) return ApkInstallLaunchStatus.unsupported;
    try {
      final status = await _channel.invokeMethod<String>('installApk', {
        'path': filePath,
        'openSettingsIfNeeded': openSettingsIfNeeded,
      });
      return switch (status) {
        'launched' => ApkInstallLaunchStatus.launched,
        'needs_permission' => ApkInstallLaunchStatus.needsPermission,
        _ => ApkInstallLaunchStatus.failed,
      };
    } catch (_) {
      return ApkInstallLaunchStatus.failed;
    }
  }

  static Future<DownloadsSaveResult?> saveFileToDownloads({
    required String sourcePath,
    required String fileName,
    required String mimeType,
    String subFolder = 'ClassSnap',
  }) async {
    if (!_isAndroidNative) return null;
    final raw = await _channel.invokeMapMethod<String, dynamic>(
      'saveFileToDownloads',
      {
        'sourcePath': sourcePath,
        'fileName': fileName,
        'mimeType': mimeType,
        'subFolder': subFolder,
      },
    );
    if (raw == null) return null;
    final uriStr = raw['uri'] as String?;
    final displayPath = raw['displayPath'] as String?;
    final uri = uriStr != null ? Uri.tryParse(uriStr) : null;
    if (uri == null || displayPath == null) return null;
    return DownloadsSaveResult(uri: uri, displayPath: displayPath);
  }

  static Future<bool> setSecureScreen(bool enabled) async {
    if (!_isAndroidNative) return false;
    try {
      final res = await _channel.invokeMethod<bool>(
        'setSecureScreen',
        {'enabled': enabled},
      );
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> shareFile({
    required String path,
    required String mimeType,
    required String title,
    String? text,
  }) async {
    if (!_isAndroidNative) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('shareFile', {
        'path': path,
        'mimeType': mimeType,
        'title': title,
        if (text != null) 'text': text,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }
}
