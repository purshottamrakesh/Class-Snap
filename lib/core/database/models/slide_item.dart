import 'package:flutter/foundation.dart';

enum RevisionStatus {
  pending(0, 'Pending'),
  mastered(1, 'Mastered'),
  reviseAgain(2, 'Revise Again');

  const RevisionStatus(this.code, this.label);
  final int code;
  final String label;

  static RevisionStatus fromCode(int code) {
    return RevisionStatus.values.firstWhere(
      (e) => e.code == code,
      orElse: () => RevisionStatus.pending,
    );
  }
}

enum OcrStatus {
  pending(0),
  complete(1),
  failed(2);

  const OcrStatus(this.code);
  final int code;

  static OcrStatus fromCode(int code) {
    return OcrStatus.values.firstWhere(
      (e) => e.code == code,
      orElse: () => OcrStatus.pending,
    );
  }
}

@immutable
class SlideItem {
  const SlideItem({
    this.id,
    required this.subjectId,
    this.topicLabel = '',
    required this.imageRelPath,
    required this.sortOrder,
    this.ocrText = '',
    this.ocrStatus = OcrStatus.pending,
    this.revisionStatus = RevisionStatus.pending,
    this.noteText = '',
    this.audioRelPath,
    this.tags = '',
    this.sourceUrl = '',
    required this.capturedAt,
  });

  static const List<String> quickTags = [
    'Formula',
    'Exam',
    'Diagram',
    'Code',
    'Doubt',
  ];

  final int? id;
  final int subjectId;
  final String topicLabel;
  final String imageRelPath;
  final int sortOrder;
  final String ocrText;
  final OcrStatus ocrStatus;
  final RevisionStatus revisionStatus;
  final String noteText;
  final String? audioRelPath;
  final String tags;
  final String sourceUrl;
  final int capturedAt;

  bool get hasNote => noteText.trim().isNotEmpty;
  bool get hasAudio => audioRelPath != null && audioRelPath!.isNotEmpty;
  bool get hasSourceUrl => sourceUrl.trim().isNotEmpty;

  List<String> get tagList => tags
      .split(',')
      .map((t) => t.trim())
      .where((t) => t.isNotEmpty)
      .toList();

  /// Normalizes comma-separated tags (deduplicated, safe chars, max 160 chars).
  static String sanitizeTags(String raw) {
    final seen = <String>{};
    final out = <String>[];
    for (final part in raw.split(',')) {
      final cleaned = part
          .replaceAll(RegExp(r'[^a-zA-Z0-9 _-]'), '')
          .trim();
      if (cleaned.isEmpty) continue;
      final capped =
          cleaned.length > 24 ? cleaned.substring(0, 24).trim() : cleaned;
      final key = capped.toLowerCase();
      if (seen.add(key)) {
        out.add(capped);
      }
      if (out.length >= 8) break;
    }
    final joined = out.join(',');
    return joined.length <= 160 ? joined : joined.substring(0, 160);
  }

  /// Validates an optional lecture/YouTube source link.
  ///
  /// Returns `''` when empty, a normalized `https://` URL when valid, or `null`
  /// when the input uses a disallowed scheme or malformed host.
  static String? validateSourceUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.length > 500) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.scheme.toLowerCase() != 'https') return null;
    if (uri.host.trim().isEmpty || uri.userInfo.isNotEmpty) return null;
    return uri.toString();
  }

  /// Parses `mm:ss` or `hh:mm:ss` timestamp text into total seconds.
  static int? parseTimestampSeconds(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final parts = trimmed.split(':');
    if (parts.length == 2) {
      final m = int.tryParse(parts[0]);
      final s = int.tryParse(parts[1]);
      if (m == null || s == null || m < 0 || s < 0 || s >= 60) return null;
      return m * 60 + s;
    }
    if (parts.length == 3) {
      final h = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      final s = int.tryParse(parts[2]);
      if (h == null ||
          m == null ||
          s == null ||
          h < 0 ||
          m < 0 ||
          m >= 60 ||
          s < 0 ||
          s >= 60) {
        return null;
      }
      return h * 3600 + m * 60 + s;
    }
    final secs = int.tryParse(trimmed);
    return (secs != null && secs >= 0) ? secs : null;
  }

  /// Safely attaches a `t=<sec>s` query parameter onto valid HTTPS YouTube URLs
  /// (or `#t=<sec>s` for other HTTPS lecture URLs).
  static String? buildTimestampedUrl(String rawUrl, String timestampText) {
    final valid = validateSourceUrl(rawUrl);
    if (valid == null || valid.isEmpty) return valid;
    final secs = parseTimestampSeconds(timestampText);
    if (secs == null) return valid;
    final uri = Uri.parse(valid);
    final host = uri.host.toLowerCase();
    if (host.contains('youtube.com') || host == 'youtu.be') {
      final params = Map<String, String>.from(uri.queryParameters);
      params['t'] = '${secs}s';
      return uri.replace(queryParameters: params).toString();
    }
    return uri.replace(fragment: 't=${secs}s').toString();
  }

  SlideItem copyWith({
    int? id,
    int? subjectId,
    String? topicLabel,
    String? imageRelPath,
    int? sortOrder,
    String? ocrText,
    OcrStatus? ocrStatus,
    RevisionStatus? revisionStatus,
    String? noteText,
    String? audioRelPath,
    bool clearAudio = false,
    String? tags,
    String? sourceUrl,
    int? capturedAt,
  }) {
    return SlideItem(
      id: id ?? this.id,
      subjectId: subjectId ?? this.subjectId,
      topicLabel: topicLabel ?? this.topicLabel,
      imageRelPath: imageRelPath ?? this.imageRelPath,
      sortOrder: sortOrder ?? this.sortOrder,
      ocrText: ocrText ?? this.ocrText,
      ocrStatus: ocrStatus ?? this.ocrStatus,
      revisionStatus: revisionStatus ?? this.revisionStatus,
      noteText: noteText ?? this.noteText,
      audioRelPath: clearAudio ? null : (audioRelPath ?? this.audioRelPath),
      tags: tags ?? this.tags,
      sourceUrl: sourceUrl ?? this.sourceUrl,
      capturedAt: capturedAt ?? this.capturedAt,
    );
  }

  factory SlideItem.fromMap(Map<String, Object?> map) {
    return SlideItem(
      id: map['id'] as int,
      subjectId: map['subject_id'] as int,
      topicLabel: (map['topic_label'] as String?) ?? '',
      imageRelPath: map['image_rel_path'] as String,
      sortOrder: map['sort_order'] as int,
      ocrText: (map['ocr_text'] as String?) ?? '',
      ocrStatus: OcrStatus.fromCode((map['ocr_status'] as int?) ?? 0),
      revisionStatus:
          RevisionStatus.fromCode((map['revision_status'] as int?) ?? 0),
      noteText: (map['note_text'] as String?) ?? '',
      audioRelPath: map['audio_rel_path'] as String?,
      tags: (map['tags'] as String?) ?? '',
      sourceUrl: (map['source_url'] as String?) ?? '',
      capturedAt: map['captured_at'] as int,
    );
  }

  Map<String, Object?> toInsertMap() {
    return {
      'subject_id': subjectId,
      'topic_label': topicLabel,
      'image_rel_path': imageRelPath,
      'sort_order': sortOrder,
      'ocr_text': ocrText,
      'ocr_status': ocrStatus.code,
      'revision_status': revisionStatus.code,
      'note_text': noteText,
      'audio_rel_path': audioRelPath,
      'tags': tags,
      'source_url': sourceUrl,
      'captured_at': capturedAt,
    };
  }

  Map<String, Object?> toMap() {
    return {
      if (id != null) 'id': id,
      ...toInsertMap(),
    };
  }
}
