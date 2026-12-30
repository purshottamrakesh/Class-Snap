import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:class_snap/core/database/models/note_item.dart';
import 'package:class_snap/core/database/models/slide_item.dart';
import 'package:class_snap/core/database/models/subject.dart';
import 'package:class_snap/core/database/models/timetable_slot.dart';
import 'package:class_snap/core/feedback/feedback_sheet.dart';
import 'package:class_snap/core/notifications/notification_service.dart';
import 'package:class_snap/core/permissions/permissions_sheet.dart';
import 'package:class_snap/core/study/study_streak_service.dart';
import 'package:class_snap/core/updates/app_update_service.dart';
import 'package:class_snap/core/updates/app_update_sheet.dart';
import 'package:class_snap/features/assistant/providers/assistant_provider.dart';
import 'package:class_snap/features/assistant/services/pdf_parser_service.dart';
import 'package:class_snap/features/camera/camera_screen.dart';
import 'package:class_snap/features/dashboard/dashboard_screen.dart';
import 'package:class_snap/features/dashboard/providers/subjects_provider.dart';
import 'package:class_snap/features/dashboard/widgets/bento_subject_card.dart';
import 'package:class_snap/features/dashboard/widgets/subject_picker_sheet.dart';
import 'package:class_snap/features/folder_detail/folder_detail_screen.dart';
import 'package:class_snap/features/folder_detail/providers/slides_provider.dart';
import 'package:class_snap/features/portability/services/pdf_export_service.dart';
import 'package:class_snap/features/portability/services/zip_backup_service.dart';
import 'package:class_snap/features/portability/widgets/portability_sheet.dart';
import 'package:class_snap/features/slide_viewer/slide_viewer_screen.dart';
import 'package:class_snap/features/slide_viewer/widgets/slide_image_editor_sheet.dart';
import 'package:class_snap/features/timetable/providers/timetable_provider.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

class _EmptySubjectsNotifier extends SubjectsNotifier {
  @override
  Future<List<Subject>> build() async => const [];
}

class _TestSubjectsNotifier extends SubjectsNotifier {
  @override
  Future<List<Subject>> build() async => const [
        Subject(
          id: 1,
          name: 'Operating Systems',
          colorHex: '#6366F1',
          slideCount: 1,
          createdAt: 1,
        ),
      ];
}

class _MultiSubjectsNotifier extends SubjectsNotifier {
  @override
  Future<List<Subject>> build() async => const [
        Subject(
          id: 1,
          name: 'Operating Systems',
          colorHex: '#6366F1',
          slideCount: 1,
          createdAt: 1,
        ),
        Subject(
          id: 2,
          name: 'Data Mining',
          colorHex: '#06B6D4',
          slideCount: 3,
          createdAt: 2,
        ),
      ];
}

class _TestSlidesNotifier extends SlidesBySubjectNotifier {
  final List<SlideItem> _slides = [
    const SlideItem(
      id: 1,
      subjectId: 1,
      topicLabel: 'Deadlock Prevention',
      imageRelPath: 'demo://slide_1',
      sortOrder: 0,
      ocrText: 'Coffman conditions prevent circular wait.',
      ocrStatus: OcrStatus.complete,
      noteText: 'Key exam topic • remember Banker algorithm — safe state.',
      revisionStatus: RevisionStatus.mastered,
      capturedAt: 1,
    ),
  ];

  @override
  Future<List<SlideItem>> build(int arg) async => List<SlideItem>.from(_slides);

  @override
  Future<void> updateOcrText(SlideItem slide, String ocrText) async {
    final idx = _slides.indexWhere((s) => s.id == slide.id);
    if (idx != -1) {
      _slides[idx] = _slides[idx].copyWith(
        ocrText: ocrText.trim(),
        ocrStatus: OcrStatus.complete,
      );
      state = AsyncData(List<SlideItem>.from(_slides));
    }
  }
}

class _MultiSlideTestNotifier extends SlidesBySubjectNotifier {
  final List<SlideItem> _items = [
    const SlideItem(
      id: 1,
      subjectId: 1,
      topicLabel: 'Paging Basics',
      imageRelPath: 'demo://slide_1',
      sortOrder: 0,
      capturedAt: 1,
    ),
    const SlideItem(
      id: 2,
      subjectId: 1,
      topicLabel: 'TLB Caching',
      imageRelPath: 'demo://slide_2',
      sortOrder: 1,
      capturedAt: 2,
    ),
    const SlideItem(
      id: 3,
      subjectId: 1,
      topicLabel: 'Page Faults',
      imageRelPath: 'demo://slide_3',
      sortOrder: 2,
      capturedAt: 3,
    ),
  ];

  @override
  Future<List<SlideItem>> build(int arg) async => List<SlideItem>.from(_items);

  @override
  Future<void> deleteSlides(List<SlideItem> slides) async {
    final ids = slides.map((s) => s.id).whereType<int>().toSet();
    _items.removeWhere((s) => s.id != null && ids.contains(s.id));
    state = AsyncData(List<SlideItem>.from(_items));
  }
}

class _TestNotesNotifier extends NotesBySubjectNotifier {
  @override
  Future<List<NoteItem>> build(int arg) async => const [
        NoteItem(
          id: 1,
          subjectId: 1,
          title: 'Lecture 4 Summary',
          content: 'Paging avoids external fragmentation cleanly.',
          createdAt: 1,
          updatedAt: 1,
        ),
      ];
}

class _TestTimetableNotifier extends TimetableNotifier {
  @override
  Future<List<TimetableSlot>> build() async => const [];
}

Uint8List _zipFromArchive(Archive archive) =>
    Uint8List.fromList(ZipEncoder().encode(archive));

void main() {
  group('PdfExportService', () {
    test('builds valid parseable PDF with slides, notes, and sanitized text',
        () async {
      const subject = Subject(
        id: 1,
        name: 'Operating Systems — Sem 4',
        colorHex: '#6366F1',
        createdAt: 1700000000000,
      );
      const slides = [
        SlideItem(
          id: 1,
          subjectId: 1,
          topicLabel: 'Deadlock Avoidance • Banker',
          imageRelPath: 'demo://slide_1',
          sortOrder: 0,
          noteText: 'Important: Need = Max − Allocation → safe sequence.',
          ocrText: 'Four Coffman Conditions: Mutual Exclusion & Circular Wait.',
          revisionStatus: RevisionStatus.mastered,
          capturedAt: 1700000000000,
        ),
      ];
      const notes = [
        NoteItem(
          id: 10,
          subjectId: 1,
          title: 'Virtual Memory Notes',
          content: 'Belady anomaly happens in FIFO replacement.',
          createdAt: 1700000000000,
          updatedAt: 1700000000000,
        ),
      ];

      final pdfBytes = await PdfExportService.buildSubjectPdfBytes(
        subject: subject,
        slides: slides,
        notes: notes,
        imageLoader: (_) async => null,
        generatedAt: DateTime.utc(2026, 12, 4),
      );

      expect(PdfParserService.hasPdfMagicBytes(pdfBytes), isTrue);

      final parsed = PdfParserService.extractPageChunks(pdfBytes);
      expect(parsed.pageCount, greaterThanOrEqualTo(2));
      expect(parsed.fullText, contains('Operating Systems'));
      expect(parsed.fullText, contains('Deadlock Avoidance'));
      expect(parsed.fullText, contains('Belady anomaly'));
      expect(parsed.fullText, contains('Four Coffman Conditions'));
    });

    test('sanitizeFileName removes traversal and unsafe OS filename chars', () {
      expect(
        PdfExportService.sanitizeFileName(
          '../../OS: Lecture *1?\\notes',
          extension: 'pdf',
        ),
        'OS_Lecture_1_notes.pdf',
      );
      expect(
        PdfExportService.sanitizeFileName('...', extension: 'zip'),
        'class_snap_export.zip',
      );
    });
  });

  group('ZipBackupService Security & Round-Trip', () {
    Map<String, dynamic> sampleDb() => {
          'subjects': [
            {
              'id': 1,
              'name': 'Operating Systems',
              'color_hex': '#6366F1',
              'icon_key': 'terminal',
              'created_at': 1000,
              // Derived UI-only field should be stripped automatically
              'slide_count': 1,
            },
          ],
          'timetable': [
            {
              'id': 1,
              'subject_id': 1,
              'day_of_week': 2,
              'start_minutes': 540,
              'end_minutes': 600,
            },
          ],
          'slides': [
            {
              'id': 1,
              'subject_id': 1,
              'topic_label': 'Deadlocks',
              'image_rel_path': 'subjects/sub_1/slides/s1.png',
              'sort_order': 0,
              'ocr_text': 'Safe sequence check',
              'ocr_status': 2,
              'revision_status': 1,
              'note_text': 'Memorize Banker',
              'audio_rel_path': null,
              'captured_at': 1001,
            },
          ],
          'notes': [
            {
              'id': 10,
              'subject_id': 1,
              'title': 'Unit 2',
              'content': 'Deadlock detection algorithms',
              'source_type': 0,
              'page_count': 1,
              'created_at': 1002,
              'updated_at': 1002,
            },
          ],
          'note_chunks': [
            {
              'id': 100,
              'note_id': 10,
              'subject_id': 1,
              'chunk_index': 0,
              'page_number': 1,
              'content': 'Deadlock detection algorithms',
            },
          ],
          'chat_messages': [
            {
              'id': 50,
              'subject_id': 1,
              'role': 0,
              'content': 'Define deadlock',
              'citations_json': '[]',
              'is_no_answer': 0,
              'created_at': 1003,
            },
          ],
        };

    test('exports and validates clean ZIP backup without BYOK secrets', () {
      final pngStub = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4]);
      final zipBytes = ZipBackupService.buildBackupZipBytes(
        databaseMap: sampleDb(),
        vaultFiles: {'subjects/sub_1/slides/s1.png': pngStub},
        exportedAt: DateTime.utc(2026, 12, 4),
      );

      final decoded = ZipBackupService.decodeAndValidateBackupZip(zipBytes);
      expect(decoded.manifest['app'], 'Class Snap');
      expect(decoded.manifest['includesByokSecrets'], isFalse);
      expect(decoded.subjectCount, 1);
      expect(decoded.slideCount, 1);
      expect(decoded.noteCount, 1);
      expect(decoded.vaultFileCount, 1);
      expect(
        decoded.database['subjects']!.first.containsKey('slide_count'),
        isFalse,
      );
      expect(
        decoded.vaultFiles['subjects/sub_1/slides/s1.png'],
        equals(pngStub),
      );
    });

    test('blocks Zip-Slip traversal, absolute paths, backslashes & symlinks',
        () {
      // Backslash and traversal checks directly at path validator boundary
      for (final rawBad in [
        r'app_vault\subjects\evil.png',
        'app_vault/../secret.txt',
        '/etc/shadow',
        'C:/Users/victim/key.txt',
        'app_vault/\x00bad.png',
      ]) {
        expect(
          () => ZipBackupService.normalizeAndValidateEntryPath(rawBad),
          throwsFormatException,
          reason: 'Validator should reject $rawBad',
        );
      }

      // End-to-end ZipDecoder checks against crafted archive entries
      final maliciousPaths = [
        '../../etc/passwd',
        'app_vault/../../secret.txt',
        '/etc/shadow',
        'C:/Users/victim/key.txt',
      ];

      for (final badPath in maliciousPaths) {
        final archive = Archive()
          ..addFile(ArchiveFile.string('manifest.json', jsonEncode({
            'app': 'Class Snap',
            'formatVersion': 1,
            'schemaVersion': 2,
          })))
          ..addFile(ArchiveFile.string('database.json', jsonEncode(sampleDb())))
          ..addFile(ArchiveFile.string(badPath, 'pwned'));

        expect(
          () => ZipBackupService.decodeAndValidateBackupZip(
            _zipFromArchive(archive),
          ),
          throwsFormatException,
          reason: 'Should reject malicious entry $badPath',
        );
      }

      // Symlink entry must also be rejected
      final symlinkArchive = Archive()
        ..addFile(ArchiveFile.symlink('app_vault/link.txt', '../../etc/passwd'));
      expect(
        () => ZipBackupService.decodeAndValidateBackupZip(
          _zipFromArchive(symlinkArchive),
        ),
        throwsFormatException,
      );
    });

    test('blocks Zip-Bomb inflation and entry flooding before disk writes', () {
      // Highly compressible 256 KB buffer shrinks to <1 KB inside ZIP
      final repetitive = Uint8List.fromList(List.filled(256 * 1024, 0x41));
      final archive = Archive()
        ..addFile(ArchiveFile.string('manifest.json', jsonEncode({
          'app': 'Class Snap',
          'formatVersion': 1,
          'schemaVersion': 2,
        })))
        ..addFile(ArchiveFile.string('database.json', jsonEncode(sampleDb())))
        ..addFile(
          ArchiveFile.bytes('app_vault/subjects/sub_1/huge.bin', repetitive),
        );

      final zipBytes = _zipFromArchive(archive);
      expect(zipBytes.length, lessThan(8 * 1024));

      // Tight cap simulates 250 MB decompression bomb check deterministically
      expect(
        () => ZipBackupService.decodeAndValidateBackupZip(
          zipBytes,
          maxTotalUncompressedBytes: 64 * 1024,
        ),
        throwsFormatException,
      );

      // Too many entries check
      expect(
        () => ZipBackupService.decodeAndValidateBackupZip(
          zipBytes,
          maxArchiveEntries: 2,
        ),
        throwsFormatException,
      );
    });

    test('rejects tampered database JSON with broken FK or path traversal', () {
      final broken = sampleDb();
      broken['slides'][0]['image_rel_path'] = '../../outside_vault.png';
      expect(
        () => ZipBackupService.validateDatabasePayload(broken),
        throwsFormatException,
      );

      final orphanNote = sampleDb();
      orphanNote['notes'][0]['subject_id'] = 9999;
      expect(
        () => ZipBackupService.validateDatabasePayload(orphanNote),
        throwsFormatException,
      );
    });

    test('exports and restores Web blob: and data: media URIs cleanly', () {
      final webDb = sampleDb();
      webDb['slides'][0]['image_rel_path'] =
          'blob:http://localhost:8080/e4e55ab8-79f2-4228-bd9f-e4b59998bd';
      webDb['slides'][0]['audio_rel_path'] =
          'blob:https://localhost:8443/7c1a9f10-memo';

      final zipBytes = ZipBackupService.buildBackupZipBytes(
        databaseMap: webDb,
      );
      final decoded = ZipBackupService.decodeAndValidateBackupZip(zipBytes);
      expect(
        decoded.database['slides']!.first['image_rel_path'],
        'blob:http://localhost:8080/e4e55ab8-79f2-4228-bd9f-e4b59998bd',
      );
      expect(
        decoded.database['slides']!.first['audio_rel_path'],
        'blob:https://localhost:8443/7c1a9f10-memo',
      );
    });

    test('gives friendly error when unrelated non-backup ZIP is selected', () {
      final unrelatedArchive = Archive()
        ..addFile(ArchiveFile.string('OtherPack/readme.txt', 'hello'));
      expect(
        () => ZipBackupService.decodeAndValidateBackupZip(
          _zipFromArchive(unrelatedArchive),
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('Not a valid Class Snap backup'),
          ),
        ),
      );
    });
  });

  group('AppUpdateService', () {
    test('compares semver strings and enforces GitHub URL allowlist', () {
      expect(AppUpdateService.compareSemver('v1.0.1', '1.0.0'), 1);
      expect(AppUpdateService.compareSemver('1.10.0', '1.2.0'), 1);
      expect(AppUpdateService.compareSemver('1.0.0', '1.0.0'), 0);
      expect(AppUpdateService.compareSemver('0.9.9', '1.0.0'), -1);

      expect(
        AppUpdateService.isAllowedReleaseUri(
          Uri.parse(
            'https://github.com/purshottamrakesh/Class-Snap/releases/download/v1.0.1/Class-Snap.apk',
          ),
        ),
        isTrue,
      );
      expect(
        AppUpdateService.isAllowedReleaseUri(
          Uri.parse('https://evil.example.com/Class-Snap.apk'),
        ),
        isFalse,
      );
      expect(
        AppUpdateService.isAllowedReleaseUri(
          Uri.parse('http://github.com/purshottamrakesh/Class-Snap/releases'),
        ),
        isFalse,
      );
    });

    test('handles newer releases, metadata gates, 404, and offline errors safely',
        () async {
      final requiredClient = MockClient((_) async {
        return http.Response(
          jsonEncode({
            'tag_name': 'v1.5.0',
            'name': 'Class Snap v1.5.0',
            'html_url':
                'https://github.com/purshottamrakesh/Class-Snap/releases/tag/v1.5.0',
            'body':
                'Added new export tools.\n<!-- class_snap_meta:{"min_version":"1.5.0","required":true,"billing_available":true} -->',
            'assets': [
              {
                'name': 'Class-Snap-v1.5.0.apk',
                'browser_download_url':
                    'https://github.com/purshottamrakesh/Class-Snap/releases/download/v1.5.0/Class-Snap-v1.5.0.apk',
              },
              {
                'name': 'Class-Snap-v1.5.0-iOS-unsigned.ipa',
                'browser_download_url':
                    'https://github.com/purshottamrakesh/Class-Snap/releases/download/v1.5.0/Class-Snap-v1.5.0-iOS-unsigned.ipa',
              },
            ],
          }),
          200,
        );
      });

      final requiredRes = await AppUpdateService.instance.checkForUpdates(
        client: requiredClient,
      );
      expect(requiredRes.status, UpdateCheckStatus.updateRequired);
      expect(requiredRes.release?.billingAvailable, isTrue);
      expect(
        requiredRes.release?.apkDownloadUri.toString(),
        contains('Class-Snap-v1.5.0.apk'),
      );
      expect(
        requiredRes.release?.ipaDownloadUri.toString(),
        contains('Class-Snap-v1.5.0-iOS-unsigned.ipa'),
      );

      final notFoundClient = MockClient((_) async => http.Response('{}', 404));
      final notFoundRes = await AppUpdateService.instance.checkForUpdates(
        client: notFoundClient,
      );
      expect(notFoundRes.status, UpdateCheckStatus.noPublishedRelease);

      final offlineClient =
          MockClient((_) async => throw const SocketException('Offline'));
      final offlineRes = await AppUpdateService.instance.checkForUpdates(
        client: offlineClient,
      );
      expect(offlineRes.status, UpdateCheckStatus.offlineOrUnavailable);
    });
  });

  group('Phase 3 Widget Smoke Tests', () {
    testWidgets('PortabilitySheet renders PDF export and ZIP backup controls',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            subjectsProvider.overrideWith(_TestSubjectsNotifier.new),
            slidesBySubjectProvider.overrideWith(_TestSlidesNotifier.new),
            notesBySubjectProvider.overrideWith(_TestNotesNotifier.new),
            timetableProvider.overrideWith(_TestTimetableNotifier.new),
          ],
          child: const MaterialApp(
            home: Scaffold(body: PortabilitySheet(initialSubjectId: 1)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Portability & Offline Backup'), findsOneWidget);
      expect(find.text('1-Tap Notes & Slides to PDF'), findsOneWidget);
      expect(find.text('Export PDF'), findsOneWidget);
      expect(find.text('Export Vault (.zip)'), findsOneWidget);
      expect(find.text('Restore (.zip)'), findsOneWidget);
      expect(
        find.textContaining('BYOK API keys stay in Android Keystore'),
        findsOneWidget,
      );
    });

    testWidgets(
        'FolderDetailScreen shows Export PDF button cleanly on narrow mobile',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            subjectsProvider.overrideWith(_TestSubjectsNotifier.new),
            slidesBySubjectProvider.overrideWith(_TestSlidesNotifier.new),
          ],
          child: const MaterialApp(
            home: FolderDetailScreen(subjectId: 1),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(seconds: 1));

      expect(find.byIcon(Icons.picture_as_pdf_rounded), findsOneWidget);
      expect(find.bySemanticsLabel('Export Subject to PDF'), findsOneWidget);
    });

    testWidgets('CameraScreen toggles between SINGLE and BURST 3x capture modes',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            subjectsProvider.overrideWith(_TestSubjectsNotifier.new),
            timetableProvider.overrideWith(_TestTimetableNotifier.new),
            selectedSubjectIdProvider.overrideWith((ref) => 1),
          ],
          child: const MaterialApp(
            home: CameraScreen(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(seconds: 1));

      expect(find.text('SINGLE'), findsOneWidget);
      expect(find.text('BURST 3×'), findsOneWidget);
      expect(find.text('3×'), findsNothing);

      await tester.tap(find.text('BURST 3×'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('BURST 3×'), findsOneWidget);
      expect(find.text('3×'), findsOneWidget);

      // Advance FakeAsync past availableCameras() 12s timeout so no timer remains pending
      await tester.pump(const Duration(seconds: 13));
    });

    testWidgets('DashboardScreen mobile Backup pill opens PortabilitySheet',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            subjectsProvider.overrideWith(_TestSubjectsNotifier.new),
            slidesBySubjectProvider.overrideWith(_TestSlidesNotifier.new),
            notesBySubjectProvider.overrideWith(_TestNotesNotifier.new),
            timetableProvider.overrideWith(_TestTimetableNotifier.new),
          ],
          child: const MaterialApp(
            home: DashboardScreen(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(seconds: 1));

      expect(find.text('Backup'), findsOneWidget);
      expect(find.text('Timetable'), findsOneWidget);
      expect(find.text('Vault & Support'), findsOneWidget);
      expect(find.text('Access'), findsNothing);
      expect(find.text('Updates'), findsNothing);
      expect(find.text('Feedback'), findsNothing);
      expect(find.text('Offline vault · On-device RAG'), findsNothing);
      await tester.tap(find.text('Backup'));
      await tester.pumpAndSettle();

      expect(find.text('Portability & Offline Backup'), findsOneWidget);
      expect(find.textContaining('Check App Updates'), findsOneWidget);
    });

    testWidgets(
        'DashboardScreen Vault & Support opens unified hub with streak, updates & feedback',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            subjectsProvider.overrideWith(_TestSubjectsNotifier.new),
            slidesBySubjectProvider.overrideWith(_TestSlidesNotifier.new),
            notesBySubjectProvider.overrideWith(_TestNotesNotifier.new),
            timetableProvider.overrideWith(_TestTimetableNotifier.new),
          ],
          child: const MaterialApp(
            home: DashboardScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Vault & Support'));
      await tester.pumpAndSettle();

      expect(find.text('Vault & Support'), findsWidgets);
      expect(find.textContaining('Study Streak'), findsOneWidget);
      expect(find.text('Last Backup & Restore'), findsOneWidget);
      expect(find.text('App Updates'), findsOneWidget);
      expect(find.text('Device Permissions'), findsOneWidget);
      expect(find.text('AI Study Assistant (BYOK)'), findsOneWidget);
      expect(find.text('Share Feedback & Support'), findsOneWidget);
    });

    testWidgets('PermissionsSheet renders camera, mic, storage & alert controls',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: PermissionsSheet(isFirstLaunchPrompt: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('App Permissions Setup'), findsOneWidget);
      expect(find.text('Camera Access'), findsOneWidget);
      expect(find.text('Microphone (Voice Access)'), findsOneWidget);
      expect(find.text('Local Storage & Photos'), findsOneWidget);
      expect(find.text('Notifications'), findsOneWidget);
      expect(find.text('All Permissions Ready'), findsOneWidget);
      expect(find.text('Test Alert'), findsOneWidget);
    });

    testWidgets('Empty Dashboard starts clean with Restore Backup CTA',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1100, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            subjectsProvider.overrideWith(_EmptySubjectsNotifier.new),
          ],
          child: const MaterialApp(
            home: DashboardScreen(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(seconds: 1));

      expect(find.text('Offline · ₹0 Local RAG'), findsNothing);
      expect(find.text('Your lecture vault is empty'), findsOneWidget);
      expect(find.text('Restore Backup (.zip)'), findsOneWidget);
      expect(find.text('Updates'), findsOneWidget);

      AppUpdateService.instance.latestResult.value = UpdateCheckResult(
        status: UpdateCheckStatus.updateAvailable,
        message: 'Version 1.3.0 is ready to download.',
        release: AppReleaseInfo(
          version: '1.3.0',
          tagName: 'v1.3.0',
          title: 'Class Snap v1.3.0',
          notes: 'New update ready.',
          releasePageUri: AppUpdateService.releasesPageUri,
        ),
      );
      addTearDown(() => AppUpdateService.instance.latestResult.value = null);
      await tester.pumpAndSettle();

      expect(
        find.text('Class Snap v1.3.0 available · Tap to update'),
        findsOneWidget,
      );
    });

    testWidgets('AppUpdateSheet renders safely with Release status',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: AppUpdateSheet(
              initialResult: UpdateCheckResult(
                status: UpdateCheckStatus.upToDate,
                message: 'Class Snap v1.0.0 is up to date.',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('App Updates'), findsOneWidget);
      expect(find.text('Class Snap v1.0.0 is up to date.'), findsOneWidget);
      expect(find.text('GitHub Releases'), findsOneWidget);
      expect(find.text('Backup Vault (.zip) First'), findsNothing);
    });

    testWidgets(
        'AppUpdateSheet shows ZIP transfer safety prompt on available Android update',
        (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AppUpdateSheet(
              initialResult: UpdateCheckResult(
                status: UpdateCheckStatus.updateAvailable,
                message: 'Version 1.4.0 is ready to download.',
                release: AppReleaseInfo(
                  version: '1.4.0',
                  tagName: 'v1.4.0',
                  title: 'Class Snap v1.4.0',
                  notes: 'Release signed for seamless in-place updates.',
                  releasePageUri: AppUpdateService.releasesPageUri,
                  apkDownloadUri: Uri.parse(
                    'https://github.com/purshottamrakesh/Class-Snap/releases/download/v1.4.0/Class-Snap-v1.4.0.apk',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Keep Your Data Safe While Updating'), findsOneWidget);
      expect(find.text('Backup Vault (.zip) First'), findsOneWidget);
      expect(find.text('Download (v1.4.0)'), findsOneWidget);
    });

    testWidgets(
        'FolderDetailScreen supports multi-select batch slide delete without overflow',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            subjectsProvider.overrideWith(_TestSubjectsNotifier.new),
            slidesBySubjectProvider.overrideWith(_MultiSlideTestNotifier.new),
          ],
          child: const MaterialApp(
            home: FolderDetailScreen(subjectId: 1),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('3 Slides'), findsOneWidget);
      expect(find.text('Select'), findsOneWidget);

      await tester.tap(find.text('Select'));
      await tester.pumpAndSettle();
      expect(find.text('0 Selected'), findsOneWidget);

      await tester.tap(find.text('Paging Basics'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Page Faults'));
      await tester.pumpAndSettle();

      expect(find.text('2 Selected'), findsOneWidget);
      expect(find.text('Delete (2)'), findsOneWidget);

      await tester.tap(find.text('Delete (2)'));
      await tester.pumpAndSettle();
      expect(find.text('Delete 2 Slides?'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Delete (2)'));
      await tester.pumpAndSettle();

      expect(find.text('1 Slide'), findsOneWidget);
      expect(find.text('TLB Caching'), findsOneWidget);
      expect(find.text('Paging Basics'), findsNothing);
      expect(find.text('Page Faults'), findsNothing);
    });
  });

  group('Camera Zoom (3x–8x)', () {
    test('buildZoomStops adapts cleanly across 3x, 4x, 8x+ and unsupported devices',
        () {
      expect(CameraScreen.buildZoomStops(1.0, 1.0), isEmpty);
      expect(CameraScreen.buildZoomStops(1.0, 3.0), equals([1.0, 2.0, 3.0]));
      expect(
        CameraScreen.buildZoomStops(1.0, 4.0),
        equals([1.0, 2.0, 3.0, 4.0]),
      );
      expect(
        CameraScreen.buildZoomStops(1.0, 12.0),
        equals([1.0, 2.0, 3.0, 5.0, 8.0]),
      );
      expect(
        CameraScreen.buildZoomStops(0.6, 10.0),
        equals([0.6, 1.0, 2.0, 3.0, 5.0, 8.0]),
      );
    });

    testWidgets('CameraZoomControls switches presets and expands fine slider',
        (WidgetTester tester) async {
      var zoom = 1.0;
      var showSlider = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            backgroundColor: Colors.black,
            body: Center(
              child: StatefulBuilder(
                builder: (context, setModalState) {
                  return CameraZoomControls(
                    minZoom: 1.0,
                    maxZoom: 8.0,
                    currentZoom: zoom,
                    zoomStops: const [1.0, 2.0, 3.0, 5.0, 8.0],
                    showSlider: showSlider,
                    onToggleSlider: () =>
                        setModalState(() => showSlider = !showSlider),
                    onZoomChanged: (next) => setModalState(() => zoom = next),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('3×'));
      await tester.pumpAndSettle();
      expect(zoom, 3.0);

      await tester.tap(find.text('8×'));
      await tester.pumpAndSettle();
      expect(zoom, 8.0);

      await tester.tap(find.byIcon(Icons.tune_rounded));
      await tester.pumpAndSettle();
      expect(find.byType(Slider), findsOneWidget);
    });
  });

  group('Capture Details, Home Folder Choice & Feedback', () {
    testWidgets(
        'CaptureDetailsSheet requires choosing available folder from Home and saves topic + note',
        (WidgetTester tester) async {
      CaptureDetailsResult? capturedResult;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            subjectsProvider.overrideWith(_MultiSubjectsNotifier.new),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: FilledButton(
                    onPressed: () async {
                      capturedResult = await CaptureDetailsSheet.show(
                        context,
                        photoCount: 1,
                        lockSubject: false,
                      );
                    },
                    child: const Text('Open Sheet'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Sheet'));
      await tester.pumpAndSettle();

      expect(find.text('Save Captured Slide'), findsOneWidget);
      expect(find.text('Save to Subject Folder'), findsOneWidget);
      expect(find.text('Operating Systems'), findsOneWidget);
      expect(find.text('Data Mining'), findsOneWidget);
      expect(find.text('New Subject'), findsOneWidget);

      // Tapping Save Slide without picking a folder shows helpful validation.
      await tester.tap(find.text('Save Slide'));
      await tester.pumpAndSettle();
      expect(
        find.text('Please choose a subject folder above to save.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Data Mining'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Topic Title (Optional)'),
        'Apriori Pruning',
      );
      await tester.enterText(
        find.widgetWithText(
          TextField,
          'Brief Description / Sticky Notes (Optional)',
        ),
        'Important 10-mark exam theorem',
      );
      await tester.tap(find.text('Save Slide'));
      await tester.pumpAndSettle();

      expect(capturedResult, isNotNull);
      expect(capturedResult!.subjectId, 2);
      expect(capturedResult!.topicLabel, 'Apriori Pruning');
      expect(capturedResult!.noteText, 'Important 10-mark exam theorem');
    });

    testWidgets(
        'CaptureDetailsSheet skips folder choice when opened directly from Subject Folder',
        (WidgetTester tester) async {
      CaptureDetailsResult? capturedResult;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            subjectsProvider.overrideWith(_MultiSubjectsNotifier.new),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: FilledButton(
                    onPressed: () async {
                      capturedResult = await CaptureDetailsSheet.show(
                        context,
                        photoCount: 1,
                        lockSubject: true,
                        initialSubjectId: 1,
                        fixedSubjectName: 'Operating Systems',
                      );
                    },
                    child: const Text('Open Folder Capture Sheet'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Folder Capture Sheet'));
      await tester.pumpAndSettle();

      expect(find.text('Add Topic & Sticky Note'), findsOneWidget);
      expect(find.text('Save to Subject Folder'), findsNothing);
      expect(
        find.textContaining('Stored in Operating Systems'),
        findsOneWidget,
      );

      await tester.enterText(
        find.widgetWithText(TextField, 'Topic Title (Optional)'),
        'Paging',
      );
      await tester.tap(find.text('Save Details'));
      await tester.pumpAndSettle();

      expect(capturedResult, isNotNull);
      expect(capturedResult!.subjectId, 1);
      expect(capturedResult!.topicLabel, 'Paging');
    });

    testWidgets('FeedbackSheet renders email feedback and GitHub star CTA',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: FeedbackSheet(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Share Feedback & Support'), findsOneWidget);
      expect(find.text('Star Repo'), findsOneWidget);
      expect(find.text('Send Feedback Email'), findsOneWidget);
      expect(find.text('purshottamrakesh0@gmail.com'), findsOneWidget);
    });

    test('computeFeedbackScheduleTime schedules 12 hours after install', () {
      tz_data.initializeTimeZones();
      final installedAt = tz.TZDateTime(tz.UTC, 2026, 12, 12, 8, 30);
      final scheduled =
          NotificationService.computeFeedbackScheduleTime(installedAt);
      expect(scheduled.difference(installedAt), const Duration(hours: 12));
      expect(scheduled.hour, 20);
      expect(scheduled.minute, 30);
    });
  });

  group('AppUpdateService Resumable SHA-256 Downloader', () {
    tearDown(() {
      AppUpdateService.instance.downloadState.value =
          const UpdateDownloadState.idle();
    });

    test('parses .sha256 sidecar, ZIP magic header, and Content-Range totals',
        () {
      const digest =
          'A1B2C3D4E5F60718293A4B5C6D7E8F90123456789ABCDEF0123456789ABCDEF0';
      expect(
        AppUpdateService.parseSha256FileContent(
          '$digest  Class-Snap-v1.3.0.apk\n',
        ),
        digest.toLowerCase(),
      );
      expect(AppUpdateService.parseSha256FileContent('invalid'), isNull);

      expect(
        AppUpdateService.hasApkZipMagicHeader([0x50, 0x4B, 0x03, 0x04, 1, 2]),
        isTrue,
      );
      expect(
        AppUpdateService.hasApkZipMagicHeader(utf8.encode('<html>404</html>')),
        isFalse,
      );
      expect(
        AppUpdateService.parseTotalBytesFromContentRange('bytes 512-2047/2048'),
        2048,
      );
    });

    test('checkForUpdates captures .apk.sha256 URI and apkSizeBytes', () async {
      final client = MockClient((_) async {
        return http.Response(
          jsonEncode({
            'tag_name': 'v1.4.0',
            'name': 'Class Snap v1.4.0',
            'html_url':
                'https://github.com/purshottamrakesh/Class-Snap/releases/tag/v1.4.0',
            'body': 'Resumable updater.',
            'assets': [
              {
                'name': 'Class-Snap-v1.4.0.apk',
                'size': 424242,
                'browser_download_url':
                    'https://github.com/purshottamrakesh/Class-Snap/releases/download/v1.4.0/Class-Snap-v1.4.0.apk',
              },
              {
                'name': 'Class-Snap-v1.4.0.apk.sha256',
                'size': 90,
                'browser_download_url':
                    'https://github.com/purshottamrakesh/Class-Snap/releases/download/v1.4.0/Class-Snap-v1.4.0.apk.sha256',
              },
            ],
          }),
          200,
        );
      });

      final res = await AppUpdateService.instance.checkForUpdates(client: client);
      expect(res.release?.apkSizeBytes, 424242);
      expect(
        res.release?.apkSha256Uri.toString(),
        endsWith('Class-Snap-v1.4.0.apk.sha256'),
      );
    });

    test(
        'downloadAndVerifyApk auto-resumes via HTTP Range after mid-stream drop and verifies SHA-256',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('apk_resume_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final payload = Uint8List.fromList([
        0x50,
        0x4B,
        0x03,
        0x04,
        ...List<int>.generate(2044, (i) => (i * 17) & 0xFF),
      ]);
      final expectedHex = sha256.convert(payload).toString().toLowerCase();

      var apkCalls = 0;
      String? observedRangeHeader;
      final client = MockClient.streaming((request, _) async {
        if (request.url.path.endsWith('.apk.sha256')) {
          return http.StreamedResponse(
            Stream.value(utf8.encode('$expectedHex  Class-Snap-v1.4.0.apk\n')),
            200,
          );
        }
        apkCalls += 1;
        if (apkCalls == 1) {
          Stream<List<int>> droppingStream() async* {
            yield payload.sublist(0, 512);
            throw const SocketException('Wi-Fi switched to mobile data');
          }

          return http.StreamedResponse(
            droppingStream(),
            200,
            contentLength: payload.length,
          );
        }

        observedRangeHeader = request.headers['range'];
        expect(observedRangeHeader, 'bytes=512-');
        return http.StreamedResponse(
          Stream.value(payload.sublist(512)),
          206,
          headers: {
            'content-range': 'bytes 512-${payload.length - 1}/${payload.length}',
          },
          contentLength: payload.length - 512,
        );
      });

      final release = AppReleaseInfo(
        version: '1.4.0',
        tagName: 'v1.4.0',
        title: 'Class Snap v1.4.0',
        notes: '',
        releasePageUri: AppUpdateService.releasesPageUri,
        apkDownloadUri: Uri.parse(
          'https://github.com/purshottamrakesh/Class-Snap/releases/download/v1.4.0/Class-Snap-v1.4.0.apk',
        ),
        apkSha256Uri: Uri.parse(
          'https://github.com/purshottamrakesh/Class-Snap/releases/download/v1.4.0/Class-Snap-v1.4.0.apk.sha256',
        ),
        apkSizeBytes: payload.length,
      );

      final downloaded = await AppUpdateService.instance.downloadAndVerifyApk(
        release,
        client: client,
        overrideDir: tempDir,
        retryBaseDelay: Duration.zero,
      );

      expect(downloaded, isNotNull);
      expect(await downloaded!.readAsBytes(), equals(payload));
      expect(observedRangeHeader, 'bytes=512-');
      expect(
        AppUpdateService.instance.downloadState.value.phase,
        UpdateDownloadPhase.readyToInstall,
      );
      expect(
        AppUpdateService.instance.downloadState.value.expectedSha256,
        expectedHex,
      );
    });

    test('downloadAndVerifyApk rejects corrupted SHA-256 payload', () async {
      final tempDir = await Directory.systemTemp.createTemp('apk_bad_sha_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final payload = Uint8List.fromList([
        0x50,
        0x4B,
        0x03,
        0x04,
        ...List<int>.filled(512, 9),
      ]);
      const wrongDigest =
          '0000000000000000000000000000000000000000000000000000000000000000';

      final client = MockClient.streaming((request, _) async {
        if (request.url.path.endsWith('.apk.sha256')) {
          return http.StreamedResponse(
            Stream.value(utf8.encode('$wrongDigest  Class-Snap-v1.4.0.apk')),
            200,
          );
        }
        return http.StreamedResponse(
          Stream.value(payload),
          200,
          contentLength: payload.length,
        );
      });

      final release = AppReleaseInfo(
        version: '1.4.0',
        tagName: 'v1.4.0',
        title: 'Class Snap v1.4.0',
        notes: '',
        releasePageUri: AppUpdateService.releasesPageUri,
        apkDownloadUri: Uri.parse(
          'https://github.com/purshottamrakesh/Class-Snap/releases/download/v1.4.0/Class-Snap-v1.4.0.apk',
        ),
        apkSha256Uri: Uri.parse(
          'https://github.com/purshottamrakesh/Class-Snap/releases/download/v1.4.0/Class-Snap-v1.4.0.apk.sha256',
        ),
        apkSizeBytes: payload.length,
      );

      final result = await AppUpdateService.instance.downloadAndVerifyApk(
        release,
        client: client,
        overrideDir: tempDir,
        retryBaseDelay: Duration.zero,
      );
      expect(result, isNull);
      expect(
        AppUpdateService.instance.downloadState.value.phase,
        UpdateDownloadPhase.error,
      );
    });
  });

  group('Study Streak, Exam Countdown & Backup v3', () {
    test('StudyStreakService computes consecutive, same-day & broken streaks',
        () {
      const initial = StudyStreakState();
      final day1 = DateTime(2026, 12, 10, 9, 0);
      final s1 = StudyStreakService.computeNextStreak(initial, day1);
      expect(s1.currentStreakDays, 1);
      expect(s1.longestStreakDays, 1);
      expect(s1.todayActivityCount, 1);

      final day1Later = DateTime(2026, 12, 10, 20, 0);
      final s1Again = StudyStreakService.computeNextStreak(s1, day1Later);
      expect(s1Again.currentStreakDays, 1);
      expect(s1Again.todayActivityCount, 2);

      final day2 = DateTime(2026, 12, 11, 10, 0);
      final s2 = StudyStreakService.computeNextStreak(s1Again, day2);
      expect(s2.currentStreakDays, 2);
      expect(s2.longestStreakDays, 2);
      expect(s2.todayActivityCount, 1);
      expect(s2.effectiveStreak(now: day2), 2);
      expect(
        s2.effectiveStreak(now: DateTime(2026, 12, 13, 10, 0)),
        0,
      );

      final day5 = DateTime(2026, 12, 14, 10, 0);
      final sReset = StudyStreakService.computeNextStreak(s2, day5);
      expect(sReset.currentStreakDays, 1);
      expect(sReset.longestStreakDays, 2);
    });

    test('Subject computes calendar daysUntilExam & countdown labels', () {
      final now = DateTime(2026, 12, 13, 14, 30);
      final todaySub = Subject(
        id: 1,
        name: 'OS',
        colorHex: '#6366F1',
        createdAt: 1,
        examDateMs: DateTime(2026, 12, 13, 9, 0).millisecondsSinceEpoch,
      );
      expect(todaySub.daysUntilExam(now: now), 0);
      expect(todaySub.examCountdownLabel(now: now), 'Exam Today');

      final tomorrowSub = todaySub.copyWith(
        examDateMs: DateTime(2026, 12, 14, 18, 0).millisecondsSinceEpoch,
      );
      expect(tomorrowSub.examCountdownLabel(now: now), 'Exam Tomorrow');

      final fiveDaySub = todaySub.copyWith(
        examDateMs: DateTime(2026, 12, 18, 10, 0).millisecondsSinceEpoch,
      );
      expect(fiveDaySub.examCountdownLabel(now: now), 'Exam in 5d');

      final pastSub = todaySub.copyWith(
        examDateMs: DateTime(2026, 12, 11, 10, 0).millisecondsSinceEpoch,
      );
      expect(pastSub.examCountdownLabel(now: now), 'Exam passed');

      final cleared = fiveDaySub.copyWith(clearExamDate: true);
      expect(cleared.examDateMs, isNull);
      expect(cleared.examCountdownLabel(now: now), isNull);
    });

    test('ZipBackupService preserves optional exam_date & BackupMetadata', () {
      final validated = ZipBackupService.validateDatabasePayload({
        'subjects': [
          {
            'id': 1,
            'name': 'DBMS',
            'color_hex': '#6366F1',
            'created_at': 100,
            'exam_date': 1798000000000,
          },
          {
            'id': 2,
            'name': 'CN',
            'color_hex': '#06B6D4',
            'created_at': 200,
          },
        ],
        'timetable': <dynamic>[],
        'slides': <dynamic>[],
        'notes': <dynamic>[],
        'note_chunks': <dynamic>[],
        'chat_messages': <dynamic>[],
      });
      expect(validated['subjects']![0]['exam_date'], 1798000000000);
      expect(validated['subjects']![1]['exam_date'], isNull);

      const meta = BackupMetadata(
        exportedAtIso: '2026-12-13T10:15:00Z',
        fileName: 'class_snap_vault.zip',
        displayPath: 'Downloads/ClassSnap/class_snap_vault.zip',
        zipBytesLength: 102400,
        assetCount: 4,
      );
      final roundTrip = BackupMetadata.fromJson(meta.toJson());
      expect(roundTrip.fileName, 'class_snap_vault.zip');
      expect(roundTrip.zipBytesLength, 102400);
      expect(roundTrip.assetCount, 4);
    });
  });

  group('SlideImageTransform Offline Crop & 90° Rotation', () {
    Future<Uint8List> makeTestPng(int width, int height) async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(
        recorder,
        Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      );
      canvas.drawRect(
        Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        Paint()..color = const Color(0xFF6366F1),
      );
      final pic = recorder.endRecording();
      final img = await pic.toImage(width, height);
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      return bytes!.buffer.asUint8List();
    }

    test('clampNormalizedCrop enforces bounds and min extent', () {
      final clamped = SlideImageTransform.clampNormalizedCrop(
        const Rect.fromLTRB(-0.5, 0.95, 0.02, 1.4),
      );
      expect(clamped.left, 0.0);
      expect(clamped.top, closeTo(0.90, 0.001));
      expect(clamped.right, closeTo(0.10, 0.001));
      expect(clamped.bottom, 1.0);
    });

    test('transformBytes swaps dimensions on 90° rotation and crops cleanly',
        () async {
      final srcPng = await makeTestPng(40, 20);
      final rotated = await SlideImageTransform.transformBytes(
        srcPng,
        quarterTurns: 1,
      );
      final codecRot = await ui.instantiateImageCodec(rotated);
      final frameRot = await codecRot.getNextFrame();
      expect(frameRot.image.width, 20);
      expect(frameRot.image.height, 40);
      frameRot.image.dispose();
      codecRot.dispose();

      final cropped = await SlideImageTransform.transformBytes(
        srcPng,
        normalizedCrop: const Rect.fromLTWH(0.25, 0, 0.5, 0.5),
      );
      final codecCrop = await ui.instantiateImageCodec(cropped);
      final frameCrop = await codecCrop.getNextFrame();
      expect(frameCrop.image.width, 20);
      expect(frameCrop.image.height, 10);
      frameCrop.image.dispose();
      codecCrop.dispose();
    });
  });

  group('v1.3.0 Student Workflow Widgets', () {
    testWidgets(
        'SlideViewerScreen shows Crop/Share controls and interactive OCR drawer',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            slidesBySubjectProvider.overrideWith(_TestSlidesNotifier.new),
          ],
          child: const MaterialApp(
            home: SlideViewerScreen(subjectId: 1, initialIndex: 0),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('Crop & Rotate Slide'), findsOneWidget);
      expect(find.byTooltip('Share Slide'), findsOneWidget);
      expect(find.text('OCR'), findsOneWidget);

      await tester.tap(find.text('OCR'));
      await tester.pumpAndSettle();

      expect(find.text('OCR Text'), findsOneWidget);
      expect(find.text('OCR Indexed'), findsOneWidget);
      expect(
        find.text('Coffman conditions prevent circular wait.'),
        findsOneWidget,
      );
      expect(find.text('Copy'), findsOneWidget);
      expect(find.text('Edit'), findsOneWidget);
      expect(find.text('Re-run OCR'), findsOneWidget);

      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      expect(find.text('Edit Extracted Slide Text'), findsOneWidget);

      await tester.enterText(
        find.byType(TextField).last,
        'Updated Banker safety condition.',
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.text('Updated Banker safety condition.'), findsOneWidget);
    });

    testWidgets(
        'BentoSubjectCard displays upcoming Exam Countdown pill & SubjectPickerSheet shows Exam Date chip',
        (WidgetTester tester) async {
      final now = DateTime.now();
      final threeDaysFromNow = DateTime(now.year, now.month, now.day, 12)
          .add(const Duration(days: 3))
          .millisecondsSinceEpoch;
      final subject = Subject(
        id: 1,
        name: 'Operating Systems',
        colorHex: '#6366F1',
        createdAt: 1,
        slideCount: 4,
        masteredCount: 2,
        examDateMs: threeDaysFromNow,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            subjectsProvider.overrideWith(_TestSubjectsNotifier.new),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  BentoSubjectCard(
                    subject: subject,
                    index: 0,
                    onTap: () {},
                    onLongPress: () {},
                  ),
                  const Expanded(
                    child: SingleChildScrollView(
                      child: SubjectPickerSheet(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Exam in 3d'), findsOneWidget);
      expect(find.text('Optional: Set Exam Date'), findsOneWidget);
    });

    testWidgets(
        'AppUpdateSheet renders resumable download progress, SHA-256 badge & Pause/Cancel',
        (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        AppUpdateService.instance.downloadState.value =
            const UpdateDownloadState.idle();
      });

      AppUpdateService.instance.downloadState.value = const UpdateDownloadState(
        phase: UpdateDownloadPhase.downloading,
        tagName: 'v1.4.0',
        downloadedBytes: 1024 * 1024,
        totalBytes: 2 * 1024 * 1024,
        expectedSha256:
            'abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789',
        statusHint: 'Downloading v1.4.0 APK...',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AppUpdateSheet(
              initialResult: UpdateCheckResult(
                status: UpdateCheckStatus.updateAvailable,
                message: 'Version 1.4.0 is ready to download.',
                release: AppReleaseInfo(
                  version: '1.4.0',
                  tagName: 'v1.4.0',
                  title: 'Class Snap v1.4.0',
                  notes: 'Resumable update',
                  releasePageUri: AppUpdateService.releasesPageUri,
                  apkDownloadUri: Uri.parse(
                    'https://github.com/purshottamrakesh/Class-Snap/releases/download/v1.4.0/Class-Snap-v1.4.0.apk',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('50%'), findsOneWidget);
      expect(find.textContaining('SHA-256:'), findsOneWidget);
      expect(find.text('Pause'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
    });
  });
}
