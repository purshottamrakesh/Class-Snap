import 'dart:io';
import 'dart:ui';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

import '../../../core/database/models/note_item.dart';
import '../../../core/database/models/slide_item.dart';
import '../../../core/database/models/subject.dart';
import '../../../core/permissions/permission_service.dart';
import '../../../core/storage/local_file_service.dart';

/// Generates structured offline `.pdf` study packets from a subject's
/// ordered slides, personal notes, extracted OCR text, and attached RAG notes.
///
/// Works 100% locally via Syncfusion PDF on Android and Flutter Web preview.
class PdfExportService {
  PdfExportService._();

  static const int _maxSlidesPerExport = 250;

  /// Sanitizes user-supplied subject titles into safe cross-platform filenames
  /// free of path separators, traversal sequences, or reserved characters.
  static String sanitizeFileName(
    String raw, {
    required String extension,
  }) {
    final ext = extension.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '').toLowerCase();
    var cleaned = raw
        .replaceAll(RegExp(r'[\x00-\x1F\x7F<>:"/\\|?*]'), ' ')
        .replaceAll(RegExp(r'\.{2,}'), ' ')
        .replaceAll(RegExp(r'\s+'), '_')
        .replaceAll(RegExp(r'^[._]+|[._]+$'), '');
    if (cleaned.isEmpty) {
      cleaned = 'class_snap_export';
    }
    if (cleaned.length > 56) {
      cleaned = cleaned.substring(0, 56);
    }
    return ext.isEmpty ? cleaned : '$cleaned.$ext';
  }

  /// Normalizes UTF-16 text into WinAnsi-safe characters so [PdfStandardFont]
  /// renders punctuation, Greek letters, and common math symbols cleanly
  /// without throwing or blanking formulas on OCR glyphs.
  static String pdfSafeText(String raw) {
    if (raw.isEmpty) return '';
    final replaced = raw
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll('\u2022', '* ')
        .replaceAll('\u2014', '--')
        .replaceAll('\u2013', '-')
        .replaceAll('\u2018', "'")
        .replaceAll('\u2019', "'")
        .replaceAll('\u201C', '"')
        .replaceAll('\u201D', '"')
        .replaceAll('\u2026', '...')
        // Arrows & logic
        .replaceAll('\u2192', '->')
        .replaceAll('\u2190', '<-')
        .replaceAll('\u2194', '<->')
        .replaceAll('\u21D2', '=>')
        .replaceAll('\u21D4', '<=>')
        .replaceAll('\u2200', 'forall ')
        .replaceAll('\u2203', 'exists ')
        .replaceAll('\u2208', ' in ')
        .replaceAll('\u2209', ' notin ')
        .replaceAll('\u2282', ' subset ')
        .replaceAll('\u2286', ' subseteq ')
        .replaceAll('\u222A', ' U ')
        .replaceAll('\u2229', ' intersect ')
        // Math operators
        .replaceAll('\u2264', '<=')
        .replaceAll('\u2265', '>=')
        .replaceAll('\u2260', '!=')
        .replaceAll('\u2248', '~=')
        .replaceAll('\u2261', '===')
        .replaceAll('\u00B1', '+/-')
        .replaceAll('\u00D7', 'x')
        .replaceAll('\u00F7', '/')
        .replaceAll('\u221E', 'inf')
        .replaceAll('\u221A', 'sqrt')
        .replaceAll('\u2211', 'sum')
        .replaceAll('\u222B', 'int')
        .replaceAll('\u2202', 'd')
        .replaceAll('\u00B0', ' deg')
        .replaceAll('\u00B2', '^2')
        .replaceAll('\u00B3', '^3')
        .replaceAll('\u207F', '^n')
        // Greek symbols commonly appearing in lecture slides
        .replaceAll('\u03B1', 'alpha')
        .replaceAll('\u03B2', 'beta')
        .replaceAll('\u03B3', 'gamma')
        .replaceAll('\u03B4', 'delta')
        .replaceAll('\u0394', 'Delta')
        .replaceAll('\u03B5', 'epsilon')
        .replaceAll('\u03B8', 'theta')
        .replaceAll('\u0398', 'Theta')
        .replaceAll('\u03BB', 'lambda')
        .replaceAll('\u03BC', 'mu')
        .replaceAll('\u03C0', 'pi')
        .replaceAll('\u03C1', 'rho')
        .replaceAll('\u03C3', 'sigma')
        .replaceAll('\u03A3', 'Sigma')
        .replaceAll('\u03C4', 'tau')
        .replaceAll('\u03C6', 'phi')
        .replaceAll('\u03C9', 'omega')
        .replaceAll('\u03A9', 'Omega');

    final buf = StringBuffer();
    for (final code in replaced.runes) {
      if (code == 0x09 || code == 0x0A || (code >= 0x20 && code <= 0x7E)) {
        buf.writeCharCode(code);
      } else if (code >= 0xA0 && code <= 0xFF) {
        buf.writeCharCode(code);
      } else if (code > 0xFF) {
        buf.write(' ');
      }
    }
    return buf.toString().trim();
  }

  /// Builds a multi-page `.pdf` document for [subject] containing:
  /// 1. Cover & mastery overview + attached text/PDF notes
  /// 2. Each ordered slide with embedded image (when available locally),
  ///    typed study note, and ML Kit OCR text.
  static Future<Uint8List> buildSubjectPdfBytes({
    required Subject subject,
    required List<SlideItem> slides,
    List<NoteItem> notes = const [],
    Future<Uint8List?> Function(SlideItem slide)? imageLoader,
    DateTime? generatedAt,
  }) async {
    final now = generatedAt ?? DateTime.now();
    final boundedSlides = slides.length > _maxSlidesPerExport
        ? slides.sublist(0, _maxSlidesPerExport)
        : slides;

    final document = PdfDocument();
    document.pageSettings.margins.all = 36;
    document.documentInformation.title = pdfSafeText('${subject.name} Notes');
    document.documentInformation.creator = 'Class Snap Offline Vault';
    document.documentInformation.subject = pdfSafeText(subject.name);

    final titleFont =
        PdfStandardFont(PdfFontFamily.helvetica, 22, style: PdfFontStyle.bold);
    final h2Font =
        PdfStandardFont(PdfFontFamily.helvetica, 14, style: PdfFontStyle.bold);
    final labelFont =
        PdfStandardFont(PdfFontFamily.helvetica, 10, style: PdfFontStyle.bold);
    final bodyFont = PdfStandardFont(PdfFontFamily.helvetica, 10.5);
    final mutedFont = PdfStandardFont(PdfFontFamily.helvetica, 9);

    final inkBrush = PdfSolidBrush(PdfColor(20, 24, 38));
    final mutedBrush = PdfSolidBrush(PdfColor(100, 110, 130));
    final accentBrush = PdfSolidBrush(PdfColor(79, 70, 229));
    final lightFillBrush = PdfSolidBrush(PdfColor(244, 246, 251));
    final borderPen = PdfPen(PdfColor(214, 220, 232), width: 0.8);

    try {
      // ── Cover & Summary Page ──────────────────────────────────────────────
      var currentPage = document.pages.add();
      var pageSize = currentPage.getClientSize();
      var y = 0.0;

      // Top accent banner
      currentPage.graphics.drawRectangle(
        brush: PdfSolidBrush(PdfColor(24, 28, 44)),
        bounds: Rect.fromLTWH(0, y, pageSize.width, 76),
      );
      currentPage.graphics.drawString(
        'CLASS SNAP  |  OFFLINE STUDY PACKET',
        labelFont,
        brush: PdfSolidBrush(PdfColor(165, 180, 252)),
        bounds: Rect.fromLTWH(16, y + 12, pageSize.width - 32, 16),
      );
      currentPage.graphics.drawString(
        pdfSafeText(subject.name),
        titleFont,
        brush: PdfBrushes.white,
        bounds: Rect.fromLTWH(16, y + 32, pageSize.width - 32, 32),
      );
      y += 90;

      final masteredCount = boundedSlides
          .where((s) => s.revisionStatus == RevisionStatus.mastered)
          .length;
      final reviewCount = boundedSlides
          .where((s) => s.revisionStatus == RevisionStatus.reviseAgain)
          .length;
      final dateStr =
          '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

      currentPage.graphics.drawRectangle(
        brush: lightFillBrush,
        pen: borderPen,
        bounds: Rect.fromLTWH(0, y, pageSize.width, 46),
      );
      currentPage.graphics.drawString(
        'Slides: ${boundedSlides.length}   |   Mastered: $masteredCount   |   Needs Review: $reviewCount   |   Notes/PDFs: ${notes.length}   |   Exported: $dateStr',
        mutedFont,
        brush: inkBrush,
        bounds: Rect.fromLTWH(12, y + 16, pageSize.width - 24, 20),
      );
      y += 62;

      if (boundedSlides.isEmpty && notes.isEmpty) {
        currentPage.graphics.drawString(
          'No slides or study notes recorded for this subject yet.',
          bodyFont,
          brush: mutedBrush,
          bounds: Rect.fromLTWH(0, y, pageSize.width, 24),
        );
      }

      // Slide Index Summary
      if (boundedSlides.isNotEmpty) {
        currentPage.graphics.drawString(
          'SLIDE INDEX',
          labelFont,
          brush: accentBrush,
          bounds: Rect.fromLTWH(0, y, pageSize.width, 16),
        );
        y += 18;

        final indexBuffer = StringBuffer();
        for (var i = 0; i < boundedSlides.length; i++) {
          final s = boundedSlides[i];
          final topic = s.topicLabel.trim().isEmpty
              ? 'Slide ${i + 1}'
              : pdfSafeText(s.topicLabel.trim());
          indexBuffer.writeln('${i + 1}. $topic  [${s.revisionStatus.label}]');
        }
        final layoutResult = PdfTextElement(
          text: indexBuffer.toString().trim(),
          font: bodyFont,
          brush: inkBrush,
        ).draw(
          page: currentPage,
          bounds: Rect.fromLTWH(0, y, pageSize.width, pageSize.height - y),
          format: PdfLayoutFormat(layoutType: PdfLayoutType.paginate),
        );
        if (layoutResult != null) {
          currentPage = layoutResult.page;
          pageSize = currentPage.getClientSize();
          y = layoutResult.bounds.bottom + 18;
        }
      }

      // Attached Notes & Imported PDFs Section
      if (notes.isNotEmpty) {
        if (y > pageSize.height - 100) {
          currentPage = document.pages.add();
          pageSize = currentPage.getClientSize();
          y = 0;
        }
        currentPage.graphics.drawString(
          'ATTACHED STUDY NOTES & DOCUMENTS',
          labelFont,
          brush: accentBrush,
          bounds: Rect.fromLTWH(0, y, pageSize.width, 16),
        );
        y += 20;

        for (final note in notes) {
          if (y > pageSize.height - 80) {
            currentPage = document.pages.add();
            pageSize = currentPage.getClientSize();
            y = 0;
          }
          final noteHeader =
              '${pdfSafeText(note.title)} (${note.sourceType.label})';
          final noteBody = note.content.trim().isEmpty
              ? '(No text content)'
              : pdfSafeText(note.content);

          final titleLayout = PdfTextElement(
            text: noteHeader,
            font: h2Font,
            brush: inkBrush,
          ).draw(
            page: currentPage,
            bounds: Rect.fromLTWH(0, y, pageSize.width, pageSize.height - y),
            format: PdfLayoutFormat(layoutType: PdfLayoutType.paginate),
          );
          if (titleLayout != null) {
            currentPage = titleLayout.page;
            pageSize = currentPage.getClientSize();
            y = titleLayout.bounds.bottom + 6;
          }

          final bodyLayout = PdfTextElement(
            text: noteBody,
            font: bodyFont,
            brush: inkBrush,
          ).draw(
            page: currentPage,
            bounds: Rect.fromLTWH(0, y, pageSize.width, pageSize.height - y),
            format: PdfLayoutFormat(layoutType: PdfLayoutType.paginate),
          );
          if (bodyLayout != null) {
            currentPage = bodyLayout.page;
            pageSize = currentPage.getClientSize();
            y = bodyLayout.bounds.bottom + 16;
          }
        }
      }

      // ── Individual Slide Pages ────────────────────────────────────────────
      final resolver = imageLoader ?? _defaultLoadSlideImageBytes;
      for (var i = 0; i < boundedSlides.length; i++) {
        final slide = boundedSlides[i];
        var slidePage = document.pages.add();
        var sSize = slidePage.getClientSize();
        var sy = 0.0;

        final topic = slide.topicLabel.trim().isEmpty
            ? 'Untitled Slide'
            : pdfSafeText(slide.topicLabel.trim());

        slidePage.graphics.drawRectangle(
          brush: lightFillBrush,
          pen: borderPen,
          bounds: Rect.fromLTWH(0, sy, sSize.width, 40),
        );
        slidePage.graphics.drawString(
          'Slide ${i + 1} of ${boundedSlides.length}  |  $topic',
          h2Font,
          brush: inkBrush,
          bounds: Rect.fromLTWH(10, sy + 10, sSize.width - 130, 20),
        );
        slidePage.graphics.drawString(
          slide.revisionStatus.label,
          labelFont,
          brush: accentBrush,
          bounds: Rect.fromLTWH(sSize.width - 115, sy + 13, 105, 16),
          format: PdfStringFormat(alignment: PdfTextAlignment.right),
        );
        sy += 52;

        // Embedded slide image (if available locally and decodable)
        Uint8List? imageBytes;
        try {
          imageBytes = await resolver(slide);
        } catch (_) {
          imageBytes = null;
        }

        var drewImage = false;
        if (imageBytes != null && imageBytes.isNotEmpty) {
          try {
            final bitmap = PdfBitmap(imageBytes);
            final maxImgW = sSize.width;
            const maxImgH = 260.0;
            final aspect = bitmap.height > 0 ? bitmap.width / bitmap.height : 1.5;
            var drawW = maxImgW;
            var drawH = drawW / aspect;
            if (drawH > maxImgH) {
              drawH = maxImgH;
              drawW = drawH * aspect;
            }
            final dx = (sSize.width - drawW) / 2;
            slidePage.graphics.drawRectangle(
              pen: borderPen,
              bounds: Rect.fromLTWH(dx - 1, sy - 1, drawW + 2, drawH + 2),
            );
            slidePage.graphics.drawImage(
              bitmap,
              Rect.fromLTWH(dx, sy, drawW, drawH),
            );
            sy += drawH + 16;
            drewImage = true;
          } catch (_) {
            drewImage = false;
          }
        }

        if (!drewImage) {
          slidePage.graphics.drawRectangle(
            brush: lightFillBrush,
            pen: borderPen,
            bounds: Rect.fromLTWH(0, sy, sSize.width, 54),
          );
          final placeholder = slide.imageRelPath.startsWith('blob:')
              ? '[Browser session image: ${pdfSafeText(slide.topicLabel)}]'
              : '[Slide preview unavailable offline]';
          slidePage.graphics.drawString(
            placeholder,
            mutedFont,
            brush: mutedBrush,
            bounds: Rect.fromLTWH(12, sy + 19, sSize.width - 24, 18),
          );
          sy += 68;
        }

        final noteText = pdfSafeText(slide.noteText);
        if (noteText.isNotEmpty) {
          slidePage.graphics.drawString(
            'STUDY NOTE',
            labelFont,
            brush: accentBrush,
            bounds: Rect.fromLTWH(0, sy, sSize.width, 14),
          );
          sy += 16;
          final noteRes = PdfTextElement(
            text: noteText,
            font: bodyFont,
            brush: inkBrush,
          ).draw(
            page: slidePage,
            bounds: Rect.fromLTWH(0, sy, sSize.width, sSize.height - sy),
            format: PdfLayoutFormat(layoutType: PdfLayoutType.paginate),
          );
          if (noteRes != null) {
            slidePage = noteRes.page;
            sSize = slidePage.getClientSize();
            sy = noteRes.bounds.bottom + 14;
          }
        }

        final ocrText = pdfSafeText(slide.ocrText);
        if (ocrText.isNotEmpty) {
          if (sy > sSize.height - 60) {
            slidePage = document.pages.add();
            sSize = slidePage.getClientSize();
            sy = 0;
          }
          slidePage.graphics.drawString(
            'EXTRACTED SLIDE TEXT (OCR)',
            labelFont,
            brush: mutedBrush,
            bounds: Rect.fromLTWH(0, sy, sSize.width, 14),
          );
          sy += 16;
          PdfTextElement(
            text: ocrText,
            font: bodyFont,
            brush: inkBrush,
          ).draw(
            page: slidePage,
            bounds: Rect.fromLTWH(0, sy, sSize.width, sSize.height - sy),
            format: PdfLayoutFormat(layoutType: PdfLayoutType.paginate),
          );
        }
      }

      final bytes = await document.save();
      return Uint8List.fromList(bytes);
    } finally {
      document.dispose();
    }
  }

  static Future<Uint8List?> _defaultLoadSlideImageBytes(SlideItem slide) async {
    if (slide.imageRelPath.startsWith('data:image/')) {
      try {
        return Uri.tryParse(slide.imageRelPath)?.data?.contentAsBytes();
      } catch (_) {
        return null;
      }
    }
    if (kIsWeb ||
        slide.imageRelPath.startsWith('blob:') ||
        slide.imageRelPath.startsWith('demo://')) {
      return null;
    }
    try {
      final File file =
          await LocalFileService.instance.resolveRelativeFile(slide.imageRelPath);
      if (!await file.exists()) return null;
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  /// Opens a platform save dialog / browser download for generated export bytes.
  static Future<Uri?> saveExportBytes({
    required Uint8List bytes,
    required String fileName,
    required String mimeType,
    String? dialogTitle,
  }) async {
    await PermissionService.instance.ensureStoragePermission();
    return FilePicker.saveFile(
      fileName: fileName,
      bytes: bytes,
      mimeType: mimeType,
      dialogTitle: dialogTitle,
    );
  }
}
