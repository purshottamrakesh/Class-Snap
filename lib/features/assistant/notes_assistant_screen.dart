import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/database/models/note_item.dart';
import '../../../core/database/models/subject.dart';
import '../../../core/permissions/permission_service.dart';
import '../../../core/security/pin_lock_dialog.dart';
import '../../../core/security/safe_error_formatter.dart';
import '../../../core/widgets/animated_sliding_segment.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_states.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/bento_surface.dart';
import '../dashboard/providers/subjects_provider.dart';
import '../dashboard/widgets/bento_subject_card.dart';
import 'providers/assistant_provider.dart';
import 'services/byok_ai_service.dart';
import 'widgets/byok_settings_sheet.dart';

/// Phase 2: NotebookLM-inspired On-Device Campus Notes Assistant.
///
/// Features:
/// - Sculpted pill switcher: Ask Notes (RAG) | Notes & PDFs
/// - Subject-scoped BM25 retrieval over private notes, PDFs, & slide notes
/// - Deterministic No-Answer Gate + glowing grounded citation cards
/// - Thinking shimmer pill + frosted passage inspector sheet
class NotesAssistantScreen extends ConsumerStatefulWidget {
  const NotesAssistantScreen({super.key, required this.subjectId});

  final int subjectId;

  @override
  ConsumerState<NotesAssistantScreen> createState() =>
      _NotesAssistantScreenState();
}

class _NotesAssistantScreenState extends ConsumerState<NotesAssistantScreen> {
  final TextEditingController _queryController = TextEditingController();
  final ScrollController _chatScrollController = ScrollController();
  int _activeTab = 0; // 0: Ask Notes, 1: Notes & PDFs
  bool _sending = false;
  bool _importingPdf = false;
  bool _hasInput = false;

  @override
  void initState() {
    super.initState();
    _queryController.addListener(() {
      final nonEmpty = _queryController.text.trim().isNotEmpty;
      if (nonEmpty != _hasInput) {
        setState(() => _hasInput = nonEmpty);
      }
    });
  }

  @override
  void dispose() {
    _queryController.dispose();
    _chatScrollController.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_chatScrollController.hasClients) {
        _chatScrollController.animateTo(
          _chatScrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  Future<void> _sendQuery([String? preset]) async {
    final text = (preset ?? _queryController.text).trim();
    if (text.isEmpty || _sending) return;

    if (preset == null) _queryController.clear();
    HapticFeedback.selectionClick();
    setState(() => _sending = true);

    try {
      await ref
          .read(chatHistoryProvider(widget.subjectId).notifier)
          .askQuestion(text);
      _scrollToBottom();
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _showNoteEditorSheet({NoteItem? existing}) async {
    final isEditing = existing != null;
    final isPdf = existing?.sourceType == NoteSourceType.pdf;
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final contentCtrl = TextEditingController(text: existing?.content ?? '');
    var saving = false;
    String? saveError;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        final bg = isDark ? AppColors.darkSurface : AppColors.lightSurface;
        final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
        return StatefulBuilder(
          builder: (ctx, setModalState) => Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
            child: Container(
              decoration: BoxDecoration(
                color: bg,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(24)),
                border: Border.all(color: border),
              ),
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isPdf
                          ? 'Extracted PDF Text'
                          : isEditing
                              ? 'Edit Course Note'
                              : 'New Course Note',
                      style: Theme.of(ctx).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      isPdf
                          ? 'Page-indexed locally (${existing!.pageCount} page(s)).'
                          : 'Automatically chunked & indexed locally for instant Q&A.',
                      style: Theme.of(ctx).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: titleCtrl,
                      readOnly: isPdf,
                      decoration: InputDecoration(
                        labelText: 'Note Title',
                        hintText: 'e.g. Unit 2 — Deadlock Prevention',
                        border: OutlineInputBorder(
                          borderRadius:
                              BorderRadius.circular(AppTheme.innerTileRadius),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: contentCtrl,
                      readOnly: isPdf,
                      minLines: 4,
                      maxLines: 10,
                      decoration: InputDecoration(
                        labelText: 'Content',
                        hintText:
                            'Paste or type lecture points, formulas, definitions...',
                        alignLabelWithHint: true,
                        border: OutlineInputBorder(
                          borderRadius:
                              BorderRadius.circular(AppTheme.innerTileRadius),
                        ),
                      ),
                    ),
                    if (!isPdf) ...[
                      if (saveError != null) ...[
                        const SizedBox(height: 10),
                        Text(
                          saveError!,
                          style: const TextStyle(
                            color: AppColors.coral,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: AppColors.indigo,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius:
                                  BorderRadius.circular(AppTheme.pillRadius),
                            ),
                          ),
                          onPressed: saving
                              ? null
                              : () async {
                                  if (contentCtrl.text.trim().isEmpty) {
                                    setModalState(
                                      () => saveError =
                                          'Enter study content before saving.',
                                    );
                                    return;
                                  }
                                  setModalState(() {
                                    saving = true;
                                    saveError = null;
                                  });
                                  try {
                                    final notifier = ref.read(
                                      notesBySubjectProvider(widget.subjectId)
                                          .notifier,
                                    );
                                    if (isEditing) {
                                      await notifier.updateTextNote(
                                        existing,
                                        title: titleCtrl.text,
                                        content: contentCtrl.text,
                                      );
                                    } else {
                                      await notifier.addTextNote(
                                        title: titleCtrl.text,
                                        content: contentCtrl.text,
                                      );
                                    }
                                    if (ctx.mounted) Navigator.pop(ctx);
                                  } catch (e) {
                                    if (ctx.mounted) {
                                      setModalState(() {
                                        saving = false;
                                        saveError = SafeErrorFormatter.format(
                                      e,
                                      fallback: 'Could not save note. Please try again.',
                                    );
                                      });
                                    }
                                  }
                                },
                          child: saving
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : Text(
                                  isEditing
                                      ? 'Update & Re-Index Note'
                                      : 'Save & Index Note',
                                ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );

    titleCtrl.dispose();
    contentCtrl.dispose();
  }

  Future<void> _importPdf() async {
    if (_importingPdf) return;
    setState(() => _importingPdf = true);

    try {
      await PermissionService.instance.ensureStoragePermission();
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['pdf'],
      );
      if (files.isEmpty) return;

      final file = files.first;
      final bytes = (!kIsWeb && file.path != null)
          ? await File(file.path!).readAsBytes()
          : await file.readAsBytes();

      await ref
          .read(notesBySubjectProvider(widget.subjectId).notifier)
          .importPdf(fileName: file.name, bytes: bytes);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Indexed PDF "${file.name}" locally!'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              SafeErrorFormatter.format(
                e,
                fallback: 'Could not import PDF. Please verify it is a valid text PDF.',
              ),
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _importingPdf = false);
    }
  }

  Future<void> _confirmClearHistory() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear chat history?'),
        content: const Text(
          'This removes all past Q&A messages for this subject while keeping your saved notes and PDFs.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.coral),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref
          .read(chatHistoryProvider(widget.subjectId).notifier)
          .clearHistory();
    }
  }

  void _showPassageInspector(SourceReference refItem) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        final bg = isDark ? AppColors.darkSurface : AppColors.lightSurface;
        final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
        return Container(
          decoration: BoxDecoration(
            color: bg,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: Border.all(color: border),
          ),
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: border,
                    borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppColors.cyan.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(
                      Icons.menu_book_rounded,
                      color: AppColors.cyan,
                      size: 18,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      refItem.noteTitle,
                      style: Theme.of(ctx).textTheme.titleMedium,
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.indigo.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                      border: Border.all(
                        color: AppColors.indigo.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      '${(refItem.score * 100).round()}% match',
                      style: AppTypography.tabular(
                        const TextStyle(
                          color: AppColors.indigo,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '${refItem.sourceType.label} · ${refItem.locationLabel}',
                style: Theme.of(ctx).textTheme.bodyMedium,
              ),
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: isDark
                      ? AppColors.darkSurfaceElevated
                      : Theme.of(ctx).scaffoldBackgroundColor,
                  borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
                  border: Border.all(color: border),
                ),
                child: SelectableText(
                  refItem.excerpt,
                  style:
                      Theme.of(ctx).textTheme.bodyLarge?.copyWith(height: 1.5),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final subjects = ref.watch(subjectsProvider).valueOrNull ?? [];
    final Subject? subject = subjects.cast<Subject?>().firstWhere(
          (s) => s?.id == widget.subjectId,
          orElse: () => null,
        );
    final accent = subject != null
        ? AppColors.fromHex(subject.colorHex)
        : AppColors.indigo;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final settingsAsync = ref.watch(byokSettingsProvider);
    final providerLabel = settingsAsync.maybeWhen(
      data: (s) => s.provider == AiProviderType.localOnly
          ? 'Local RAG'
          : s.provider.name.toUpperCase(),
      orElse: () => 'Local RAG',
    );

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 19),
          onPressed: () => context.pop(),
        ),
        title: Row(
          children: [
            Hero(
              tag: 'subject_icon_${widget.subjectId}',
              child: Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: accent.withValues(alpha: 0.4)),
                ),
                child: Icon(
                  BentoSubjectCard.resolveIcon(subject?.iconKey ?? 'book'),
                  color: accent,
                  size: 15,
                ),
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                '${subject?.name ?? 'Subject'} Assistant',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: [
          SpringTactile(
            onTap: () async {
              final ok = await ensurePinVerifiedIfEnabled(
                context,
                reason: 'Enter your PIN to access BYOK AI settings.',
              );
              if (!ok || !context.mounted) return;
              await ByokSettingsSheet.show(context);
            },
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: 10),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: AppColors.cyan.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                border:
                    Border.all(color: AppColors.cyan.withValues(alpha: 0.4)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.key_rounded, size: 14, color: AppColors.cyan),
                  const SizedBox(width: 5),
                  Text(
                    providerLabel,
                    style: const TextStyle(
                      color: AppColors.cyan,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
          IconButton(
            tooltip: 'Clear Chat History',
            icon: const Icon(Icons.delete_sweep_outlined, size: 20),
            onPressed: () {
              HapticFeedback.selectionClick();
              _confirmClearHistory();
            },
          ),
        ],
      ),
      body: Stack(
        children: [
          Positioned(
            top: -90,
            right: -70,
            child: IgnorePointer(
              child: Container(
                width: 240,
                height: 240,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      accent.withValues(alpha: isDark ? 0.12 : 0.06),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 920),
              child: Column(
                children: [
                  // Sculpted NotebookLM-style Segmented Pill Switcher
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: AnimatedSlidingSegment<int>(
                      accent: accent,
                      height: 42,
                      selectedValue: _activeTab,
                      options: const [
                        SegmentOption<int>(
                          value: 0,
                          label: 'Ask Notes',
                          icon: Icons.auto_awesome_rounded,
                        ),
                        SegmentOption<int>(
                          value: 1,
                          label: 'Notes & PDFs',
                          icon: Icons.menu_book_rounded,
                        ),
                      ],
                      onChanged: (idx) {
                        setState(() => _activeTab = idx);
                      },
                    ),
                  ),
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 240),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      child: _activeTab == 0
                          ? KeyedSubtree(
                              key: const ValueKey('ask_tab'),
                              child:
                                  _buildAskTab(context, accent, providerLabel),
                            )
                          : KeyedSubtree(
                              key: const ValueKey('lib_tab'),
                              child: _buildLibraryTab(context, accent),
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAskTab(
    BuildContext context,
    Color accent,
    String providerLabel,
  ) {
    final chatAsync = ref.watch(chatHistoryProvider(widget.subjectId));
    final notes =
        ref.watch(notesBySubjectProvider(widget.subjectId)).valueOrNull ?? [];
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final surface = isDark ? AppColors.darkSurface : AppColors.lightSurface;

    return Column(
      children: [
        Expanded(
          child: chatAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Center(
              child: Text(
                SafeErrorFormatter.format(
                  e,
                  fallback: 'Could not load chat messages.',
                ),
              ),
            ),
            data: (messages) {
              if (messages.isEmpty) {
                final suggestions = <String>[
                  for (final n in notes.take(2)) 'Summarize ${n.title}',
                  'Who won the 2026 World Cup?',
                ];
                return ListView(
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 24),
                  children: [
                    BentoGlowCard(
                      accent: accent,
                      glowIntensity: isDark ? 0.14 : 0.08,
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(7),
                                decoration: BoxDecoration(
                                  color: accent.withValues(alpha: 0.18),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Icon(
                                  Icons.auto_awesome_rounded,
                                  color: accent,
                                  size: 18,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Subject-Scoped On-Device RAG',
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleMedium,
                                    ),
                                    Text(
                                      '$providerLabel · ${notes.length} indexed source(s)',
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.copyWith(fontSize: 12),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Text(
                            'Ask anything about this subject\'s notes, imported PDFs, or slide annotations. '
                            'Every claim points to verifiable passages — or triggers a No-Answer Gate when out of scope.',
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                          const SizedBox(height: 14),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final s in suggestions)
                                _SuggestionChip(
                                  label: s,
                                  accent: accent,
                                  onTap: () => _sendQuery(s),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ).animate().fadeIn(duration: 300.ms).slideY(begin: 0.05),
                  ],
                );
              }

              return ListView.builder(
                controller: _chatScrollController,
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                itemCount: messages.length,
                itemBuilder: (context, index) {
                  final msg = messages[index];
                  final isUser = msg.role == ChatRole.user;

                  return Align(
                    alignment:
                        isUser ? Alignment.centerRight : Alignment.centerLeft,
                    child: Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      constraints: BoxConstraints(
                        maxWidth: MediaQuery.sizeOf(context).width * 0.88,
                      ),
                      child: isUser
                          ? Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 15,
                                vertical: 12,
                              ),
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    accent.withValues(alpha: 0.28),
                                    accent.withValues(alpha: 0.14),
                                  ],
                                ),
                                borderRadius:
                                    BorderRadius.circular(AppTheme.cardRadius),
                                border: Border.all(
                                  color: accent.withValues(alpha: 0.45),
                                ),
                              ),
                              child: SelectableText(
                                msg.content,
                                style: Theme.of(context).textTheme.bodyLarge,
                              ),
                            )
                          : msg.isNoAnswer
                              ? Container(
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    color: surface,
                                    borderRadius: BorderRadius.circular(
                                      AppTheme.cardRadius,
                                    ),
                                    border: Border.all(
                                      color:
                                          AppColors.amber.withValues(alpha: 0.6),
                                    ),
                                  ),
                                  child: _AssistantMessageBody(
                                    msg: msg,
                                    accent: accent,
                                    onInspect: _showPassageInspector,
                                  ),
                                )
                              : BentoGlowCard(
                                  accent: accent,
                                  glowIntensity: isDark ? 0.11 : 0.06,
                                  padding: const EdgeInsets.all(14),
                                  child: _AssistantMessageBody(
                                    msg: msg,
                                    accent: accent,
                                    onInspect: _showPassageInspector,
                                  ),
                                ),
                    )
                        .animate()
                        .fadeIn(duration: 240.ms)
                        .slideY(begin: 0.04, end: 0),
                  );
                },
              );
            },
          ),
        ),

        // Retrieval / Thinking Shimmer Pill
        if (_sending)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                border: Border.all(color: accent.withValues(alpha: 0.38)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: accent,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Searching subject notes & citations...',
                    style: TextStyle(
                      color: accent,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            )
                .animate(onPlay: (c) => c.repeat(reverse: true))
                .fade(begin: 0.65, end: 1.0, duration: 600.ms),
          ),

        // Elevated Composer Bar
        Container(
          padding: EdgeInsets.fromLTRB(
            14,
            10,
            14,
            MediaQuery.paddingOf(context).bottom + 12,
          ),
          decoration: BoxDecoration(
            color: surface,
            border: Border(top: BorderSide(color: border)),
          ),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _queryController,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _sendQuery(),
                  decoration: InputDecoration(
                    hintText: 'Ask about this subject\'s notes...',
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                      borderSide: BorderSide(color: border),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SpringTactile(
                onTap: _sending || !_hasInput ? null : () => _sendQuery(),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: _hasInput && !_sending
                        ? LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [accent, AppColors.cyan],
                          )
                        : null,
                    color: _hasInput && !_sending
                        ? null
                        : accent.withValues(alpha: 0.25),
                  ),
                  child: Icon(
                    Icons.arrow_upward_rounded,
                    size: 20,
                    color: _hasInput ? Colors.white : Colors.white60,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildLibraryTab(BuildContext context, Color accent) {
    final notesAsync = ref.watch(notesBySubjectProvider(widget.subjectId));
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                    ),
                  ),
                  onPressed: () => _showNoteEditorSheet(),
                  icon: const Icon(Icons.note_add_outlined, size: 18),
                  label: const Text('Add Text Note'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.cyan,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    side: BorderSide(
                      color: AppColors.cyan.withValues(alpha: 0.5),
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                    ),
                  ),
                  onPressed: _importingPdf ? null : _importPdf,
                  icon: _importingPdf
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.picture_as_pdf_outlined, size: 18),
                  label: const Text('Import PDF'),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: notesAsync.when(
            loading: () => const BentoListSkeleton(count: 3),
            error: (e, _) => StateFeedbackCard(
              icon: Icons.error_outline_rounded,
              accent: AppColors.coral,
              title: 'Could not load notes',
              subtitle: SafeErrorFormatter.format(
                e,
                fallback: 'Please try reopening this subject assistant.',
              ),
            ),
            data: (notes) {
              if (notes.isEmpty) {
                return StateFeedbackCard(
                  icon: Icons.library_books_outlined,
                  accent: accent,
                  title: 'No notes or PDFs yet',
                  subtitle:
                      'Add a private text note or import a lecture PDF to unlock instant subject-scoped Q&A.',
                  actionLabel: 'Add First Text Note',
                  onAction: () => _showNoteEditorSheet(),
                );
              }

              return ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                itemCount: notes.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (context, index) {
                  final note = notes[index];
                  final isPdf = note.sourceType == NoteSourceType.pdf;
                  final noteAccent = isPdf ? AppColors.coral : accent;

                  return SpringTactile(
                    onTap: () => _showNoteEditorSheet(existing: note),
                    child: BentoGlowCard(
                      accent: noteAccent,
                      glowIntensity: isDark ? 0.09 : 0.05,
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  color: noteAccent.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Icon(
                                  isPdf
                                      ? Icons.picture_as_pdf_rounded
                                      : Icons.article_outlined,
                                  color: noteAccent,
                                  size: 16,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  note.title,
                                  style: Theme.of(context).textTheme.titleMedium,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              IconButton(
                                tooltip: 'Delete note',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(
                                  Icons.delete_outline_rounded,
                                  size: 18,
                                  color: AppColors.coral,
                                ),
                                onPressed: () => ref
                                    .read(
                                      notesBySubjectProvider(widget.subjectId)
                                          .notifier,
                                    )
                                    .deleteNote(note),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            note.content,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                        ],
                      ),
                    ),
                  )
                      .animate(delay: Duration(milliseconds: 40 * (index % 8)))
                      .fadeIn(duration: 280.ms)
                      .slideY(begin: 0.05, end: 0);
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

class _AssistantMessageBody extends StatelessWidget {
  const _AssistantMessageBody({
    required this.msg,
    required this.accent,
    required this.onInspect,
  });

  final ChatMessage msg;
  final Color accent;
  final ValueChanged<SourceReference> onInspect;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (msg.isNoAnswer)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.amber.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                border: Border.all(color: AppColors.amber.withValues(alpha: 0.4)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.info_outline_rounded,
                    color: AppColors.amber,
                    size: 14,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'No-Answer Gate · Not in your notes',
                    style: Theme.of(context)
                        .textTheme
                        .labelMedium
                        ?.copyWith(color: AppColors.amber),
                  ),
                ],
              ),
            ),
          ),
        SelectableText(
          msg.content,
          style: Theme.of(context).textTheme.bodyLarge?.copyWith(height: 1.48),
        ),
        if (msg.citations.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            'Supporting Passages (tap to inspect):',
            style: Theme.of(context).textTheme.labelMedium,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (var i = 0; i < msg.citations.length; i++)
                ActionChip(
                  avatar: CircleAvatar(
                    backgroundColor: accent,
                    child: Text(
                      '${i + 1}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  label: Text(
                    '${msg.citations[i].noteTitle} · ${msg.citations[i].locationLabel}',
                    overflow: TextOverflow.ellipsis,
                  ),
                  onPressed: () => onInspect(msg.citations[i]),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _SuggestionChip extends StatelessWidget {
  const _SuggestionChip({
    required this.label,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ActionChip(
      avatar: Icon(Icons.bolt_rounded, size: 15, color: accent),
      label: Text(label, style: const TextStyle(fontSize: 12)),
      onPressed: onTap,
    );
  }
}
