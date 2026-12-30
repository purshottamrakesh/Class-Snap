import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import 'app_lock_service.dart';

/// Prompts the user to verify their existing App PIN before unlocking sensitive
/// actions such as BYOK AI Settings or Vault Backup/Restore.
Future<bool> ensurePinVerifiedIfEnabled(
  BuildContext context, {
  String reason = 'Enter your Class Snap PIN to continue',
}) async {
  await AppLockService.instance.loadIfNeeded();
  if (!AppLockService.instance.pinEnabled.value) return true;
  if (!context.mounted) return false;

  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (_) => _PinVerifyDialog(reason: reason),
  );
  return ok == true;
}

/// Shows modal dialog to configure a new 4–8 digit App PIN Lock.
Future<bool> showSetAppPinDialog(BuildContext context) async {
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (_) => const _PinSetupDialog(),
  );
  return ok == true;
}

/// Full-screen Bento privacy gate shown on cold launch or >60s background resume
/// whenever opt-in PIN Lock is enabled.
class AppLockOverlay extends StatefulWidget {
  const AppLockOverlay({super.key});

  @override
  State<AppLockOverlay> createState() => _AppLockOverlayState();
}

class _AppLockOverlayState extends State<AppLockOverlay> {
  final _controller = TextEditingController();
  String? _error;
  bool _checking = false;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _ensureTimer();
  }

  @override
  void dispose() {
    _tick?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _ensureTimer() {
    _tick?.cancel();
    if (AppLockService.instance.remainingLockout() > Duration.zero) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        if (AppLockService.instance.remainingLockout() <= Duration.zero) {
          _tick?.cancel();
          setState(() => _error = null);
        } else {
          setState(() {});
        }
      });
    }
  }

  Future<void> _unlock() async {
    if (_checking) return;
    final pin = _controller.text.trim();
    if (!AppLockService.isValidPinFormat(pin)) {
      setState(() => _error = 'Enter your 4–8 digit PIN.');
      return;
    }
    setState(() {
      _checking = true;
      _error = null;
    });
    final res = await AppLockService.instance.verifyPin(pin);
    if (!mounted) return;
    setState(() => _checking = false);
    if (res.ok) {
      HapticFeedback.mediumImpact();
      _controller.clear();
      return;
    }
    HapticFeedback.heavyImpact();
    _controller.clear();
    if (res.lockout > Duration.zero) {
      _ensureTimer();
      setState(
        () => _error =
            'Too many attempts. Locked for ${res.lockout.inSeconds}s.',
      );
    } else {
      setState(
        () => _error =
            'Incorrect PIN (${res.remainingAttempts} attempt${res.remainingAttempts == 1 ? '' : 's'} left).',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final lockout = AppLockService.instance.remainingLockout();
    final isLockedOut = lockout > Duration.zero;
    return ColoredBox(
      color: AppColors.darkCanvas,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: AppColors.darkSurface,
                  borderRadius: BorderRadius.circular(AppTheme.cardRadius),
                  border: Border.all(
                    color: AppColors.indigo.withValues(alpha: 0.35),
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        color: AppColors.indigo.withValues(alpha: 0.16),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: AppColors.indigo.withValues(alpha: 0.5),
                        ),
                      ),
                      child: const Icon(
                        Icons.lock_rounded,
                        color: AppColors.indigo,
                        size: 28,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Semantics(
                      header: true,
                      child: Text(
                        'Class Snap Locked',
                        style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                              color: AppColors.darkTextPrimary,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      isLockedOut
                          ? 'Cooldown active · Try again in ${lockout.inSeconds}s'
                          : 'Enter your private vault PIN to continue.',
                      textAlign: TextAlign.center,
                      style: AppTypography.tabular(
                        const TextStyle(
                          color: AppColors.darkTextMuted,
                          fontSize: 13.5,
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    TextField(
                      controller: _controller,
                      enabled: !isLockedOut && !_checking,
                      obscureText: true,
                      autofocus: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      autofillHints: const [],
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(8),
                      ],
                      textAlign: TextAlign.center,
                      style: AppTypography.tabular(
                        const TextStyle(
                          color: AppColors.darkTextPrimary,
                          fontSize: 22,
                          letterSpacing: 8,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      decoration: InputDecoration(
                        labelText: 'Vault PIN (4–8 digits)',
                        labelStyle: const TextStyle(
                          color: AppColors.darkTextMuted,
                        ),
                        hintText: '••••',
                        hintStyle: const TextStyle(
                          color: AppColors.darkTextMuted,
                          letterSpacing: 8,
                        ),
                        filled: true,
                        fillColor: AppColors.darkSurfaceElevated,
                        border: OutlineInputBorder(
                          borderRadius:
                              BorderRadius.circular(AppTheme.innerTileRadius),
                          borderSide:
                              const BorderSide(color: AppColors.darkBorder),
                        ),
                      ),
                      onSubmitted: (_) => _unlock(),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 10),
                      Semantics(
                        container: true,
                        liveRegion: true,
                        child: Text(
                          _error!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: AppColors.coral,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 18),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF4F46E5),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius:
                                BorderRadius.circular(AppTheme.pillRadius),
                          ),
                        ),
                        onPressed:
                            (isLockedOut || _checking) ? null : _unlock,
                        child: _checking
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Text('Unlock Vault'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PinVerifyDialog extends StatefulWidget {
  const _PinVerifyDialog({required this.reason});
  final String reason;

  @override
  State<_PinVerifyDialog> createState() => _PinVerifyDialogState();
}

class _PinVerifyDialogState extends State<_PinVerifyDialog> {
  final _ctrl = TextEditingController();
  String? _error;
  bool _checking = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_checking) return;
    final pin = _ctrl.text.trim();
    if (!AppLockService.isValidPinFormat(pin)) {
      setState(() => _error = 'Enter your 4–8 digit PIN.');
      return;
    }
    setState(() {
      _checking = true;
      _error = null;
    });
    final res = await AppLockService.instance.verifyPin(
      pin,
      unlockIfValid: false,
    );
    if (!mounted) return;
    if (res.ok) {
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      _checking = false;
      _error = res.lockout > Duration.zero
          ? 'Locked for ${res.lockout.inSeconds}s after too many tries.'
          : 'Incorrect PIN (${res.remainingAttempts} left).';
    });
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return AlertDialog(
      backgroundColor: isDark ? AppColors.darkSurface : AppColors.lightSurface,
      title: const Text('Verify Vault PIN'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.reason, style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 12),
            TextField(
              controller: _ctrl,
              obscureText: true,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              autofillHints: const [],
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(8),
              ],
              decoration: const InputDecoration(
                labelText: 'PIN',
                hintText: '4–8 digits',
              ),
              onSubmitted: (_) => _submit(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Semantics(
                container: true,
                liveRegion: true,
                child: Text(
                  _error!,
                  style: const TextStyle(color: AppColors.coral, fontSize: 12),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _checking ? null : _submit,
          child: const Text('Verify'),
        ),
      ],
    );
  }
}

class _PinSetupDialog extends StatefulWidget {
  const _PinSetupDialog();

  @override
  State<_PinSetupDialog> createState() => _PinSetupDialogState();
}

class _PinSetupDialogState extends State<_PinSetupDialog> {
  final _pinCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _pinCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final p1 = _pinCtrl.text.trim();
    final p2 = _confirmCtrl.text.trim();
    if (!AppLockService.isValidPinFormat(p1)) {
      setState(() => _error = 'Choose a 4 to 8 digit numeric PIN.');
      return;
    }
    if (p1 != p2) {
      setState(() => _error = 'PIN entries do not match.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    await AppLockService.instance.setPin(p1);
    if (!mounted) return;
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return AlertDialog(
      backgroundColor: isDark ? AppColors.darkSurface : AppColors.lightSurface,
      title: const Text('Set App Vault PIN'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Stored as a salted SHA-256 hash inside device Keystore/Keychain. Locks on cold launch, >60s background return, and before Backup/BYOK.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _pinCtrl,
              obscureText: true,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              autofillHints: const [],
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(8),
              ],
              decoration: const InputDecoration(
                labelText: 'New PIN (4–8 digits)',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _confirmCtrl,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              autofillHints: const [],
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(8),
              ],
              decoration: const InputDecoration(
                labelText: 'Confirm PIN',
              ),
              onSubmitted: (_) => _save(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Semantics(
                container: true,
                liveRegion: true,
                child: Text(
                  _error!,
                  style: const TextStyle(color: AppColors.coral, fontSize: 12),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: const Text('Enable Lock'),
        ),
      ],
    );
  }
}
