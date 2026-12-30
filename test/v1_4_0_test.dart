import 'dart:convert';
import 'dart:io';

import 'package:class_snap/app.dart';
import 'package:class_snap/core/database/models/slide_item.dart';
import 'package:class_snap/core/database/models/subject.dart';
import 'package:class_snap/core/security/app_lock_service.dart';
import 'package:class_snap/core/security/pin_lock_dialog.dart';
import 'package:class_snap/core/security/safe_error_formatter.dart';
import 'package:class_snap/core/updates/app_update_service.dart';
import 'package:class_snap/core/widgets/animated_sliding_segment.dart';
import 'package:class_snap/features/assistant/services/byok_ai_service.dart';
import 'package:class_snap/features/dashboard/providers/subjects_provider.dart';
import 'package:class_snap/features/folder_detail/providers/slides_provider.dart';
import 'package:class_snap/features/portability/services/pdf_export_service.dart';
import 'package:class_snap/features/portability/services/zip_backup_service.dart';
import 'package:class_snap/features/revision/revision_mode_screen.dart';
import 'package:class_snap/features/slide_viewer/slide_viewer_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _TestSubjectsNotifier extends SubjectsNotifier {
  @override
  Future<List<Subject>> build() async => const [
        Subject(
          id: 1,
          name: 'Algorithms',
          colorHex: '#6366F1',
          slideCount: 2,
          createdAt: 1,
        ),
      ];
}

class _TestSlidesNotifier extends SlidesBySubjectNotifier {
  @override
  Future<List<SlideItem>> build(int subjectId) async => const [
        SlideItem(
          id: 1,
          subjectId: 1,
          topicLabel: 'Dijkstra Shortest Path',
          imageRelPath: 'demo://algo_1',
          sortOrder: 0,
          noteText: 'Greedy relaxation using min-heap.',
          tags: 'Formula,Exam',
          sourceUrl: 'https://youtu.be/example123?t=75s',
          capturedAt: 1000,
        ),
        SlideItem(
          id: 2,
          subjectId: 1,
          topicLabel: 'Bellman-Ford',
          imageRelPath: 'demo://algo_2',
          sortOrder: 1,
          noteText: 'Handles negative edge weights.',
          tags: 'Exam',
          capturedAt: 2000,
        ),
      ];
}

void main() {
  group('v1.4.0 SafeErrorFormatter', () {
    test('scrubs filesystem paths, sqlite internals, urls, and stack traces',
        () {
      const androidErr =
          'FileSystemException: open failed at /data/user/0/com.example.class_snap/files/class_snap.db';
      final androidFormatted = SafeErrorFormatter.format(
        Exception(androidErr),
        fallback: 'Could not open vault.',
      );
      expect(androidFormatted, isNot(contains('/data/user/0')));
      expect(androidFormatted, isNot(contains('class_snap.db')));

      const winErr =
          r'PathNotFoundException: C:\Users\adity\vault\secret.png missing';
      final winFormatted = SafeErrorFormatter.format(
        Exception(winErr),
        fallback: 'Could not read file.',
      );
      expect(winFormatted, isNot(contains(r'C:\Users')));

      const sqlErr =
          'DatabaseException(no such column: tags in sqlite3 at package:sqflite/db.dart:42)';
      final sqlFormatted = SafeErrorFormatter.format(
        Exception(sqlErr),
        fallback: 'Database error.',
      );
      expect(sqlFormatted, isNot(contains('sqlite')));
      expect(sqlFormatted, isNot(contains('package:')));

      const urlErr =
          'SocketException failed for https://internal.example.com/api?key=secret';
      final urlFormatted = SafeErrorFormatter.format(
        const SocketException(urlErr),
        fallback: 'Network error.',
      );
      expect(urlFormatted, isNot(contains('internal.example.com')));
      expect(urlFormatted, isNot(contains('secret')));
    });

    test('preserves clean user-facing FormatException messages', () {
      final msg = SafeErrorFormatter.format(
        const FormatException('Only https:// links are supported.'),
        fallback: 'Fallback',
      );
      expect(msg, 'Only https:// links are supported.');
    });
  });

  group('v1.4.0 AppLockService', () {
    setUp(() => AppLockService.instance.resetForTesting());
    tearDown(() => AppLockService.instance.resetForTesting());

    test('uses unique CSPRNG salts and constant-time comparison', () {
      final saltA = AppLockService.generateSaltHex();
      final saltB = AppLockService.generateSaltHex();
      expect(saltA.length, 32);
      expect(saltB.length, 32);
      expect(saltA, isNot(equals(saltB)));

      final hashA = AppLockService.hashPin('2468', saltA);
      final hashB = AppLockService.hashPin('2468', saltB);
      expect(hashA, isNot(equals(hashB)));
      expect(AppLockService.constantTimeEquals(hashA, hashA), isTrue);
      expect(AppLockService.constantTimeEquals(hashA, hashB), isFalse);
      expect(AppLockService.constantTimeEquals('abcd', 'abc'), isFalse);
    });

    test('enforces exponential lockout after 5 failed attempts and resets on success',
        () async {
      final svc = AppLockService.instance;
      await svc.setPin('1234');
      expect(svc.pinEnabled.value, isTrue);

      final t0 = DateTime(2026, 12, 31, 10, 0, 0);
      for (var i = 1; i <= 4; i++) {
        final res = await svc.verifyPin('0000', now: t0);
        expect(res.ok, isFalse);
        expect(res.lockout, Duration.zero);
        expect(res.remainingAttempts, 5 - i);
      }

      // 5th failure -> 30s lockout
      final fifth = await svc.verifyPin('0000', now: t0);
      expect(fifth.ok, isFalse);
      expect(fifth.lockout, const Duration(seconds: 30));

      // Attempt during active lockout stays blocked
      final during = await svc.verifyPin(
        '1234',
        now: t0.add(const Duration(seconds: 10)),
      );
      expect(during.ok, isFalse);
      expect(during.lockout, const Duration(seconds: 20));

      // 6th failure after expiry -> 60s lockout
      final sixth = await svc.verifyPin(
        '0000',
        now: t0.add(const Duration(seconds: 31)),
      );
      expect(sixth.ok, isFalse);
      expect(sixth.lockout, const Duration(seconds: 60));

      // 7th failure after expiry -> 300s lockout
      final seventh = await svc.verifyPin(
        '0000',
        now: t0.add(const Duration(seconds: 92)),
      );
      expect(seventh.ok, isFalse);
      expect(seventh.lockout, const Duration(seconds: 300));

      // Valid PIN after lockout resets counter and unlocks
      final ok = await svc.verifyPin(
        '1234',
        now: t0.add(const Duration(seconds: 393)),
      );
      expect(ok.ok, isTrue);
      expect(svc.failedAttempts, 0);
      expect(svc.isLocked.value, isFalse);
    });

    test('locks on background resume only after >60s idle', () async {
      final svc = AppLockService.instance;
      await svc.setPin('4321');
      final t0 = DateTime(2026, 12, 31, 12, 0, 0);

      svc.onAppBackgrounded(now: t0);
      svc.onAppResumed(now: t0.add(const Duration(seconds: 30)));
      expect(svc.isLocked.value, isFalse);

      svc.onAppBackgrounded(now: t0);
      svc.onAppResumed(now: t0.add(const Duration(seconds: 61)));
      expect(svc.isLocked.value, isTrue);
    });
  });

  group('v1.4.0 PDF, SlideItem v4, ZipBackup v4, BYOK guards', () {
    test('PdfExportService.pdfSafeText transliterates Greek & math symbols',
        () {
      const input = 'Area = π·r², Δx ≥ 0, α+β ≠ 0, ∑x ≤ ∞, √4 ± 1 = 2×1 ÷ 1 → ∀x∈A';
      final safe = PdfExportService.pdfSafeText(input);
      expect(safe, contains('pi'));
      expect(safe, contains('^2'));
      expect(safe, contains('Delta'));
      expect(safe, contains('>='));
      expect(safe, contains('alpha'));
      expect(safe, contains('beta'));
      expect(safe, contains('!='));
      expect(safe, contains('sum'));
      expect(safe, contains('<='));
      expect(safe, contains('inf'));
      expect(safe, contains('sqrt'));
      expect(safe, contains('+/-'));
      expect(safe, contains('->'));
      expect(safe, isNot(contains('π')));
      expect(safe, isNot(contains('∑')));
    });

    test('SlideItem v4 helpers sanitize tags, validate HTTPS URLs, and append timestamps',
        () {
      expect(
        SlideItem.sanitizeTags('Formula, exam, Formula, #Bad!Tag, Diagram'),
        'Formula,exam,BadTag,Diagram',
      );
      expect(SlideItem.validateSourceUrl(''), '');
      expect(
        SlideItem.validateSourceUrl('https://youtu.be/abc123'),
        'https://youtu.be/abc123',
      );
      expect(SlideItem.validateSourceUrl('http://youtu.be/abc123'), isNull);
      expect(SlideItem.validateSourceUrl('javascript:alert(1)'), isNull);
      expect(
        SlideItem.validateSourceUrl('https://user:pass@youtu.be/abc123'),
        isNull,
      );

      expect(SlideItem.parseTimestampSeconds('12:30'), 750);
      expect(SlideItem.parseTimestampSeconds('01:02:03'), 3723);
      expect(SlideItem.parseTimestampSeconds('12:99'), isNull);

      expect(
        SlideItem.buildTimestampedUrl('https://youtu.be/abc123', '02:05'),
        'https://youtu.be/abc123?t=125s',
      );
      expect(
        SlideItem.buildTimestampedUrl('https://example.edu/lec', '01:00'),
        'https://example.edu/lec#t=60s',
      );
    });

    test('ZipBackupService supports schema v4 and stays backward-compatible with v1-v3',
        () {
      final v4Manifest = ZipBackupService.validateManifestJson(jsonEncode({
        'app': 'Class Snap',
        'formatVersion': ZipBackupService.currentFormatVersion,
        'schemaVersion': 4,
      }));
      expect(v4Manifest['schemaVersion'], 4);

      final v3Manifest = ZipBackupService.validateManifestJson(jsonEncode({
        'app': 'Class Snap',
        'formatVersion': ZipBackupService.currentFormatVersion,
        'schemaVersion': 3,
      }));
      expect(v3Manifest['schemaVersion'], 3);

      // v4 row preserves tags & source_url
      final dbV4 = ZipBackupService.validateDatabasePayload({
        'subjects': [
          {
            'id': 1,
            'name': 'Math',
            'color_hex': '#6366F1',
            'icon_key': 'book',
            'created_at': 1,
          }
        ],
        'slides': [
          {
            'id': 10,
            'subject_id': 1,
            'topic_label': 'Integrals',
            'image_rel_path': 'subjects/sub_1/slides/a.jpg',
            'sort_order': 0,
            'ocr_text': '',
            'ocr_status': 0,
            'revision_status': 0,
            'note_text': '',
            'audio_rel_path': null,
            'tags': 'Formula,Exam',
            'source_url': 'https://youtu.be/math1',
            'captured_at': 1,
          }
        ],
        'notes': [],
        'timetable_slots': [],
      });
      expect(dbV4['slides']!.first['tags'], 'Formula,Exam');
      expect(dbV4['slides']!.first['source_url'], 'https://youtu.be/math1');

      // v1-v3 row missing tags/source_url defaults cleanly to ''
      final dbLegacy = ZipBackupService.validateDatabasePayload({
        'subjects': [
          {
            'id': 1,
            'name': 'Math',
            'color_hex': '#6366F1',
            'icon_key': 'book',
            'created_at': 1,
          }
        ],
        'slides': [
          {
            'id': 10,
            'subject_id': 1,
            'topic_label': 'Legacy',
            'image_rel_path': 'subjects/sub_1/slides/old.jpg',
            'sort_order': 0,
            'ocr_text': '',
            'ocr_status': 0,
            'revision_status': 0,
            'note_text': '',
            'audio_rel_path': null,
            'captured_at': 1,
          }
        ],
        'notes': [],
        'timetable_slots': [],
      });
      expect(dbLegacy['slides']!.first['tags'], '');
      expect(dbLegacy['slides']!.first['source_url'], '');

      // Non-HTTPS source_url is rejected during restore validation
      expect(
        () => ZipBackupService.validateDatabasePayload({
          'subjects': [],
          'slides': [
            {
              'id': 10,
              'subject_id': 1,
              'topic_label': 'Bad',
              'image_rel_path': 'subjects/sub_1/slides/bad.jpg',
              'sort_order': 0,
              'ocr_text': '',
              'ocr_status': 0,
              'revision_status': 0,
              'note_text': '',
              'audio_rel_path': null,
              'tags': '',
              'source_url': 'http://evil.example.com/phish',
              'captured_at': 1,
            }
          ],
          'notes': [],
          'timetable_slots': [],
        }),
        throwsFormatException,
      );
    });

    test('ByokAiService guards empty Gemini responses and enforces cooldown', () {
      expect(ByokAiService.parseGeminiCandidateText({}), isNull);
      expect(
        ByokAiService.parseGeminiCandidateText({'candidates': []}),
        isNull,
      );
      expect(
        ByokAiService.parseGeminiCandidateText({
          'candidates': [
            {'content': {'parts': []}}
          ]
        }),
        isNull,
      );
      expect(
        ByokAiService.parseGeminiCandidateText({
          'candidates': [
            {
              'content': {
                'parts': [
                  {'text': '  Safe answer  '}
                ]
              }
            }
          ]
        }),
        'Safe answer',
      );

      final t0 = DateTime(2026, 12, 31, 14, 0, 0);
      expect(
        ByokAiService.isRateLimited(lastQueryAt: null, now: t0),
        isFalse,
      );
      expect(
        ByokAiService.isRateLimited(
          lastQueryAt: t0,
          now: t0.add(const Duration(milliseconds: 800)),
        ),
        isTrue,
      );
      expect(
        ByokAiService.isRateLimited(
          lastQueryAt: t0,
          now: t0.add(const Duration(milliseconds: 1600)),
        ),
        isFalse,
      );
    });
  });

  group('v1.4.0 Bento UI & Security Widgets', () {
    setUp(() => AppLockService.instance.resetForTesting());
    tearDown(() => AppLockService.instance.resetForTesting());

    testWidgets('AnimatedSlidingSegment switches selection smoothly',
        (tester) async {
      int selected = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => SizedBox(
                width: 240,
                child: AnimatedSlidingSegment<int>(
                  selectedValue: selected,
                  onChanged: (v) => setState(() => selected = v),
                  options: const [
                    SegmentOption<int>(value: 0, label: 'List'),
                    SegmentOption<int>(value: 1, label: 'Grid'),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Grid'));
      await tester.pumpAndSettle();
      expect(selected, 1);
    });

    testWidgets(
        'TopUpdateNotificationPill renders and dismisses cleanly on 360px phone',
        (tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var tapped = false;
      var dismissed = false;
      final release = AppReleaseInfo(
        version: '1.5.0',
        tagName: 'v1.5.0',
        title: 'Class Snap v1.5.0',
        notes: 'New release',
        releasePageUri: AppUpdateService.releasesPageUri,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(12),
              child: TopUpdateNotificationPill(
                release: release,
                onTap: () => tapped = true,
                onDismiss: () => dismissed = true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Update v1.5.0 is available · Tap to update'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.tap(
        find.text('Update v1.5.0 is available · Tap to update'),
      );
      expect(tapped, isTrue);

      await tester.tap(find.byTooltip('Dismiss update banner'));
      expect(dismissed, isTrue);
    });

    testWidgets(
        'RevisionModeScreen cycles 3-mode clarity filter and flips 3D card',
        (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            subjectsProvider.overrideWith(_TestSubjectsNotifier.new),
            slidesBySubjectProvider.overrideWith(_TestSlidesNotifier.new),
          ],
          child: const MaterialApp(
            home: RevisionModeScreen(subjectId: 1),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Cycle clarity filter: Original -> Crisp Contrast -> Dark Invert
      expect(
        find.byTooltip('Clarity Filter: Original'),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Clarity Filter: Original'));
      await tester.pumpAndSettle();
      expect(
        find.byTooltip('Clarity Filter: Crisp Contrast'),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Clarity Filter: Crisp Contrast'));
      await tester.pumpAndSettle();
      expect(
        find.byTooltip('Clarity Filter: Dark Invert'),
        findsOneWidget,
      );

      // Flip 3D card to reveal note back
      await tester.tap(find.text('Tap to reveal topic, notes & OCR'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Dijkstra Shortest Path'), findsOneWidget);
      expect(find.textContaining('Greedy relaxation'), findsOneWidget);
    });

    testWidgets(
        'SlideViewerScreen cycles 3-mode clarity filter and renders thumbnail scrubber',
        (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            subjectsProvider.overrideWith(_TestSubjectsNotifier.new),
            slidesBySubjectProvider.overrideWith(_TestSlidesNotifier.new),
          ],
          child: const MaterialApp(
            home: SlideViewerScreen(subjectId: 1),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('1 / 2'), findsOneWidget);
      expect(find.bySemanticsLabel('Jump to slide 2'), findsOneWidget);

      await tester.tap(find.byTooltip('Clarity: Original'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Clarity: Crisp Contrast'), findsOneWidget);
      await tester.tap(find.byTooltip('Clarity: Crisp Contrast'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Clarity: Dark Invert'), findsOneWidget);

      // Tap thumbnail 2 to jump directly
      await tester.tap(find.bySemanticsLabel('Jump to slide 2'));
      await tester.pumpAndSettle();
      expect(find.text('2 / 2'), findsOneWidget);
    });

    testWidgets('AppLockOverlay rejects wrong PIN and unlocks on valid PIN',
        (tester) async {
      await AppLockService.instance.setPin('5678');
      AppLockService.instance.isLocked.value = true;

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: AppLockOverlay()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), '0000');
      await tester.tap(find.text('Unlock Vault'));
      await tester.pumpAndSettle();
      expect(find.textContaining('4'), findsWidgets);
      expect(AppLockService.instance.isLocked.value, isTrue);

      await tester.enterText(find.byType(TextField), '5678');
      await tester.tap(find.text('Unlock Vault'));
      await tester.pumpAndSettle();
      expect(AppLockService.instance.isLocked.value, isFalse);
    });
  });
}
