import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../platform/platform_bridge.dart';

/// Pure-Dart opt-in App PIN Lock & Screenshot Shield service.
///
/// Security design:
/// - Opt-in (disabled by default so onboarding remains frictionless).
/// - Uses a 16-byte CSPRNG salt + iterated SHA-256 hash stored only in
///   Android Keystore / iOS Keychain via `flutter_secure_storage`
///   (RAM-only on Web preview). Never stores the plaintext PIN anywhere.
/// - Constant-time digest comparison.
/// - Exponential lockout after 5 consecutive failed attempts:
///   5 -> 30s, 6 -> 60s, 7+ -> 300s.
/// - Locks on cold launch and after >60s spent in background.
class AppLockService {
  AppLockService._();
  static final AppLockService instance = AppLockService._();

  static const _storage = FlutterSecureStorage();
  static const _kPinHash = 'class_snap_pin_hash_v1';
  static const _kPinSalt = 'class_snap_pin_salt_v1';
  static const _kFailedAttempts = 'class_snap_pin_failed_v1';
  static const _kLockoutUntil = 'class_snap_pin_lockout_until_v1';
  static const _kSecureScreen = 'class_snap_secure_screen_v1';

  static const int maxFreeAttempts = 5;
  static const int _hashRounds = 4000;
  static const Duration backgroundLockThreshold = Duration(seconds: 60);

  final ValueNotifier<bool> pinEnabled = ValueNotifier<bool>(false);
  final ValueNotifier<bool> isLocked = ValueNotifier<bool>(false);
  final ValueNotifier<bool> secureScreenEnabled = ValueNotifier<bool>(false);

  String? _memHash;
  String? _memSalt;
  int _failedAttempts = 0;
  DateTime? _lockoutUntil;
  DateTime? _backgroundedAt;
  bool _loaded = false;

  bool get _isMobileNative {
    if (kIsWeb) return false;
    try {
      if (WidgetsBinding.instance.runtimeType.toString().contains('Test')) {
        return false;
      }
    } catch (_) {}
    return Platform.isAndroid || Platform.isIOS;
  }

  /// Validates that [pin] is 4–8 ASCII digits.
  static bool isValidPinFormat(String pin) =>
      RegExp(r'^\d{4,8}$').hasMatch(pin.trim());

  /// Computes lockout duration based on total consecutive [failedAttempts].
  @visibleForTesting
  static Duration computeLockoutDuration(int failedAttempts) {
    if (failedAttempts < maxFreeAttempts) return Duration.zero;
    if (failedAttempts == maxFreeAttempts) return const Duration(seconds: 30);
    if (failedAttempts == maxFreeAttempts + 1) {
      return const Duration(seconds: 60);
    }
    return const Duration(seconds: 300);
  }

  /// Generates a 16-byte CSPRNG hex salt.
  @visibleForTesting
  static String generateSaltHex() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  /// Computes an iterated salted SHA-256 hex digest using [saltHex].
  @visibleForTesting
  static String hashPin(String pin, String saltHex) {
    final saltBytes = utf8.encode(saltHex);
    final pinBytes = utf8.encode(pin.trim());
    List<int> digest = sha256.convert([...saltBytes, ...pinBytes]).bytes;
    for (var i = 1; i < _hashRounds; i++) {
      digest = sha256.convert([...digest, ...saltBytes, ...pinBytes]).bytes;
    }
    return digest.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  /// Constant-time comparison between two hex strings.
  @visibleForTesting
  static bool constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  int get failedAttempts => _failedAttempts;

  Duration remainingLockout({DateTime? now}) {
    final until = _lockoutUntil;
    if (until == null) return Duration.zero;
    final current = now ?? DateTime.now();
    if (!until.isAfter(current)) return Duration.zero;
    return until.difference(current);
  }

  Future<void> loadIfNeeded() async {
    if (_loaded) return;
    _loaded = true;
    if (!_isMobileNative) return;
    try {
      final hash = await _storage.read(key: _kPinHash);
      final salt = await _storage.read(key: _kPinSalt);
      final failedStr = await _storage.read(key: _kFailedAttempts);
      final lockoutStr = await _storage.read(key: _kLockoutUntil);
      final secureStr = await _storage.read(key: _kSecureScreen);

      _memHash = (hash != null && hash.isNotEmpty) ? hash : null;
      _memSalt = (salt != null && salt.isNotEmpty) ? salt : null;
      _failedAttempts = int.tryParse(failedStr ?? '') ?? 0;
      final lockoutMs = int.tryParse(lockoutStr ?? '');
      _lockoutUntil = lockoutMs != null
          ? DateTime.fromMillisecondsSinceEpoch(lockoutMs)
          : null;

      final enabled = _memHash != null && _memSalt != null;
      pinEnabled.value = enabled;
      // Cold launch locks automatically whenever PIN Lock is enabled.
      isLocked.value = enabled;

      final shield = secureStr == 'true';
      secureScreenEnabled.value = shield;
      if (shield) {
        await PlatformBridge.setSecureScreen(true);
      }
    } catch (_) {}
  }

  void onAppBackgrounded({DateTime? now}) {
    _backgroundedAt = now ?? DateTime.now();
  }

  void onAppResumed({DateTime? now}) {
    final bg = _backgroundedAt;
    _backgroundedAt = null;
    if (!pinEnabled.value || bg == null) return;
    final elapsed = (now ?? DateTime.now()).difference(bg);
    if (elapsed >= backgroundLockThreshold) {
      isLocked.value = true;
    }
  }

  /// Sets or replaces the opt-in App PIN.
  Future<void> setPin(String pin) async {
    if (!isValidPinFormat(pin)) {
      throw const FormatException('PIN must be 4 to 8 digits.');
    }
    final salt = generateSaltHex();
    final hash = hashPin(pin, salt);
    _memSalt = salt;
    _memHash = hash;
    _failedAttempts = 0;
    _lockoutUntil = null;
    pinEnabled.value = true;
    isLocked.value = false;

    if (_isMobileNative) {
      try {
        await _storage.write(key: _kPinSalt, value: salt);
        await _storage.write(key: _kPinHash, value: hash);
        await _storage.delete(key: _kFailedAttempts);
        await _storage.delete(key: _kLockoutUntil);
      } catch (_) {}
    }
  }

  /// Disables App PIN Lock (callers must verify current PIN first in UI).
  Future<void> disablePin() async {
    _memSalt = null;
    _memHash = null;
    _failedAttempts = 0;
    _lockoutUntil = null;
    pinEnabled.value = false;
    isLocked.value = false;

    if (_isMobileNative) {
      try {
        await _storage.delete(key: _kPinSalt);
        await _storage.delete(key: _kPinHash);
        await _storage.delete(key: _kFailedAttempts);
        await _storage.delete(key: _kLockoutUntil);
      } catch (_) {}
    }
  }

  /// Verifies [pin] against the stored salted hash with rate-limit lockout.
  Future<({bool ok, Duration lockout, int remainingAttempts})> verifyPin(
    String pin, {
    DateTime? now,
    bool unlockIfValid = true,
  }) async {
    await loadIfNeeded();
    final current = now ?? DateTime.now();

    final activeLock = remainingLockout(now: current);
    if (activeLock > Duration.zero) {
      return (ok: false, lockout: activeLock, remainingAttempts: 0);
    }

    if (_memHash == null || _memSalt == null) {
      return (ok: true, lockout: Duration.zero, remainingAttempts: maxFreeAttempts);
    }

    final candidate = hashPin(pin, _memSalt!);
    if (constantTimeEquals(candidate, _memHash!)) {
      _failedAttempts = 0;
      _lockoutUntil = null;
      if (unlockIfValid) isLocked.value = false;
      if (_isMobileNative) {
        try {
          await _storage.delete(key: _kFailedAttempts);
          await _storage.delete(key: _kLockoutUntil);
        } catch (_) {}
      }
      return (ok: true, lockout: Duration.zero, remainingAttempts: maxFreeAttempts);
    }

    _failedAttempts += 1;
    final lockoutDur = computeLockoutDuration(_failedAttempts);
    if (lockoutDur > Duration.zero) {
      _lockoutUntil = current.add(lockoutDur);
    }
    if (_isMobileNative) {
      try {
        await _storage.write(
          key: _kFailedAttempts,
          value: '$_failedAttempts',
        );
        if (_lockoutUntil != null) {
          await _storage.write(
            key: _kLockoutUntil,
            value: '${_lockoutUntil!.millisecondsSinceEpoch}',
          );
        }
      } catch (_) {}
    }

    final remaining = (maxFreeAttempts - _failedAttempts).clamp(0, maxFreeAttempts);
    return (ok: false, lockout: lockoutDur, remainingAttempts: remaining);
  }

  /// Toggles Android `FLAG_SECURE` screenshot/screen-recording shield.
  Future<void> setSecureScreen(bool enabled) async {
    secureScreenEnabled.value = enabled;
    if (_isMobileNative) {
      try {
        await _storage.write(
          key: _kSecureScreen,
          value: enabled ? 'true' : 'false',
        );
      } catch (_) {}
      await PlatformBridge.setSecureScreen(enabled);
    }
  }

  @visibleForTesting
  void resetForTesting() {
    _memHash = null;
    _memSalt = null;
    _failedAttempts = 0;
    _lockoutUntil = null;
    _backgroundedAt = null;
    _loaded = true;
    pinEnabled.value = false;
    isLocked.value = false;
    secureScreenEnabled.value = false;
  }
}
