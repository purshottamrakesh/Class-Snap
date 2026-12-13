import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import '../../../core/database/db_helper.dart';
import '../../../core/database/models/slide_item.dart';
import '../../../core/storage/local_file_service.dart';
import '../../assistant/services/pdf_parser_service.dart';

/// Sequential background queue running 100% on-device Google ML Kit OCR over
/// captured lecture slides and updating SQLite `slides.ocr_text` + `fts_slides`.
class OcrQueueService {
  OcrQueueService._();
  static final OcrQueueService instance = OcrQueueService._();

  final Queue<SlideItem> _queue = Queue<SlideItem>();
  bool _processing = false;

  bool get isSupportedPlatform =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  void enqueueSlide(SlideItem slide, {VoidCallback? onIndexed}) {
    if (!isSupportedPlatform || slide.id == null) return;
    _queue.add(slide);
    if (!_processing) {
      unawaited(_drainQueue(onIndexed: onIndexed));
    }
  }

  /// Processes a single slide immediately (e.g. user-triggered "Re-run OCR"
  /// after rotating/cropping an angled board photo).
  Future<({String ocrText, OcrStatus status})> processSlideNow(
    SlideItem slide,
  ) async {
    if (!isSupportedPlatform || slide.id == null) {
      return (ocrText: slide.ocrText, status: slide.ocrStatus);
    }

    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final file = await LocalFileService.instance
          .resolveRelativeFile(slide.imageRelPath);
      if (!await file.exists()) {
        await DbHelper.instance.updateSlideOcr(
          slideId: slide.id!,
          ocrText: '',
          status: OcrStatus.failed,
        );
        return (ocrText: '', status: OcrStatus.failed);
      }

      final inputImage = InputImage.fromFilePath(file.path);
      final recognized = await recognizer.processImage(inputImage);
      final cleanText =
          PdfParserService.sanitizeExtractedText(recognized.text);
      await DbHelper.instance.updateSlideOcr(
        slideId: slide.id!,
        ocrText: cleanText,
        status: OcrStatus.complete,
      );
      return (ocrText: cleanText, status: OcrStatus.complete);
    } catch (_) {
      await DbHelper.instance.updateSlideOcr(
        slideId: slide.id!,
        ocrText: '',
        status: OcrStatus.failed,
      );
      return (ocrText: '', status: OcrStatus.failed);
    } finally {
      await recognizer.close();
    }
  }

  /// Processes any slides left with `OcrStatus.pending` from prior sessions.
  Future<void> resumePending({VoidCallback? onIndexed}) async {
    if (!isSupportedPlatform || _processing) return;
    final pending = await DbHelper.instance.getPendingOcrSlides();
    for (final s in pending) {
      if (!_queue.any((q) => q.id == s.id)) {
        _queue.add(s);
      }
    }
    if (_queue.isNotEmpty && !_processing) {
      await _drainQueue(onIndexed: onIndexed);
    }
  }

  Future<void> _drainQueue({VoidCallback? onIndexed}) async {
    if (_processing || !isSupportedPlatform) return;
    _processing = true;
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);

    try {
      while (_queue.isNotEmpty) {
        final slide = _queue.removeFirst();
        if (slide.id == null) continue;

        try {
          final file = await LocalFileService.instance
              .resolveRelativeFile(slide.imageRelPath);
          if (!await file.exists()) {
            await DbHelper.instance.updateSlideOcr(
              slideId: slide.id!,
              ocrText: '',
              status: OcrStatus.failed,
            );
            continue;
          }

          final inputImage = InputImage.fromFilePath(file.path);
          final recognized = await recognizer.processImage(inputImage);
          final cleanText =
              PdfParserService.sanitizeExtractedText(recognized.text);

          await DbHelper.instance.updateSlideOcr(
            slideId: slide.id!,
            ocrText: cleanText,
            status: OcrStatus.complete,
          );
          onIndexed?.call();
        } catch (_) {
          await DbHelper.instance.updateSlideOcr(
            slideId: slide.id!,
            ocrText: '',
            status: OcrStatus.failed,
          );
        }
      }
    } finally {
      await recognizer.close();
      _processing = false;
    }
  }
}
