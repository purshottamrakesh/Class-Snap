import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../updates/app_update_service.dart';

/// Friendly Bento modal sheet for regular & new users to share feedback
/// via email and support Class Snap with a GitHub repository star.
class FeedbackSheet extends StatefulWidget {
  const FeedbackSheet({super.key});

  static const String feedbackEmail = 'purshottamrakesh0@gmail.com';
  static final Uri repoUri = Uri.parse(
    'https://github.com/purshottamrakesh/Class-Snap',
  );

  static Future<void> show(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;

    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: bg,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetRadius),
        ),
        side: BorderSide(color: border),
      ),
      builder: (_) => const FeedbackSheet(),
    );
  }

  @override
  State<FeedbackSheet> createState() => _FeedbackSheetState();
}

class _FeedbackSheetState extends State<FeedbackSheet> {
  static const List<String> _topics = [
    'Love it!',
    'Useful',
    'Feature Idea',
    'Bug Report',
  ];

  final _messageCtrl = TextEditingController();
  String _selectedTopic = _topics.first;

  @override
  void dispose() {
    _messageCtrl.dispose();
    super.dispose();
  }

  Future<void> _openRepoForStar() async {
    HapticFeedback.mediumImpact();
    var opened = false;
    try {
      opened = await launchUrl(
        FeedbackSheet.repoUri,
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      opened = false;
    }
    if (!opened && mounted) {
      await Clipboard.setData(
        ClipboardData(text: FeedbackSheet.repoUri.toString()),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('GitHub repo link copied to clipboard.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _sendEmailFeedback() async {
    HapticFeedback.selectionClick();
    final msg = _messageCtrl.text.trim();
    final body = [
      'App Version: Class Snap v${AppUpdateService.currentVersion} (build ${AppUpdateService.currentBuild})',
      'Category: $_selectedTopic',
      '',
      if (msg.isNotEmpty) msg else 'Feedback / Suggestion:',
    ].join('\n');

    final mailUri = Uri(
      scheme: 'mailto',
      path: FeedbackSheet.feedbackEmail,
      queryParameters: {
        'subject': 'Class Snap Feedback ($_selectedTopic)',
        'body': body,
      },
    );

    var launched = false;
    try {
      launched = await launchUrl(
        mailUri,
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      launched = false;
    }

    if (!launched && mounted) {
      await Clipboard.setData(
        const ClipboardData(text: FeedbackSheet.feedbackEmail),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Copied ${FeedbackSheet.feedbackEmail} — send your feedback from any mail app!',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _copyEmail() async {
    HapticFeedback.selectionClick();
    await Clipboard.setData(
      const ClipboardData(text: FeedbackSheet.feedbackEmail),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Copied ${FeedbackSheet.feedbackEmail}'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final elev = isDark ? AppColors.darkSurfaceElevated : AppColors.lightCanvas;
    final muted = isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted;

    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          14,
          20,
          MediaQuery.viewInsetsOf(context).bottom + 24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: border,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: AppColors.amber.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(
                      color: AppColors.amber.withValues(alpha: 0.4),
                    ),
                  ),
                  child: const Icon(
                    Icons.star_rounded,
                    color: AppColors.amber,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Share Feedback & Support',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      Text(
                        'Like Class Snap? Share your thoughts or star us on GitHub.',
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: muted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // Direct Star on GitHub card
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.amber.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
                border: Border.all(
                  color: AppColors.amber.withValues(alpha: 0.35),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Support on GitHub',
                          style: Theme.of(context)
                              .textTheme
                              .titleSmall
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'github.com/purshottamrakesh/Class-Snap',
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: muted),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton.icon(
                    onPressed: _openRepoForStar,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.amber,
                      foregroundColor: const Color(0xFF090B10),
                    ),
                    icon: const Icon(Icons.star_rounded, size: 17),
                    label: const Text('Star Repo'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // Quick category chips
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final topic in _topics)
                  ChoiceChip(
                    selected: _selectedTopic == topic,
                    selectedColor: AppColors.indigo,
                    backgroundColor: elev,
                    side: BorderSide(
                      color: _selectedTopic == topic
                          ? AppColors.indigo
                          : border,
                    ),
                    label: Text(
                      topic,
                      style: TextStyle(
                        color: _selectedTopic == topic
                            ? Colors.white
                            : (isDark
                                ? AppColors.darkTextPrimary
                                : AppColors.lightTextPrimary),
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    onSelected: (_) {
                      HapticFeedback.selectionClick();
                      setState(() => _selectedTopic = topic);
                    },
                  ),
              ],
            ),
            const SizedBox(height: 12),

            TextField(
              controller: _messageCtrl,
              minLines: 2,
              maxLines: 4,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: 'Share your thoughts, bugs, or feature ideas',
                hintText: 'Write a quick note for the developer...',
                filled: true,
                fillColor: elev,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
                ),
              ),
            ),
            const SizedBox(height: 14),

            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.spaceBetween,
              children: [
                FilledButton.icon(
                  onPressed: _sendEmailFeedback,
                  icon: const Icon(Icons.mail_outline_rounded, size: 18),
                  label: const Text('Send Feedback Email'),
                ),
                OutlinedButton.icon(
                  onPressed: _copyEmail,
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text(FeedbackSheet.feedbackEmail),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
