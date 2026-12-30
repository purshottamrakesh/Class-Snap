import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';
import '../../features/assistant/services/rag_engine.dart';
import 'models/note_item.dart';
import 'models/slide_item.dart';
import 'models/subject.dart';
import 'models/timetable_slot.dart';

/// Singleton SQLite + FTS5/Indexed-Fallback database helper for Class Snap.
///
/// Enforces `PRAGMA foreign_keys = ON` on every open, automatically uses SQLite
/// FTS5 where available (iOS & FTS5-enabled Android builds) while seamlessly
/// falling back to indexed SQLite tables + tokenized `LIKE` search on Android
/// devices whose system SQLite lacks the `fts5` module.
class DbHelper {
  DbHelper._();
  static final DbHelper instance = DbHelper._();

  static const _dbName = 'class_snap.db';
  static const _dbVersion = 4;
  static const _uuid = Uuid();

  Database? _db;
  Future<Database>? _opening;
  bool _fts5Supported = false;

  @visibleForTesting
  bool get isFts5Enabled => _fts5Supported;

  /// Extracts safe alphanumeric search tokens for both FTS5 and LIKE fallback.
  static List<String> extractSearchTokens(String rawQuery) {
    return RegExp(r'[a-zA-Z0-9]+')
        .allMatches(rawQuery.trim())
        .map((m) => m.group(0)!)
        .where((t) => t.isNotEmpty)
        .toList();
  }

  /// Sanitizes user queries into a safe FTS5 prefix expression so operators
  /// (`*`, `"`, `:`, `OR`) never crash SQLite.
  static String buildFts5PrefixQuery(String rawQuery) {
    final tokens = extractSearchTokens(rawQuery);
    if (tokens.isEmpty) return '';
    return tokens.map((t) => '$t*').join(' ');
  }

  Future<Database> get database async {
    if (_db != null && _db!.isOpen) return _db!;
    if (_opening != null) return _opening!;
    final future = _open();
    _opening = future;
    try {
      final db = await future;
      _db = db;
      return db;
    } finally {
      _opening = null;
    }
  }

  Future<Database> _open() async {
    final dbDir = await getDatabasesPath();
    final dbPath = p.join(dbDir, _dbName);

    return openDatabase(
      dbPath,
      version: _dbVersion,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON;');
      },
      onCreate: (db, version) async {
        await _createCoreTables(db);
        await _createAssistantCoreTables(db);
        await _ensureSubjectExamDateColumn(db);
        await _ensureSlideV4Columns(db);
        await _ensureSearchObjects(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await _createAssistantCoreTables(db);
        }
        if (oldVersion < 3) {
          await _ensureSubjectExamDateColumn(db);
        }
        if (oldVersion < 4) {
          await _ensureSlideV4Columns(db);
        }
        await _ensureSearchObjects(db);
      },
      onOpen: (db) async {
        await _createCoreTables(db);
        await _createAssistantCoreTables(db);
        await _ensureSubjectExamDateColumn(db);
        await _ensureSlideV4Columns(db);
        await _ensureSearchObjects(db);
      },
    );
  }

  Future<void> _createCoreTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS subjects (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        color_hex TEXT NOT NULL,
        icon_key TEXT DEFAULT 'book',
        created_at INTEGER NOT NULL,
        exam_date INTEGER
      );
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS timetable (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        subject_id INTEGER NOT NULL,
        day_of_week INTEGER NOT NULL,
        start_minutes INTEGER NOT NULL,
        end_minutes INTEGER NOT NULL,
        FOREIGN KEY (subject_id) REFERENCES subjects(id) ON DELETE CASCADE
      );
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS slides (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        subject_id INTEGER NOT NULL,
        topic_label TEXT DEFAULT '',
        image_rel_path TEXT NOT NULL,
        sort_order INTEGER NOT NULL,
        ocr_text TEXT DEFAULT '',
        ocr_status INTEGER DEFAULT 0,
        revision_status INTEGER DEFAULT 0,
        note_text TEXT DEFAULT '',
        audio_rel_path TEXT,
        tags TEXT DEFAULT '',
        source_url TEXT DEFAULT '',
        captured_at INTEGER NOT NULL,
        FOREIGN KEY (subject_id) REFERENCES subjects(id) ON DELETE CASCADE
      );
    ''');

    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_slides_subject ON slides(subject_id, sort_order);',
    );
  }

  Future<void> _ensureSubjectExamDateColumn(Database db) async {
    final cols = await db.rawQuery('PRAGMA table_info(subjects);');
    final hasExamDate = cols.any((c) => c['name'] == 'exam_date');
    if (!hasExamDate) {
      await db.execute('ALTER TABLE subjects ADD COLUMN exam_date INTEGER;');
    }
  }

  Future<void> _ensureSlideV4Columns(Database db) async {
    final cols = await db.rawQuery('PRAGMA table_info(slides);');
    final colNames = cols.map((c) => c['name']).toSet();
    if (!colNames.contains('tags')) {
      await db.execute("ALTER TABLE slides ADD COLUMN tags TEXT DEFAULT '';");
    }
    if (!colNames.contains('source_url')) {
      await db.execute(
        "ALTER TABLE slides ADD COLUMN source_url TEXT DEFAULT '';",
      );
    }
  }

  Future<void> _createAssistantCoreTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS notes (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        subject_id INTEGER NOT NULL,
        title TEXT NOT NULL,
        content TEXT NOT NULL,
        source_type INTEGER DEFAULT 0,
        page_count INTEGER DEFAULT 1,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        FOREIGN KEY (subject_id) REFERENCES subjects(id) ON DELETE CASCADE
      );
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS note_chunks (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        note_id INTEGER NOT NULL,
        subject_id INTEGER NOT NULL,
        chunk_index INTEGER NOT NULL,
        page_number INTEGER,
        content TEXT NOT NULL,
        FOREIGN KEY (note_id) REFERENCES notes(id) ON DELETE CASCADE,
        FOREIGN KEY (subject_id) REFERENCES subjects(id) ON DELETE CASCADE
      );
    ''');

    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_notes_subject ON notes(subject_id, updated_at);',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_chunks_subject ON note_chunks(subject_id, note_id);',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS chat_messages (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        subject_id INTEGER NOT NULL,
        role INTEGER NOT NULL,
        content TEXT NOT NULL,
        citations_json TEXT DEFAULT '[]',
        is_no_answer INTEGER DEFAULT 0,
        created_at INTEGER NOT NULL,
        FOREIGN KEY (subject_id) REFERENCES subjects(id) ON DELETE CASCADE
      );
    ''');
  }

  /// Initializes FTS5 virtual tables when supported by the platform SQLite
  /// build, or standard SQLite index tables when FTS5 is absent (common on
  /// Android OEM builds). Never throws on missing `fts5`.
  Future<void> _ensureSearchObjects(Database db) async {
    final existingRows = await db.rawQuery(
      "SELECT name, sql FROM sqlite_master WHERE type = 'table' AND name IN ('fts_slides', 'fts_note_chunks')",
    );
    final existingSql = <String, String>{
      for (final row in existingRows)
        if (row['name'] is String)
          row['name'] as String: ((row['sql'] as String?) ?? '').toLowerCase(),
    };

    var slidesSearchReady = existingSql.containsKey('fts_slides');
    var chunksSearchReady = existingSql.containsKey('fts_note_chunks');

    if (slidesSearchReady && existingSql['fts_slides']!.contains('fts5')) {
      try {
        await db.rawQuery('SELECT slide_id FROM fts_slides LIMIT 1;');
        if (chunksSearchReady) {
          await db.rawQuery('SELECT chunk_id FROM fts_note_chunks LIMIT 1;');
        }
        _fts5Supported = true;
      } catch (_) {
        await _dropSearchObjects(db);
        slidesSearchReady = false;
        chunksSearchReady = false;
        _fts5Supported = false;
      }
    } else if (slidesSearchReady) {
      _fts5Supported = false;
    }

    if (!slidesSearchReady || !chunksSearchReady) {
      // Probe FTS5 support cleanly before committing to either FTS5 or standard tables.
      var canUseFts5 = true;
      try {
        if (!slidesSearchReady) {
          await db.execute('''
            CREATE VIRTUAL TABLE fts_slides USING fts5(
              slide_id UNINDEXED,
              topic_label,
              ocr_text,
              note_text
            );
          ''');
        }
        if (!chunksSearchReady) {
          await db.execute('''
            CREATE VIRTUAL TABLE fts_note_chunks USING fts5(
              chunk_id UNINDEXED,
              subject_id UNINDEXED,
              content
            );
          ''');
        }
      } catch (_) {
        canUseFts5 = false;
        await _dropSearchObjects(db);
      }

      if (!canUseFts5) {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS fts_slides (
            slide_id INTEGER PRIMARY KEY,
            topic_label TEXT DEFAULT '',
            ocr_text TEXT DEFAULT '',
            note_text TEXT DEFAULT ''
          );
        ''');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS fts_note_chunks (
            chunk_id INTEGER PRIMARY KEY,
            subject_id INTEGER,
            content TEXT DEFAULT ''
          );
        ''');
      }
      _fts5Supported = canUseFts5;
    }

    // Ensure sync triggers exist (syntax works identically on both FTS5 and standard tables).
    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS trg_slides_ai AFTER INSERT ON slides BEGIN
        DELETE FROM fts_slides WHERE slide_id = new.id;
        INSERT INTO fts_slides(slide_id, topic_label, ocr_text, note_text)
        VALUES (new.id, new.topic_label, new.ocr_text, new.note_text);
      END;
    ''');
    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS trg_slides_au AFTER UPDATE OF topic_label, ocr_text, note_text ON slides BEGIN
        DELETE FROM fts_slides WHERE slide_id = old.id;
        INSERT INTO fts_slides(slide_id, topic_label, ocr_text, note_text)
        VALUES (new.id, new.topic_label, new.ocr_text, new.note_text);
      END;
    ''');
    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS trg_slides_ad AFTER DELETE ON slides BEGIN
        DELETE FROM fts_slides WHERE slide_id = old.id;
      END;
    ''');
    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS trg_chunks_ai AFTER INSERT ON note_chunks BEGIN
        DELETE FROM fts_note_chunks WHERE chunk_id = new.id;
        INSERT INTO fts_note_chunks(chunk_id, subject_id, content)
        VALUES (new.id, new.subject_id, new.content);
      END;
    ''');
    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS trg_chunks_ad AFTER DELETE ON note_chunks BEGIN
        DELETE FROM fts_note_chunks WHERE chunk_id = old.id;
      END;
    ''');

    // Backfill search index if core tables already contain rows after recovery/upgrade.
    if (!slidesSearchReady) {
      await db.execute('''
        INSERT INTO fts_slides(slide_id, topic_label, ocr_text, note_text)
        SELECT id, topic_label, ocr_text, note_text FROM slides;
      ''');
    }
    if (!chunksSearchReady) {
      await db.execute('''
        INSERT INTO fts_note_chunks(chunk_id, subject_id, content)
        SELECT id, subject_id, content FROM note_chunks;
      ''');
    }
  }

  Future<void> _dropSearchObjects(Database db) async {
    for (final trg in const [
      'trg_slides_ai',
      'trg_slides_au',
      'trg_slides_ad',
      'trg_chunks_ai',
      'trg_chunks_ad',
    ]) {
      try {
        await db.execute('DROP TRIGGER IF EXISTS $trg;');
      } catch (_) {}
    }
    for (final tbl in const ['fts_slides', 'fts_note_chunks']) {
      try {
        await db.execute('DROP TABLE IF EXISTS $tbl;');
      } catch (_) {}
    }
  }

  // ── Subject CRUD ───────────────────────────────────────────────────────────

  Future<List<Subject>> getSubjectsWithStats() async {
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT
        s.*,
        COUNT(sl.id) AS slide_count,
        COALESCE(SUM(CASE WHEN sl.revision_status = 1 THEN 1 ELSE 0 END), 0) AS mastered_count
      FROM subjects s
      LEFT JOIN slides sl ON sl.subject_id = s.id
      GROUP BY s.id
      ORDER BY s.created_at ASC;
    ''');
    return rows.map(Subject.fromMap).toList();
  }

  Future<Subject> insertSubject(Subject subject) async {
    final db = await database;
    final id = await db.insert('subjects', subject.toMap());
    return subject.copyWith(id: id);
  }

  Future<void> updateSubject(Subject subject) async {
    if (subject.id == null) return;
    final db = await database;
    await db.update(
      'subjects',
      subject.toMap(),
      where: 'id = ?',
      whereArgs: [subject.id],
    );
  }

  Future<void> deleteSubject(int subjectId) async {
    final db = await database;
    await db.delete('subjects', where: 'id = ?', whereArgs: [subjectId]);
  }

  // ── Slide CRUD & Batch Reordering ──────────────────────────────────────────

  Future<List<SlideItem>> getSlidesForSubject(int subjectId) async {
    final db = await database;
    final rows = await db.query(
      'slides',
      where: 'subject_id = ?',
      whereArgs: [subjectId],
      orderBy: 'sort_order ASC, id ASC',
    );
    return rows.map(SlideItem.fromMap).toList();
  }

  Future<int> getNextSortOrder(int subjectId) async {
    final db = await database;
    final result = await db.rawQuery(
      'SELECT COALESCE(MAX(sort_order), -1) + 1 AS next_order FROM slides WHERE subject_id = ?',
      [subjectId],
    );
    return (result.first['next_order'] as int?) ?? 0;
  }

  Future<SlideItem> insertSlide(SlideItem slide) async {
    final db = await database;
    final id = await db.insert('slides', slide.toMap());
    return slide.copyWith(id: id);
  }

  Future<void> updateSlide(SlideItem slide) async {
    if (slide.id == null) return;
    final db = await database;
    await db.update(
      'slides',
      slide.toMap(),
      where: 'id = ? AND subject_id = ?',
      whereArgs: [slide.id, slide.subjectId],
    );
  }

  Future<void> deleteSlide(int slideId, {int? subjectId}) async {
    final db = await database;
    if (subjectId != null) {
      await db.delete(
        'slides',
        where: 'id = ? AND subject_id = ?',
        whereArgs: [slideId, subjectId],
      );
      return;
    }
    await db.delete('slides', where: 'id = ?', whereArgs: [slideId]);
  }

  /// Atomically deletes multiple slides in a single SQLite transaction,
  /// scoped to [subjectId] when supplied. Associated `fts_slides` rows are
  /// cleaned up via `trg_slides_ad`.
  Future<void> deleteSlides(List<int> slideIds, {int? subjectId}) async {
    final cleanIds = slideIds.where((id) => id > 0).toSet().toList();
    if (cleanIds.isEmpty) return;
    final db = await database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final id in cleanIds) {
        if (subjectId != null) {
          batch.delete(
            'slides',
            where: 'id = ? AND subject_id = ?',
            whereArgs: [id, subjectId],
          );
        } else {
          batch.delete('slides', where: 'id = ?', whereArgs: [id]);
        }
      }
      await batch.commit(noResult: true);
    });
  }

  /// Persists custom study order in a single atomic SQLite batch transaction.
  Future<void> batchUpdateSortOrder(List<SlideItem> orderedSlides) async {
    final db = await database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (var i = 0; i < orderedSlides.length; i++) {
        final slide = orderedSlides[i];
        if (slide.id == null) continue;
        batch.update(
          'slides',
          {'sort_order': i},
          where: 'id = ?',
          whereArgs: [slide.id],
        );
      }
      await batch.commit(noResult: true);
    });
  }

  // ── Private Notes, Chunks & Chat History (Subject-Scoped) ──────────────────

  Future<List<NoteItem>> getNotesForSubject(int subjectId) async {
    final db = await database;
    final rows = await db.query(
      'notes',
      where: 'subject_id = ?',
      whereArgs: [subjectId],
      orderBy: 'updated_at DESC, id DESC',
    );
    return rows.map(NoteItem.fromMap).toList();
  }

  Future<NoteItem> insertNoteWithChunks({
    required NoteItem note,
    required List<({int chunkIndex, int? pageNumber, String content})> chunks,
  }) async {
    final db = await database;
    return db.transaction((txn) async {
      final noteId = await txn.insert('notes', note.toMap());
      final batch = txn.batch();
      for (final c in chunks) {
        batch.insert('note_chunks', {
          'note_id': noteId,
          'subject_id': note.subjectId,
          'chunk_index': c.chunkIndex,
          'page_number': c.pageNumber,
          'content': c.content,
        });
      }
      await batch.commit(noResult: true);
      return note.copyWith(id: noteId);
    });
  }

  Future<void> updateNoteWithChunks({
    required NoteItem note,
    required List<({int chunkIndex, int? pageNumber, String content})> chunks,
  }) async {
    if (note.id == null) return;
    final db = await database;
    await db.transaction((txn) async {
      await txn.update(
        'notes',
        {
          'title': note.title,
          'content': note.content,
          'updated_at': note.updatedAt,
        },
        where: 'id = ? AND subject_id = ?',
        whereArgs: [note.id, note.subjectId],
      );
      await txn.delete(
        'note_chunks',
        where: 'note_id = ? AND subject_id = ?',
        whereArgs: [note.id, note.subjectId],
      );
      final batch = txn.batch();
      for (final c in chunks) {
        batch.insert('note_chunks', {
          'note_id': note.id,
          'subject_id': note.subjectId,
          'chunk_index': c.chunkIndex,
          'page_number': c.pageNumber,
          'content': c.content,
        });
      }
      await batch.commit(noResult: true);
    });
  }

  Future<void> deleteNote(int noteId, int subjectId) async {
    final db = await database;
    await db.delete(
      'notes',
      where: 'id = ? AND subject_id = ?',
      whereArgs: [noteId, subjectId],
    );
  }

  /// Returns all note, PDF, and slide-context chunks strictly scoped to [subjectId].
  Future<List<NoteChunk>> getChunksForSubject(int subjectId) async {
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT
        c.id,
        c.note_id,
        c.subject_id,
        c.chunk_index,
        c.page_number,
        c.content,
        n.title AS note_title,
        n.source_type AS source_type
      FROM note_chunks c
      INNER JOIN notes n ON n.id = c.note_id
      WHERE c.subject_id = ?
      ORDER BY c.note_id ASC, c.chunk_index ASC;
    ''', [subjectId]);

    final chunks = rows.map(NoteChunk.fromMap).toList();

    // Bridge Phase 1 captured slide annotations/OCR into Phase 2 RAG retrieval.
    final slideRows = await db.query(
      'slides',
      where: 'subject_id = ?',
      whereArgs: [subjectId],
      orderBy: 'sort_order ASC, id ASC',
    );

    for (var i = 0; i < slideRows.length; i++) {
      final s = SlideItem.fromMap(slideRows[i]);
      final combined = [s.topicLabel, s.noteText, s.ocrText]
          .map((t) => t.trim())
          .where((t) => t.isNotEmpty)
          .join('. ');
      if (combined.isEmpty) continue;

      final slideChunks = RagEngine.chunkText(combined);
      final title = s.topicLabel.trim().isNotEmpty
          ? 'Slide ${i + 1}: ${s.topicLabel.trim()}'
          : 'Slide ${i + 1}';

      for (var j = 0; j < slideChunks.length; j++) {
        chunks.add(
          NoteChunk(
            id: -(s.id ?? (i + 1)) * 100 - j,
            noteId: -(s.id ?? (i + 1)),
            subjectId: subjectId,
            noteTitle: title,
            sourceType: NoteSourceType.slide,
            chunkIndex: j,
            pageNumber: i + 1,
            content: slideChunks[j],
          ),
        );
      }
    }

    return chunks;
  }

  Future<List<ChatMessage>> getChatHistory(int subjectId) async {
    final db = await database;
    final rows = await db.query(
      'chat_messages',
      where: 'subject_id = ?',
      whereArgs: [subjectId],
      orderBy: 'created_at ASC, id ASC',
    );
    return rows.map(ChatMessage.fromMap).toList();
  }

  Future<ChatMessage> insertChatMessage(ChatMessage message) async {
    final db = await database;
    final id = await db.insert('chat_messages', message.toMap());
    return ChatMessage(
      id: id,
      subjectId: message.subjectId,
      role: message.role,
      content: message.content,
      citations: message.citations,
      isNoAnswer: message.isNoAnswer,
      createdAt: message.createdAt,
    );
  }

  Future<void> clearChatHistory(int subjectId) async {
    final db = await database;
    await db.delete(
      'chat_messages',
      where: 'subject_id = ?',
      whereArgs: [subjectId],
    );
  }

  // ── Phase 2: OCR Status, FTS5 Search & Weekly Timetable ────────────────────

  Future<List<SlideItem>> getPendingOcrSlides() async {
    final db = await database;
    final rows = await db.query(
      'slides',
      where: 'ocr_status = ?',
      whereArgs: [OcrStatus.pending.code],
      orderBy: 'captured_at DESC',
    );
    return rows.map(SlideItem.fromMap).toList();
  }

  Future<void> updateSlideOcr({
    required int slideId,
    required String ocrText,
    required OcrStatus status,
  }) async {
    final db = await database;
    await db.update(
      'slides',
      {
        'ocr_text': ocrText,
        'ocr_status': status.code,
      },
      where: 'id = ?',
      whereArgs: [slideId],
    );
  }

  /// Safe FTS5 prefix search (with automatic indexed-LIKE fallback when the
  /// device's SQLite lacks FTS5) across `topic_label`, `ocr_text`, `note_text`.
  Future<List<SlideItem>> searchSlidesFts(
    String rawQuery, {
    int? subjectId,
  }) async {
    final tokens = extractSearchTokens(rawQuery).take(8).toList();
    if (tokens.isEmpty) return const [];

    final db = await database;
    if (_fts5Supported) {
      final ftsMatch = tokens.map((t) => '$t*').join(' ');
      final sql = subjectId == null
          ? '''
            SELECT s.*
            FROM slides s
            INNER JOIN fts_slides f ON f.slide_id = s.id
            WHERE fts_slides MATCH ?
            ORDER BY rank, s.sort_order ASC
            LIMIT 50;
            '''
          : '''
            SELECT s.*
            FROM slides s
            INNER JOIN fts_slides f ON f.slide_id = s.id
            WHERE fts_slides MATCH ? AND s.subject_id = ?
            ORDER BY rank, s.sort_order ASC
            LIMIT 50;
            ''';
      try {
        final rows = await db.rawQuery(
          sql,
          subjectId == null ? [ftsMatch] : [ftsMatch, subjectId],
        );
        return rows.map(SlideItem.fromMap).toList();
      } catch (_) {
        // Fall through cleanly to SQLite LIKE search if FTS5 query fails.
      }
    }

    return _searchSlidesLike(db, tokens, subjectId: subjectId);
  }

  Future<List<SlideItem>> _searchSlidesLike(
    Database db,
    List<String> tokens, {
    int? subjectId,
  }) async {
    final conditions = <String>[];
    final args = <Object?>[];

    if (subjectId != null) {
      conditions.add('subject_id = ?');
      args.add(subjectId);
    }

    for (final rawToken in tokens) {
      final lower = rawToken.toLowerCase();
      final pattern = '%$lower%';
      conditions.add(
        '(LOWER(topic_label) LIKE ? OR LOWER(ocr_text) LIKE ? OR LOWER(note_text) LIKE ?)',
      );
      args.addAll([pattern, pattern, pattern]);
    }

    final firstPattern = '%${tokens.first.toLowerCase()}%';
    final rows = await db.rawQuery(
      '''
      SELECT *
      FROM slides
      WHERE ${conditions.join(' AND ')}
      ORDER BY
        CASE WHEN LOWER(topic_label) LIKE ? THEN 0 ELSE 1 END,
        sort_order ASC,
        id ASC
      LIMIT 50;
      ''',
      [...args, firstPattern],
    );
    return rows.map(SlideItem.fromMap).toList();
  }

  Future<List<TimetableSlot>> getTimetableSlots() async {
    final db = await database;
    final rows = await db.query(
      'timetable',
      orderBy: 'day_of_week ASC, start_minutes ASC',
    );
    return rows.map(TimetableSlot.fromMap).toList();
  }

  Future<TimetableSlot> insertTimetableSlot(TimetableSlot slot) async {
    final db = await database;
    final id = await db.insert('timetable', slot.toInsertMap());
    return TimetableSlot(
      id: id,
      subjectId: slot.subjectId,
      dayOfWeek: slot.dayOfWeek,
      startMinutes: slot.startMinutes,
      endMinutes: slot.endMinutes,
    );
  }

  Future<void> deleteTimetableSlot(int slotId) async {
    final db = await database;
    await db.delete('timetable', where: 'id = ?', whereArgs: [slotId]);
  }

  // ── Phase 3: Atomic Local Vault Backup & Restore ──────────────────────────

  /// Exports all SQLite tables (excluding any external secrets or API keys,
  /// which live strictly in Android Keystore via flutter_secure_storage).
  Future<Map<String, dynamic>> exportFullBackupMap() async {
    final db = await database;
    final subjects = await db.query('subjects', orderBy: 'id ASC');
    final timetable = await db.query('timetable', orderBy: 'id ASC');
    final slides = await db.query('slides', orderBy: 'id ASC');
    final notes = await db.query('notes', orderBy: 'id ASC');
    final noteChunks = await db.query('note_chunks', orderBy: 'id ASC');
    final chatMessages = await db.query('chat_messages', orderBy: 'id ASC');

    return {
      'subjects': subjects,
      'timetable': timetable,
      'slides': slides,
      'notes': notes,
      'note_chunks': noteChunks,
      'chat_messages': chatMessages,
    };
  }

  /// Replaces local SQLite tables inside a single atomic transaction after
  /// schema/Zip-Slip/Zip-Bomb validation has already succeeded.
  Future<void> restoreFullBackupMap(
    Map<String, List<Map<String, dynamic>>> validated,
  ) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('chat_messages');
      await txn.delete('note_chunks');
      await txn.delete('notes');
      await txn.delete('slides');
      await txn.delete('timetable');
      await txn.delete('subjects');
      try {
        await txn.delete('sqlite_sequence');
      } catch (_) {
        // sqlite_sequence may not exist yet on a clean database.
      }

      for (final row in validated['subjects'] ?? const []) {
        await txn.insert('subjects', row);
      }
      for (final row in validated['timetable'] ?? const []) {
        await txn.insert('timetable', row);
      }
      for (final row in validated['slides'] ?? const []) {
        await txn.insert('slides', row);
      }
      for (final row in validated['notes'] ?? const []) {
        await txn.insert('notes', row);
      }
      for (final row in validated['note_chunks'] ?? const []) {
        await txn.insert('note_chunks', row);
      }
      for (final row in validated['chat_messages'] ?? const []) {
        await txn.insert('chat_messages', row);
      }
    });
  }

  /// Merges a validated backup into the current SQLite database without erasing
  /// existing subjects, slides, voice memos, or notes. Remaps IDs and vault
  /// asset paths cleanly, returning staged relative asset copy instructions.
  Future<
      ({
        int subjectsAdded,
        int slidesAdded,
        int notesAdded,
        List<({String srcRelPath, String destRelPath})> filesToCopy,
      })> mergeBackupMap(
    Map<String, List<Map<String, dynamic>>> validated, {
    Set<String> existingVaultRelPaths = const {},
  }) async {
    final db = await database;
    final usedRelPaths = Set<String>.from(existingVaultRelPaths);
    final filesToCopy = <({String srcRelPath, String destRelPath})>[];
    var subjectsAdded = 0;
    var slidesAdded = 0;
    var notesAdded = 0;

    String allocateAssetDestPath(int targetSubjectId, String kind, String srcRel) {
      if (srcRel.startsWith('blob:') ||
          srcRel.startsWith('data:') ||
          srcRel.startsWith('demo://')) {
        return srcRel;
      }
      final baseName = p.posix.basename(srcRel);
      var candidate = p.posix.join('subjects', 'sub_$targetSubjectId', kind, baseName);
      if (usedRelPaths.contains(candidate)) {
        final dot = baseName.lastIndexOf('.');
        final ext = dot > 0 ? baseName.substring(dot) : '';
        final prefix = kind == 'audio' ? 'memo' : 'slide';
        candidate = p.posix.join(
          'subjects',
          'sub_$targetSubjectId',
          kind,
          '${prefix}_${_uuid.v4()}$ext',
        );
      }
      usedRelPaths.add(candidate);
      filesToCopy.add((srcRelPath: srcRel, destRelPath: candidate));
      return candidate;
    }

    await db.transaction((txn) async {
      final existingSubjectRows = await txn.query('subjects');
      final existingSubjectBySignature = <String, int>{};
      for (final row in existingSubjectRows) {
        final id = row['id'] as int;
        final name = ((row['name'] as String?) ?? '').trim().toLowerCase();
        final createdAt = (row['created_at'] as int?) ?? 0;
        existingSubjectBySignature['$name|$createdAt'] = id;
      }

      final subjectIdMap = <int, int>{};
      final reusedSubjects = <int>{};

      for (final row in validated['subjects'] ?? const []) {
        final oldId = row['id'] as int;
        final name = ((row['name'] as String?) ?? '').trim().toLowerCase();
        final createdAt = (row['created_at'] as int?) ?? 0;
        final sig = '$name|$createdAt';
        final existingId = existingSubjectBySignature[sig];
        if (existingId != null) {
          subjectIdMap[oldId] = existingId;
          reusedSubjects.add(existingId);
        } else {
          final insertRow = Map<String, Object?>.from(row)..remove('id');
          final newId = await txn.insert('subjects', insertRow);
          subjectIdMap[oldId] = newId;
          subjectsAdded++;
        }
      }

      // Timetable slots
      final existingSlots = await txn.query('timetable');
      final existingSlotSigs = <String>{
        for (final s in existingSlots)
          '${s['subject_id']}|${s['day_of_week']}|${s['start_minutes']}|${s['end_minutes']}',
      };
      for (final row in validated['timetable'] ?? const []) {
        final newSid = subjectIdMap[row['subject_id'] as int];
        if (newSid == null) continue;
        final sig =
            '$newSid|${row['day_of_week']}|${row['start_minutes']}|${row['end_minutes']}';
        if (existingSlotSigs.contains(sig)) continue;
        existingSlotSigs.add(sig);
        final insertRow = Map<String, Object?>.from(row)
          ..remove('id')
          ..['subject_id'] = newSid;
        await txn.insert('timetable', insertRow);
      }

      // Slides
      final existingSlides = await txn.query('slides');
      final existingSlideSigs = <String>{
        for (final sl in existingSlides)
          '${sl['subject_id']}|${sl['captured_at']}|${(sl['topic_label'] as String? ?? '').trim()}',
      };
      final nextOrderBySubject = <int, int>{};
      for (final sl in existingSlides) {
        final sid = sl['subject_id'] as int;
        final order = (sl['sort_order'] as int?) ?? 0;
        final cur = nextOrderBySubject[sid] ?? -1;
        if (order > cur) nextOrderBySubject[sid] = order;
      }

      for (final row in validated['slides'] ?? const []) {
        final newSid = subjectIdMap[row['subject_id'] as int];
        if (newSid == null) continue;
        final topic = ((row['topic_label'] as String?) ?? '').trim();
        final capturedAt = (row['captured_at'] as int?) ?? 0;
        final sig = '$newSid|$capturedAt|$topic';
        if (reusedSubjects.contains(newSid) && existingSlideSigs.contains(sig)) {
          continue;
        }
        existingSlideSigs.add(sig);

        final srcImg = row['image_rel_path'] as String;
        final destImg = allocateAssetDestPath(newSid, 'slides', srcImg);
        final srcAudio = row['audio_rel_path'] as String?;
        final destAudio = (srcAudio != null && srcAudio.isNotEmpty)
            ? allocateAssetDestPath(newSid, 'audio', srcAudio)
            : null;

        final nextSort = (nextOrderBySubject[newSid] ?? -1) + 1;
        nextOrderBySubject[newSid] = nextSort;

        final insertRow = Map<String, Object?>.from(row)
          ..remove('id')
          ..['subject_id'] = newSid
          ..['image_rel_path'] = destImg
          ..['audio_rel_path'] = destAudio
          ..['sort_order'] = nextSort;
        await txn.insert('slides', insertRow);
        slidesAdded++;
      }

      // Notes + Chunks
      final existingNotes = await txn.query('notes');
      final existingNoteBySig = <String, int>{
        for (final n in existingNotes)
          '${n['subject_id']}|${(n['title'] as String? ?? '').trim()}|${n['created_at']}':
              n['id'] as int,
      };
      final noteIdMap = <int, int>{};
      final skippedNoteIds = <int>{};

      for (final row in validated['notes'] ?? const []) {
        final oldNoteId = row['id'] as int;
        final newSid = subjectIdMap[row['subject_id'] as int];
        if (newSid == null) continue;
        final title = ((row['title'] as String?) ?? '').trim();
        final createdAt = (row['created_at'] as int?) ?? 0;
        final sig = '$newSid|$title|$createdAt';
        if (reusedSubjects.contains(newSid) && existingNoteBySig.containsKey(sig)) {
          noteIdMap[oldNoteId] = existingNoteBySig[sig]!;
          skippedNoteIds.add(oldNoteId);
          continue;
        }
        final insertRow = Map<String, Object?>.from(row)
          ..remove('id')
          ..['subject_id'] = newSid;
        final newNoteId = await txn.insert('notes', insertRow);
        noteIdMap[oldNoteId] = newNoteId;
        existingNoteBySig[sig] = newNoteId;
        notesAdded++;
      }

      for (final row in validated['note_chunks'] ?? const []) {
        final oldNoteId = row['note_id'] as int;
        if (skippedNoteIds.contains(oldNoteId)) continue;
        final newNoteId = noteIdMap[oldNoteId];
        final newSid = subjectIdMap[row['subject_id'] as int];
        if (newNoteId == null || newSid == null) continue;
        final insertRow = Map<String, Object?>.from(row)
          ..remove('id')
          ..['note_id'] = newNoteId
          ..['subject_id'] = newSid;
        await txn.insert('note_chunks', insertRow);
      }

      // Chat messages
      final existingChats = await txn.query('chat_messages');
      final existingChatSigs = <String>{
        for (final c in existingChats)
          '${c['subject_id']}|${c['role']}|${c['created_at']}|${c['content']}',
      };
      for (final row in validated['chat_messages'] ?? const []) {
        final newSid = subjectIdMap[row['subject_id'] as int];
        if (newSid == null) continue;
        final sig =
            '$newSid|${row['role']}|${row['created_at']}|${row['content']}';
        if (reusedSubjects.contains(newSid) && existingChatSigs.contains(sig)) {
          continue;
        }
        existingChatSigs.add(sig);
        final insertRow = Map<String, Object?>.from(row)
          ..remove('id')
          ..['subject_id'] = newSid;
        await txn.insert('chat_messages', insertRow);
      }
    });

    return (
      subjectsAdded: subjectsAdded,
      slidesAdded: slidesAdded,
      notesAdded: notesAdded,
      filesToCopy: filesToCopy,
    );
  }
}
