import 'package:flutter/foundation.dart';

/// Scrubs internal paths, database names, SQL snippets, URLs, tokens, and stack
/// traces from exceptions before displaying errors to end users.
class SafeErrorFormatter {
  SafeErrorFormatter._();

  static final RegExp _stackTracePattern = RegExp(
    r'(#\d+\s+.*|at\s+\S+\(.*\))',
    multiLine: true,
  );
  static final RegExp _windowsPathPattern = RegExp(r'[A-Za-z]:\\[^\s"<>]+');
  static final RegExp _unixPathPattern = RegExp(
    r'(?:/data/|/storage/|/sdcard/|/var/|/private/|/Users/|/home/|/tmp/|/cache/)[^\s"<>]+',
  );
  static final RegExp _urlPattern = RegExp(r'https?://[^\s"<>]+');
  static final RegExp _sensitiveKeywordPattern = RegExp(
    r'(sqlite|sqflite|class_snap\.db|\.db\b|exception|stack\s*trace|package:|methodchannel|missingpluginexception|errno|permission\s*denied\s*at|os\s*error|errno\s*=|foreign\s+key|syntax\s+error|column\s+|table\s+|pragma|content://|file://)',
    caseSensitive: false,
  );

  /// Returns a safe, user-facing string for [error].
  ///
  /// For expected user-facing validation errors (e.g. `FormatException` with a
  /// clean message containing no paths/DB details), preserves the brief message.
  /// Otherwise returns [fallback].
  static String format(
    Object? error, {
    String fallback = 'Something went wrong. Please try again.',
  }) {
    if (error == null) return fallback;

    final raw = error.toString().trim();
    if (raw.isEmpty) return fallback;

    // Only consider allowing short, clean FormatException / StateError messages
    // created explicitly for user validation (like backup rejection reasons).
    if (error is FormatException) {
      final msg = sanitizeText(error.message);
      if (msg.isNotEmpty &&
          msg.length <= 160 &&
          !_containsInternalLeak(error.message)) {
        return msg;
      }
      return fallback;
    }

    if (kDebugMode) {
      // Never print full secrets or raw payloads; keep debug hint minimal.
      debugPrint('SafeErrorFormatter masked internal error (${error.runtimeType}).');
    }

    return fallback;
  }

  /// Strips filesystem paths, URLs, DB references, and stack trace fragments
  /// from an arbitrary error message string.
  static String sanitizeText(String raw) {
    var clean = raw
        .replaceAll(_stackTracePattern, '')
        .replaceAll(_windowsPathPattern, '[path]')
        .replaceAll(_unixPathPattern, '[path]')
        .replaceAll(_urlPattern, '[link]')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    if (clean.toLowerCase().startsWith('formatexception:')) {
      clean = clean.substring('formatexception:'.length).trim();
    }
    if (clean.toLowerCase().startsWith('exception:')) {
      clean = clean.substring('exception:'.length).trim();
    }
    if (clean.length > 180) {
      clean = '${clean.substring(0, 177)}...';
    }
    return clean;
  }

  static bool _containsInternalLeak(String text) {
    if (_windowsPathPattern.hasMatch(text) ||
        _unixPathPattern.hasMatch(text) ||
        _stackTracePattern.hasMatch(text) ||
        _urlPattern.hasMatch(text) ||
        _sensitiveKeywordPattern.hasMatch(text)) {
      return true;
    }
    return false;
  }
}
