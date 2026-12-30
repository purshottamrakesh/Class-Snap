import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/permissions/permissions_sheet.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_theme.dart';
import '../providers/assistant_provider.dart';
import '../services/byok_ai_service.dart';

/// Modal bottom sheet to configure optional encrypted BYOK AI settings.
class ByokSettingsSheet extends ConsumerStatefulWidget {
  const ByokSettingsSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const ByokSettingsSheet(),
    );
  }

  @override
  ConsumerState<ByokSettingsSheet> createState() => _ByokSettingsSheetState();
}

class _ByokSettingsSheetState extends ConsumerState<ByokSettingsSheet> {
  late AiProviderType _provider;
  late TextEditingController _keyController;
  late TextEditingController _ollamaUrlController;
  late TextEditingController _ollamaModelController;
  bool _obscureKey = true;
  bool _initialized = false;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    _provider = AiProviderType.localOnly;
    _keyController = TextEditingController();
    _ollamaUrlController = TextEditingController(text: 'http://10.0.2.2:11434');
    _ollamaModelController = TextEditingController(text: 'llama3.2:3b');
  }

  @override
  void dispose() {
    _keyController.dispose();
    _ollamaUrlController.dispose();
    _ollamaModelController.dispose();
    super.dispose();
  }

  void _syncInitial(ByokSettings settings) {
    if (_initialized) return;
    _initialized = true;
    _provider = settings.provider;
    _keyController.text = settings.apiKey;
    _ollamaUrlController.text = settings.ollamaUrl;
    _ollamaModelController.text = settings.ollamaModel;
  }

  Future<void> _save() async {
    setState(() => _validationError = null);

    if (_provider == AiProviderType.ollama) {
      try {
        ByokAiService.validateOllamaUri(_ollamaUrlController.text);
      } on FormatException catch (e) {
        setState(() => _validationError = e.message);
        return;
      }
      if (_ollamaModelController.text.trim().isEmpty) {
        setState(() => _validationError = 'Enter an Ollama model name.');
        return;
      }
    } else if ((_provider == AiProviderType.gemini ||
            _provider == AiProviderType.groq) &&
        _keyController.text.trim().isEmpty) {
      setState(() => _validationError = 'Paste an API key or choose On-Device Only.');
      return;
    }

    HapticFeedback.mediumImpact();
    await ref.read(byokSettingsProvider.notifier).updateSettings(
          ByokSettings(
            provider: _provider,
            apiKey: _keyController.text,
            ollamaUrl: _ollamaUrlController.text,
            ollamaModel: _ollamaModelController.text,
          ),
        );
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final settingsAsync = ref.watch(byokSettingsProvider);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;

    settingsAsync.whenData(_syncInitial);

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Container(
        decoration: BoxDecoration(
          color: bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border.all(color: border),
        ),
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: border,
                    borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  const Icon(Icons.key_rounded, color: AppColors.indigo, size: 22),
                  const SizedBox(width: 10),
                  Text(
                    'AI & Privacy (₹0 BYOK)',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                kIsWeb
                    ? 'Notes stay in this browser session. Optional BYOK keys stay in memory only (never stored in cookies/localStorage).'
                    : 'All notes & retrieval stay 100% on your phone. Optional BYOK keys are stored encrypted in Android Keystore / iOS Keychain.',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
                onPressed: () {
                  Navigator.pop(context);
                  PermissionsSheet.show(context);
                },
                icon: const Icon(Icons.verified_user_rounded, size: 17),
                label: const Text('Manage Camera, Voice, Storage & Alerts'),
              ),
              const SizedBox(height: 14),
              RadioGroup<AiProviderType>(
                groupValue: _provider,
                onChanged: (val) {
                  if (val == null) return;
                  HapticFeedback.selectionClick();
                  setState(() {
                    _provider = val;
                    _validationError = null;
                  });
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final p in AiProviderType.values)
                      RadioListTile<AiProviderType>(
                        value: p,
                        activeColor: AppColors.indigo,
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(
                          p.label,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                  ],
                ),
              ),
              if (_provider == AiProviderType.gemini ||
                  _provider == AiProviderType.groq) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _keyController,
                  obscureText: _obscureKey,
                  autocorrect: false,
                  enableSuggestions: false,
                  autofillHints: const [],
                  decoration: InputDecoration(
                    labelText: _provider == AiProviderType.gemini
                        ? 'Google AI Studio Key (sent via header)'
                        : 'Groq API Key',
                    hintText: 'Paste your personal free key',
                    border: OutlineInputBorder(
                      borderRadius:
                          BorderRadius.circular(AppTheme.innerTileRadius),
                    ),
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscureKey
                            ? Icons.visibility_off_rounded
                            : Icons.visibility_rounded,
                      ),
                      onPressed: () =>
                          setState(() => _obscureKey = !_obscureKey),
                    ),
                  ),
                ),
              ],
              if (_provider == AiProviderType.ollama) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _ollamaUrlController,
                  decoration: InputDecoration(
                    labelText: 'Ollama Base URL (LAN / localhost / https)',
                    hintText: 'http://10.0.2.2:11434',
                    border: OutlineInputBorder(
                      borderRadius:
                          BorderRadius.circular(AppTheme.innerTileRadius),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _ollamaModelController,
                  decoration: InputDecoration(
                    labelText: 'Model Name',
                    hintText: 'llama3.2:3b',
                    border: OutlineInputBorder(
                      borderRadius:
                          BorderRadius.circular(AppTheme.innerTileRadius),
                    ),
                  ),
                ),
              ],
              if (_validationError != null) ...[
                const SizedBox(height: 10),
                Text(
                  _validationError!,
                  style: const TextStyle(
                    color: AppColors.coral,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(height: 18),
              Row(
                children: [
                  TextButton(
                    onPressed: () async {
                      await ref.read(byokSettingsProvider.notifier).clearKey();
                      if (context.mounted) Navigator.pop(context);
                    },
                    child: const Text(
                      'Reset to Local',
                      style: TextStyle(color: AppColors.coral),
                    ),
                  ),
                  const Spacer(),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.indigo,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.circular(AppTheme.pillRadius),
                      ),
                    ),
                    onPressed: _save,
                    child: const Text('Save Settings'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
