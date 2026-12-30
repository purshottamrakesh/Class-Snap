import 'dart:async';
import 'dart:io';
import 'package:camera/camera.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:record/record.dart';
import '../../core/database/models/slide_item.dart';
import '../../core/database/models/subject.dart';
import '../../core/media/voice_audio_service.dart';
import '../../core/permissions/permission_service.dart';
import '../../core/security/safe_error_formatter.dart';
import '../../core/storage/local_file_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/animated_sliding_segment.dart';
import '../../core/widgets/vault_slide_image.dart';
import '../dashboard/providers/subjects_provider.dart';
import '../dashboard/widgets/subject_picker_sheet.dart';
import '../folder_detail/providers/slides_provider.dart';
import '../slide_viewer/widgets/slide_image_editor_sheet.dart';
import '../timetable/providers/timetable_provider.dart';

/// Screen 2: Minimalist Photo-Only Direct-Capture Camera Overlay.
///
/// Strictly captures still lecture slide photos (no video recording) directly
/// into `app_vault/subjects/sub_{id}/slides/` and lets students attach a
/// 5-minute max study voice note immediately after snapping.
class CameraScreen extends ConsumerStatefulWidget {
  const CameraScreen({super.key, this.lockedSubjectId});

  /// Non-null when launched directly inside a Subject Folder (`FolderDetailScreen`).
  /// When `null` (launched from Home screen), users choose which subject folder
  /// to store each captured photo into right after snapping.
  final int? lockedSubjectId;

  /// Maximum optical/digital zoom exposed for crisp lecture slide photos.
  static const double maxSupportedZoomCap = 8.0;

  /// Computes clean zoom preset stops (`1x` up to hardware max `3x–8x`).
  @visibleForTesting
  static List<double> buildZoomStops(double minZoom, double maxZoom) {
    final safeMin = minZoom.isFinite ? minZoom.clamp(0.5, 1.0) : 1.0;
    final cappedMax =
        maxZoom.isFinite ? maxZoom.clamp(safeMin, maxSupportedZoomCap) : safeMin;
    if (cappedMax <= safeMin + 0.05) return const [];

    final stops = <double>[];
    if (safeMin < 0.85) {
      stops.add(double.parse(safeMin.toStringAsFixed(1)));
    }
    if (safeMin <= 1.05 && cappedMax >= 0.95) {
      stops.add(1.0);
    }
    for (final step in const [2.0, 3.0, 5.0, 8.0]) {
      if (cappedMax >= step - 0.05) {
        stops.add(step);
      }
    }
    if (stops.isNotEmpty &&
        (cappedMax - stops.last).abs() >= 0.4 &&
        cappedMax > 1.2) {
      stops.add(double.parse(cappedMax.toStringAsFixed(1)));
    }
    if (stops.length < 2 && cappedMax > safeMin + 0.05) {
      return [
        double.parse(safeMin.toStringAsFixed(1)),
        double.parse(cappedMax.toStringAsFixed(1)),
      ];
    }
    return stops;
  }

  static String formatZoomLabel(double zoom) {
    final rounded = zoom.roundToDouble();
    if ((zoom - rounded).abs() < 0.06) {
      return '${rounded.toInt()}×';
    }
    return '${zoom.toStringAsFixed(1)}×';
  }

  @override
  ConsumerState<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends ConsumerState<CameraScreen>
    with WidgetsBindingObserver {
  static const Duration _maxVoiceDuration = Duration(minutes: 5);
  static const int _burstShotsPerTap = 3;
  static const Duration _burstInterval = Duration(milliseconds: 420);

  CameraController? _controller;
  List<CameraDescription> _cameras = const [];
  int _selectedCameraIndex = 0;
  int? _sessionSubjectId;
  final AudioRecorder _recorder = AudioRecorder();

  bool _initializing = true;
  bool _permissionDenied = false;
  String? _cameraError;
  bool _flashOn = false;
  bool _framingGrid = false;
  bool _burstMode = false;
  bool _capturing = false;
  int _burstProgress = 0;
  int _sessionSnapCount = 0;
  double _minZoom = 1.0;
  double _maxZoom = 1.0;
  double _currentZoom = 1.0;
  double _basePinchZoom = 1.0;
  bool _showZoomSlider = false;
  bool _zoomApplying = false;
  double? _queuedZoom;
  File? _lastSnappedFile;
  String? _lastSnappedWebUrl;
  SlideItem? _lastSnappedSlide;

  bool _isRecordingVoice = false;
  Duration _voiceElapsed = Duration.zero;
  Timer? _voiceTimer;
  String? _pendingAudioRelPath;

  @override
  void initState() {
    super.initState();
    _sessionSubjectId = widget.lockedSubjectId;
    WidgetsBinding.instance.addObserver(this);
    _initCamera();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = _controller;
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      if (controller != null && controller.value.isInitialized) {
        _controller = null;
        unawaited(controller.dispose());
      }
    } else if (state == AppLifecycleState.resumed &&
        _controller == null &&
        !_initializing) {
      unawaited(_initCamera());
    }
  }

  Future<void> _initCamera({int? cameraIndexOverride}) async {
    setState(() {
      _initializing = true;
      _permissionDenied = false;
      _cameraError = null;
    });

    try {
      final hasCameraPerm =
          await PermissionService.instance.ensureCameraPermission();
      if (!hasCameraPerm) {
        if (!mounted) return;
        setState(() {
          _initializing = false;
          _permissionDenied = true;
          _cameraError =
              'Camera access is needed to snap lecture slides.\nGrant permission or import a photo below.';
        });
        return;
      }

      // On web, availableCameras triggers browser permission; timeout protects
      // against hangs (e.g. browser trying to connect to a paired phone).
      final cameras = await availableCameras().timeout(
        const Duration(seconds: 12),
        onTimeout: () => <CameraDescription>[],
      );

      if (cameras.isEmpty) {
        if (!mounted) return;
        setState(() {
          _initializing = false;
          _cameras = const [];
          _cameraError = kIsWeb
              ? 'Camera timed out or none found.\nTry selecting your laptop webcam or tap Import Photo.'
              : 'No photo camera detected on this device.';
        });
        return;
      }

      _cameras = cameras;
      var targetIdx = cameraIndexOverride ?? _selectedCameraIndex;
      if (cameraIndexOverride == null) {
        final desiredDir =
            kIsWeb ? CameraLensDirection.front : CameraLensDirection.back;
        final foundIdx = cameras.indexWhere((c) => c.lensDirection == desiredDir);
        targetIdx = foundIdx >= 0 ? foundIdx : 0;
      }
      _selectedCameraIndex = targetIdx.clamp(0, cameras.length - 1);
      final preferred = cameras[_selectedCameraIndex];

      final controller = CameraController(
        preferred,
        ResolutionPreset.high,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.jpeg,
      );

      // Timeout protects against camera init hanging (browser->phone pairing)
      await controller.initialize().timeout(
        const Duration(seconds: 15),
      );

      var minZoom = 1.0;
      var maxZoom = 1.0;
      try {
        final rawMin = await controller.getMinZoomLevel();
        final rawMax = await controller.getMaxZoomLevel();
        minZoom = rawMin.isFinite ? rawMin.clamp(0.5, 1.0) : 1.0;
        maxZoom = rawMax.isFinite
            ? rawMax.clamp(minZoom, CameraScreen.maxSupportedZoomCap)
            : 1.0;
      } catch (_) {
        minZoom = 1.0;
        maxZoom = 1.0;
      }

      if (!mounted) {
        await controller.dispose();
        return;
      }

      setState(() {
        _controller = controller;
        _initializing = false;
        _flashOn = false;
        _minZoom = minZoom;
        _maxZoom = maxZoom;
        _currentZoom = 1.0.clamp(minZoom, maxZoom);
        _showZoomSlider = false;
        _queuedZoom = null;
      });
    } on TimeoutException {
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _cameraError =
            'Camera connection timed out.\nTap Retry Camera or Import Photo below.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _cameraError = SafeErrorFormatter.format(
          e,
          fallback: 'Photo camera unavailable or permission denied.',
        );
      });
    }
  }

  Future<void> _switchCamera() async {
    if (_cameras.length < 2 || _initializing) return;
    HapticFeedback.selectionClick();
    final old = _controller;
    _controller = null;
    _queuedZoom = null;
    _minZoom = 1.0;
    _maxZoom = 1.0;
    _currentZoom = 1.0;
    _showZoomSlider = false;
    await old?.dispose();
    final nextIdx = (_selectedCameraIndex + 1) % _cameras.length;
    await _initCamera(cameraIndexOverride: nextIdx);
  }

  void _setZoomLevel(double target) {
    final controller = _controller;
    if (controller == null ||
        !controller.value.isInitialized ||
        _maxZoom <= _minZoom + 0.05) {
      return;
    }
    final clamped = target.clamp(_minZoom, _maxZoom).toDouble();
    if ((clamped - _currentZoom).abs() > 0.005) {
      setState(() => _currentZoom = clamped);
    }
    _queuedZoom = clamped;
    if (!_zoomApplying) {
      unawaited(_drainZoomQueue());
    }
  }

  Future<void> _drainZoomQueue() async {
    _zoomApplying = true;
    try {
      while (_queuedZoom != null) {
        final next = _queuedZoom!;
        _queuedZoom = null;
        final controller = _controller;
        if (controller == null || !controller.value.isInitialized) break;
        try {
          await controller.setZoomLevel(next);
        } catch (_) {
          // Ignore transient zoom adjustment errors during camera switches
        }
      }
    } finally {
      _zoomApplying = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _voiceTimer?.cancel();
    _recorder.dispose();
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _toggleFlash() async {
    if (_controller == null) return;
    HapticFeedback.selectionClick();
    final next = !_flashOn;
    await _controller!.setFlashMode(next ? FlashMode.torch : FlashMode.off);
    setState(() => _flashOn = next);
  }

  Future<void> _captureSlide() async {
    if (_capturing) return;

    if (_controller == null || !_controller!.value.isInitialized) {
      await _importPhotoFromFiles();
      return;
    }

    final shots = _burstMode ? _burstShotsPerTap : 1;
    setState(() {
      _capturing = true;
      _burstProgress = _burstMode ? 1 : 0;
    });

    final frames = <XFile>[];
    try {
      for (var i = 0; i < shots; i++) {
        if (!mounted) break;
        if (_burstMode) {
          setState(() => _burstProgress = i + 1);
        }
        HapticFeedback.mediumImpact();
        final xFile = await _controller!.takePicture();
        frames.add(xFile);
        if (i + 1 < shots && mounted) {
          await Future<void>.delayed(_burstInterval);
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              SafeErrorFormatter.format(e, fallback: 'Photo capture failed.'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _capturing = false;
          _burstProgress = 0;
        });
      }
    }

    if (!mounted || frames.isEmpty) return;

    final targetSubjectId = _sessionSubjectId;
    if (targetSubjectId != null) {
      // Launched directly from a Subject Folder (or explicitly pinned folder):
      // save straight into that folder, then offer optional Topic & Note entry.
      try {
        SlideItem? lastSaved;
        for (final frame in frames) {
          lastSaved = await _persistXFileToSubject(frame, targetSubjectId);
        }
        if (!mounted || lastSaved == null) return;
        if (frames.length == 1) {
          await _promptAddDetailsForSavedSlide(lastSaved);
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                kIsWeb
                    ? 'Captured ${frames.length}-slide burst.'
                    : 'Captured ${frames.length}-slide burst -> queued for offline OCR. Tap thumbnail to label.',
              ),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 2),
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                SafeErrorFormatter.format(e, fallback: 'Could not save slide.'),
              ),
            ),
          );
        }
      }
      return;
    }

    // Launched from Home screen without a pre-locked folder:
    // prompt user to choose destination Subject Folder + Topic & Sticky Note.
    await _promptChooseFolderAndSaveFrames(frames);
  }

  Future<SlideItem> _persistXFileToSubject(
    XFile xFile,
    int subjectId, {
    String topicLabel = '',
    String noteText = '',
    String tags = '',
    String sourceUrl = '',
  }) async {
    if (kIsWeb) {
      final webSlide = await ref
          .read(slidesBySubjectProvider(subjectId).notifier)
          .addWebSlide(
            imageUrl: xFile.path,
            topicLabel: topicLabel,
            noteText: noteText,
            tags: tags,
            sourceUrl: sourceUrl,
          );
      if (mounted) {
        setState(() {
          _lastSnappedWebUrl = xFile.path;
          _lastSnappedSlide = webSlide;
          _sessionSnapCount += 1;
        });
      }
      return webSlide;
    }

    final photoFile = File(xFile.path);
    final inserted = await ref
        .read(slidesBySubjectProvider(subjectId).notifier)
        .addCapturedSlide(
          photoFile,
          topicLabel: topicLabel,
          noteText: noteText,
          tags: tags,
          sourceUrl: sourceUrl,
        );
    if (mounted) {
      setState(() {
        _lastSnappedFile = photoFile;
        _lastSnappedSlide = inserted;
        _sessionSnapCount += 1;
      });
    }
    return inserted;
  }

  Future<void> _promptAddDetailsForSavedSlide(SlideItem savedSlide) async {
    if (!mounted) return;
    final subjects = ref.read(subjectsProvider).valueOrNull ?? const [];
    Subject? fixedSubject;
    for (final s in subjects) {
      if (s.id == savedSlide.subjectId) {
        fixedSubject = s;
        break;
      }
    }

    final details = await CaptureDetailsSheet.show(
      context,
      previewFile: !kIsWeb ? _lastSnappedFile : null,
      previewRelPath: savedSlide.imageRelPath,
      photoCount: 1,
      lockSubject: true,
      initialSubjectId: savedSlide.subjectId,
      fixedSubjectName: fixedSubject?.name,
      initialTopic: savedSlide.topicLabel,
      initialNote: savedSlide.noteText,
      initialTags: savedSlide.tags,
      initialSourceUrl: savedSlide.sourceUrl,
    );
    if (!mounted || details == null) return;

    var workingSlide = savedSlide;
    if (details.topicLabel.isNotEmpty ||
        details.noteText.isNotEmpty ||
        details.tags.isNotEmpty ||
        details.sourceUrl.isNotEmpty ||
        savedSlide.topicLabel.isNotEmpty ||
        savedSlide.noteText.isNotEmpty ||
        savedSlide.tags.isNotEmpty ||
        savedSlide.sourceUrl.isNotEmpty) {
      await ref
          .read(slidesBySubjectProvider(savedSlide.subjectId).notifier)
          .updateTopicAndNote(
            savedSlide,
            topicLabel: details.topicLabel,
            noteText: details.noteText,
            tags: details.tags,
            sourceUrl: details.sourceUrl,
          );
      workingSlide = savedSlide.copyWith(
        topicLabel: details.topicLabel,
        noteText: details.noteText,
        tags: details.tags,
        sourceUrl: details.sourceUrl,
      );
      if (mounted) {
        setState(() {
          _lastSnappedSlide = workingSlide;
        });
      }
    }

    if (details.editedBytes != null) {
      final replaced = await ref
          .read(slidesBySubjectProvider(savedSlide.subjectId).notifier)
          .replaceSlideImageBytes(
            workingSlide,
            details.editedBytes!,
            extension: 'png',
          );
      if (mounted) {
        setState(() {
          _lastSnappedSlide = replaced;
          _lastSnappedWebUrl = kIsWeb ? replaced.imageRelPath : null;
        });
      }
    }
  }

  Future<void> _promptChooseFolderAndSaveFrames(
    List<XFile> frames, {
    bool deleteOnDiscard = true,
  }) async {
    if (!mounted || frames.isEmpty) return;
    final last = frames.last;
    final subjects = ref.read(subjectsProvider).valueOrNull ?? const [];
    final singleSubjectId =
        subjects.length == 1 ? subjects.single.id : _sessionSubjectId;

    final details = await CaptureDetailsSheet.show(
      context,
      previewFile: !kIsWeb ? File(last.path) : null,
      previewRelPath: kIsWeb ? last.path : null,
      photoCount: frames.length,
      lockSubject: false,
      initialSubjectId: singleSubjectId,
    );

    if (!mounted) return;
    if (details == null || details.subjectId == null) {
      // User discarded the unsaved capture from Home — clean up camera temp files.
      if (deleteOnDiscard && !kIsWeb) {
        for (final frame in frames) {
          try {
            final f = File(frame.path);
            if (await f.exists()) await f.delete();
          } catch (_) {}
        }
      }
      return;
    }

    final chosenId = details.subjectId!;
    ref.read(selectedSubjectIdProvider.notifier).state = chosenId;
    try {
      if (frames.length == 1 && details.editedBytes != null) {
        final slide = await ref
            .read(slidesBySubjectProvider(chosenId).notifier)
            .addImportedImageBytes(
              details.editedBytes!,
              fileName: 'capture_edited.png',
              topicLabel: details.topicLabel,
              noteText: details.noteText,
              tags: details.tags,
              sourceUrl: details.sourceUrl,
            );
        if (mounted) {
          setState(() {
            _lastSnappedWebUrl = kIsWeb ? slide.imageRelPath : null;
            _lastSnappedSlide = slide;
            _sessionSnapCount += 1;
          });
        }
      } else {
        for (final frame in frames) {
          await _persistXFileToSubject(
            frame,
            chosenId,
            topicLabel: details.topicLabel,
            noteText: details.noteText,
            tags: details.tags,
            sourceUrl: details.sourceUrl,
          );
        }
      }
      if (!mounted) return;
      final chosenName = ref
          .read(subjectsProvider)
          .valueOrNull
          ?.where((s) => s.id == chosenId)
          .map((s) => s.name)
          .firstOrNull;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            chosenName != null
                ? 'Saved ${frames.length == 1 ? 'slide' : '${frames.length} slides'} to $chosenName.'
                : 'Slide saved.',
          ),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              SafeErrorFormatter.format(e, fallback: 'Could not save slide.'),
            ),
          ),
        );
      }
    }
  }

  Future<void> _importPhotoFromFiles() async {
    try {
      await PermissionService.instance.ensureStoragePermission();
      final files = await FilePicker.pickFiles(type: FileType.image);
      if (files.isEmpty || !mounted) return;
      HapticFeedback.mediumImpact();

      final lockedId = _sessionSubjectId;
      if (lockedId != null) {
        final notifier = ref.read(slidesBySubjectProvider(lockedId).notifier);
        if (files.length == 1) {
          final picked = files.single;
          SlideItem slide;
          if (!kIsWeb && picked.path != null) {
            final photoFile = File(picked.path!);
            slide = await notifier.addCapturedSlide(photoFile);
            if (!mounted) return;
            setState(() {
              _lastSnappedFile = photoFile;
              _lastSnappedSlide = slide;
              _sessionSnapCount += 1;
            });
          } else {
            final bytes = await picked.readAsBytes();
            slide = await notifier.addImportedImageBytes(
              bytes,
              fileName: picked.name,
            );
            if (!mounted) return;
            setState(() {
              _lastSnappedWebUrl = kIsWeb ? slide.imageRelPath : null;
              _lastSnappedSlide = slide;
              _sessionSnapCount += 1;
            });
          }
          await _promptAddDetailsForSavedSlide(slide);
          return;
        }

        SlideItem? lastSlide;
        File? lastFile;
        String? lastWebUrl;
        for (final picked in files) {
          if (!kIsWeb && picked.path != null) {
            final photoFile = File(picked.path!);
            lastSlide = await notifier.addCapturedSlide(photoFile);
            lastFile = photoFile;
          } else {
            final bytes = await picked.readAsBytes();
            lastSlide = await notifier.addImportedImageBytes(
              bytes,
              fileName: picked.name,
            );
            if (kIsWeb) lastWebUrl = lastSlide.imageRelPath;
          }
        }
        if (!mounted) return;
        setState(() {
          if (lastFile != null) _lastSnappedFile = lastFile;
          if (lastWebUrl != null) _lastSnappedWebUrl = lastWebUrl;
          if (lastSlide != null) _lastSnappedSlide = lastSlide;
          _sessionSnapCount += files.length;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Imported ${files.length} slides to vault.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
        return;
      }

      // Launched from Home screen: ask where to store imported photo(s) + topic/note.
      if (!kIsWeb && files.every((f) => f.path != null)) {
        await _promptChooseFolderAndSaveFrames(
          [for (final f in files) XFile(f.path!)],
          deleteOnDiscard: false,
        );
      } else {
        final importedItems = <({Uint8List bytes, String name})>[];
        for (final f in files) {
          importedItems.add((bytes: await f.readAsBytes(), name: f.name));
        }
        if (!mounted || importedItems.isEmpty) return;
        final subjects = ref.read(subjectsProvider).valueOrNull ?? const [];
        final details = await CaptureDetailsSheet.show(
          context,
          previewBytes: importedItems.last.bytes,
          photoCount: importedItems.length,
          lockSubject: false,
          initialSubjectId:
              subjects.length == 1 ? subjects.single.id : _sessionSubjectId,
        );
        if (!mounted || details == null || details.subjectId == null) return;
        final chosenId = details.subjectId!;
        ref.read(selectedSubjectIdProvider.notifier).state = chosenId;
        final notifier = ref.read(slidesBySubjectProvider(chosenId).notifier);

        SlideItem? lastSlide;
        if (importedItems.length == 1 && details.editedBytes != null) {
          final base = importedItems.single.name
              .replaceAll(RegExp(r'\.[^.]+$'), '');
          lastSlide = await notifier.addImportedImageBytes(
            details.editedBytes!,
            fileName: '${base.isEmpty ? 'slide' : base}_edited.png',
            topicLabel: details.topicLabel,
            noteText: details.noteText,
            tags: details.tags,
            sourceUrl: details.sourceUrl,
          );
        } else {
          for (final item in importedItems) {
            lastSlide = await notifier.addImportedImageBytes(
              item.bytes,
              fileName: item.name,
              topicLabel: details.topicLabel,
              noteText: details.noteText,
              tags: details.tags,
              sourceUrl: details.sourceUrl,
            );
          }
        }
        if (!mounted) return;
        setState(() {
          if (kIsWeb && lastSlide != null) {
            _lastSnappedWebUrl = lastSlide.imageRelPath;
          }
          if (lastSlide != null) _lastSnappedSlide = lastSlide;
          _sessionSnapCount += importedItems.length;
        });
        if (importedItems.length > 1) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Imported ${importedItems.length} slides.'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            SafeErrorFormatter.format(e, fallback: 'Image import failed.'),
          ),
        ),
      );
    }
  }

  Future<void> _toggleVoiceNote() async {
    if (_isRecordingVoice) {
      await _stopVoiceNote();
      return;
    }

    if (_lastSnappedSlide == null) {
      HapticFeedback.selectionClick();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Snap a slide photo first, then tap Mic to add a voice note.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    HapticFeedback.mediumImpact();

    try {
      _pendingAudioRelPath = await VoiceAudioService.startRecording(
        _recorder,
        subjectId: _lastSnappedSlide!.subjectId,
      );
      _startVoiceTimer();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            SafeErrorFormatter.format(
              e,
              fallback: 'Could not start voice recording.',
            ),
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  void _startVoiceTimer() {
    setState(() {
      _isRecordingVoice = true;
      _voiceElapsed = Duration.zero;
    });
    _voiceTimer?.cancel();
    _voiceTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final next = _voiceElapsed + const Duration(seconds: 1);
      if (next >= _maxVoiceDuration) {
        setState(() => _voiceElapsed = _maxVoiceDuration);
        _stopVoiceNote(hitLimit: true);
      } else {
        setState(() => _voiceElapsed = next);
      }
    });
  }

  Future<void> _stopVoiceNote({bool hitLimit = false}) async {
    _voiceTimer?.cancel();
    HapticFeedback.selectionClick();

    String? savedRelPath;
    try {
      savedRelPath = await VoiceAudioService.stopRecording(
        _recorder,
        pendingNativeRelPath: _pendingAudioRelPath,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              SafeErrorFormatter.format(e, fallback: 'Voice note error.'),
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }

    final slide = _lastSnappedSlide;
    if (mounted) {
      setState(() {
        _isRecordingVoice = false;
      });
    }

    if (slide != null && savedRelPath != null && savedRelPath.isNotEmpty) {
      await ref
          .read(slidesBySubjectProvider(slide.subjectId).notifier)
          .attachAudioMemo(slide, savedRelPath);
      _lastSnappedSlide = slide.copyWith(audioRelPath: savedRelPath);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              hitLimit
                  ? '5:00 max reached — voice note attached to slide!'
                  : 'Study voice note attached to slide! Tap it in Folder to play.',
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _exitCamera({int? openFolderSubjectId}) async {
    if (_isRecordingVoice) {
      await _stopVoiceNote();
    }
    if (!mounted) return;
    context.pop();
    if (openFolderSubjectId != null) {
      context.push('/folder/$openFolderSubjectId');
    }
  }

  String _formatDuration(Duration d) {
    final mins = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final secs = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  Widget _buildUnstretchedCameraPreview() {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return const SizedBox.shrink();
    }
    final previewSize = controller.value.previewSize;
    if (previewSize == null || previewSize.height <= 0 || previewSize.width <= 0) {
      return CameraPreview(controller);
    }
    return ClipRect(
      child: OverflowBox(
        alignment: Alignment.center,
        child: FittedBox(
          fit: BoxFit.cover,
          child: SizedBox(
            width: previewSize.height,
            height: previewSize.width,
            child: CameraPreview(controller),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final subjects = ref.watch(subjectsProvider).valueOrNull ?? [];
    final liveSlot = ref.watch(activeTimetableMatchProvider);
    Subject? activeSubject;
    if (_sessionSubjectId != null && subjects.isNotEmpty) {
      for (final s in subjects) {
        if (s.id == _sessionSubjectId) {
          activeSubject = s;
          break;
        }
      }
    }
    final isTimetableMatch =
        liveSlot != null && activeSubject?.id == liveSlot.subjectId;
    final zoomStops = CameraScreen.buildZoomStops(_minZoom, _maxZoom);
    final hasZoomControls = _controller != null &&
        _cameraError == null &&
        !_initializing &&
        zoomStops.length >= 2;
    final zoomBarExtraOffset =
        hasZoomControls ? (_showZoomSlider ? 98.0 : 52.0) : 0.0;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Photo Viewfinder or Clean Photo-Only Placeholder
          if (_initializing)
            const Center(
              child: CircularProgressIndicator(color: AppColors.indigo),
            )
          else if (_cameraError != null || _controller == null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(
                        color: AppColors.indigo.withValues(alpha: 0.14),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: AppColors.indigo.withValues(alpha: 0.35),
                        ),
                      ),
                      child: const Icon(
                        Icons.photo_camera_outlined,
                        color: AppColors.indigo,
                        size: 34,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      _cameraError ?? 'Photo capture ready',
                      textAlign: TextAlign.center,
                      style: Theme.of(context)
                          .textTheme
                          .titleMedium
                          ?.copyWith(color: Colors.white),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      kIsWeb
                          ? 'Allow camera access or import a slide photo, then tap Mic to record a 5-min study voice note.'
                          : 'Still image capture only (no video mode).',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 20),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        FilledButton.icon(
                          onPressed: () {
                            _controller?.dispose();
                            _controller = null;
                            _initCamera();
                          },
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: Text(
                            _permissionDenied ? 'Allow Camera' : 'Retry Camera',
                          ),
                          style: FilledButton.styleFrom(
                            backgroundColor: AppColors.indigo,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                AppTheme.pillRadius,
                              ),
                            ),
                          ),
                        ),
                        if (_permissionDenied)
                          OutlinedButton.icon(
                            onPressed: () =>
                                PermissionService.instance.openSystemSettings(),
                            icon: const Icon(Icons.settings_rounded, size: 18),
                            label: const Text('App Settings'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              side: BorderSide(
                                color: Colors.white.withValues(alpha: 0.35),
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  AppTheme.pillRadius,
                                ),
                              ),
                            ),
                          ),
                        OutlinedButton.icon(
                          onPressed: _importPhotoFromFiles,
                          icon: const Icon(Icons.photo_library_rounded, size: 18),
                          label: const Text('Import Photo'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.35),
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                AppTheme.pillRadius,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            )
          else
            Stack(
              fit: StackFit.expand,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onScaleStart: (_) => _basePinchZoom = _currentZoom,
                  onScaleUpdate: (details) {
                    if (_maxZoom <= _minZoom + 0.05) return;
                    if (details.pointerCount < 2 &&
                        (details.scale - 1.0).abs() < 0.01) {
                      return;
                    }
                    _setZoomLevel(_basePinchZoom * details.scale);
                  },
                  child: _buildUnstretchedCameraPreview(),
                ),
                if (_framingGrid)
                  IgnorePointer(
                    child: Container(
                      margin: const EdgeInsets.symmetric(
                        horizontal: 28,
                        vertical: 110,
                      ),
                      decoration: BoxDecoration(
                        border: Border.all(
                          color: AppColors.cyan.withValues(alpha: 0.55),
                          width: 1.5,
                        ),
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                  ),
              ],
            ),

          // Top Floating Bar: Close + Subject Pill + Photo-Only Badge
          Positioned(
            top: MediaQuery.paddingOf(context).top + 14,
            left: 16,
            right: 16,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _GlassCircleButton(
                  icon: Icons.close_rounded,
                  onTap: () => _exitCamera(),
                ),
                Flexible(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: SpringTactile(
                      onTap: () async {
                        final picked = await SubjectPickerSheet.show(
                          context,
                          activeSubjectId: activeSubject?.id,
                        );
                        if (picked != null && mounted) {
                          setState(() => _sessionSubjectId = picked.id);
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                      decoration: BoxDecoration(
                        color: AppColors.frostedGlassDark,
                        borderRadius:
                            BorderRadius.circular(AppTheme.pillRadius),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.14),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 9,
                            height: 9,
                            decoration: BoxDecoration(
                              color: activeSubject != null
                                  ? AppColors.fromHex(activeSubject.colorHex)
                                  : AppColors.indigo,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              activeSubject?.name ?? 'Ask Folder on Save',
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                                fontSize: 13.5,
                              ),
                            ),
                          ),
                          if (isTimetableMatch) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.mint.withValues(alpha: 0.22),
                                borderRadius:
                                    BorderRadius.circular(AppTheme.pillRadius),
                              ),
                              child: const Text(
                                'AUTO',
                                style: TextStyle(
                                  color: AppColors.mint,
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(width: 4),
                          const Icon(
                            Icons.keyboard_arrow_down_rounded,
                            color: Colors.white70,
                            size: 18,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                ),
                ExcludeFocus(
                  excluding: _capturing,
                  child: Semantics(
                    enabled: !_capturing,
                    child: IgnorePointer(
                      ignoring: _capturing,
                      child: Opacity(
                        opacity: _capturing ? 0.55 : 1.0,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: 136,
                            maxWidth: 158,
                          ),
                          child: AnimatedSlidingSegment<bool>(
                            forceDark: true,
                            height: 40,
                            accent:
                                _burstMode ? AppColors.amber : AppColors.indigo,
                            selectedValue: _burstMode,
                            onChanged: (next) =>
                                setState(() => _burstMode = next),
                            options: const [
                              SegmentOption<bool>(
                                value: false,
                                label: 'SINGLE',
                              ),
                              SegmentOption<bool>(
                                value: true,
                                label: 'BURST 3×',
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Live Burst Capture Progress Pill
          if (_burstProgress > 0)
            Positioned(
              left: 24,
              right: 24,
              bottom: MediaQuery.paddingOf(context).bottom +
                  (_isRecordingVoice ? 168 : 116) +
                  zoomBarExtraOffset,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.frostedGlassDark,
                    borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                    border: Border.all(color: AppColors.amber),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.burst_mode_rounded,
                        color: AppColors.amber,
                        size: 16,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Burst $_burstProgress / $_burstShotsPerTap',
                        style: AppTypography.tabular(
                          const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // Live Voice Note Recording Pill (when recording)
          if (_isRecordingVoice)
            Positioned(
              left: 24,
              right: 24,
              bottom: MediaQuery.paddingOf(context).bottom +
                  116 +
                  zoomBarExtraOffset,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.frostedGlassDark,
                    borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                    border: Border.all(color: AppColors.coral),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 9,
                        height: 9,
                        decoration: const BoxDecoration(
                          color: AppColors.coral,
                          shape: BoxShape.circle,
                        ),
                      )
                          .animate(onPlay: (c) => c.repeat(reverse: true))
                          .scaleXY(begin: 0.75, end: 1.25, duration: 500.ms),
                      const SizedBox(width: 10),
                      Text(
                        'Voice Note ${_formatDuration(_voiceElapsed)} / 05:00',
                        style: AppTypography.tabular(
                          const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // Right-Edge Minimalist Photo & Voice Toggles
          Positioned(
            right: 16,
            top: MediaQuery.sizeOf(context).height * 0.34,
            child: Column(
              children: [
                _GlassCircleButton(
                  icon: _flashOn
                      ? Icons.flash_on_rounded
                      : Icons.flash_off_rounded,
                  active: _flashOn,
                  onTap: _toggleFlash,
                ),
                const SizedBox(height: 12),
                _GlassCircleButton(
                  icon: Icons.grid_on_rounded,
                  active: _framingGrid,
                  activeColor: AppColors.cyan,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    setState(() => _framingGrid = !_framingGrid);
                  },
                ),
                const SizedBox(height: 12),
                _GlassCircleButton(
                  icon: Icons.photo_library_rounded,
                  onTap: _importPhotoFromFiles,
                ),
                const SizedBox(height: 12),
                if (_cameras.length > 1) ...[
                  _GlassCircleButton(
                    icon: Icons.flip_camera_android_rounded,
                    onTap: _switchCamera,
                  ),
                  const SizedBox(height: 12),
                ],
                _GlassCircleButton(
                  icon: _isRecordingVoice
                      ? Icons.stop_rounded
                      : Icons.mic_rounded,
                  active: _isRecordingVoice,
                  activeColor: AppColors.coral,
                  onTap: _toggleVoiceNote,
                ),
              ],
            ),
          ),

          // Interactive Backbencher Zoom Strip (1x up to 3x-8x hardware limit)
          if (hasZoomControls)
            Positioned(
              left: 20,
              right: 20,
              bottom: MediaQuery.paddingOf(context).bottom + 112,
              child: CameraZoomControls(
                minZoom: _minZoom,
                maxZoom: _maxZoom,
                currentZoom: _currentZoom,
                zoomStops: zoomStops,
                showSlider: _showZoomSlider,
                onToggleSlider: () {
                  HapticFeedback.selectionClick();
                  setState(() => _showZoomSlider = !_showZoomSlider);
                },
                onZoomChanged: _setZoomLevel,
              ),
            ),

          // Bottom Controls: Last Thumbnail + Shutter + Done/View Folder
          Positioned(
            left: 24,
            right: 24,
            bottom: MediaQuery.paddingOf(context).bottom + 26,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // Bottom-left: Last Snapped Thumbnail (tap to edit Topic/Note) + Count
                SizedBox(
                  width: 54,
                  height: 54,
                  child: _sessionSnapCount == 0
                      ? const SizedBox.shrink()
                      : GestureDetector(
                          onTap: _lastSnappedSlide == null
                              ? null
                              : () => _promptAddDetailsForSavedSlide(
                                    _lastSnappedSlide!,
                                  ),
                          child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: _lastSnappedSlide != null
                                  ? VaultSlideImage(
                                      relPath: _lastSnappedSlide!.imageRelPath,
                                      accent: AppColors.indigo,
                                      width: 52,
                                      height: 52,
                                    )
                                  : _lastSnappedWebUrl != null
                                      ? VaultSlideImage(
                                          relPath: _lastSnappedWebUrl!,
                                          accent: AppColors.indigo,
                                          width: 52,
                                          height: 52,
                                        )
                                      : _lastSnappedFile != null
                                          ? Image.file(
                                              _lastSnappedFile!,
                                              width: 52,
                                              height: 52,
                                              fit: BoxFit.cover,
                                            )
                                          : Container(
                                              width: 52,
                                              height: 52,
                                              color: AppColors.darkSurfaceElevated,
                                              child: const Icon(
                                                Icons.slideshow_rounded,
                                                color: AppColors.indigo,
                                              ),
                                            ),
                            )
                                .animate(key: ValueKey(_sessionSnapCount))
                                .scale(
                                  begin: const Offset(0.8, 0.8),
                                  end: const Offset(1, 1),
                                  duration: 220.ms,
                                  curve: Curves.easeOutBack,
                                ),
                            Positioned(
                              top: -6,
                              right: -6,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.indigo,
                                  borderRadius: BorderRadius.circular(
                                    AppTheme.pillRadius,
                                  ),
                                ),
                                child: Text(
                                  '$_sessionSnapCount',
                                  style: AppTypography.tabular(
                                    const TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                ),

                // Centered Circular Photo Shutter Ring (supports Single & 3× Burst)
                SpringTactile(
                  onTap: _captureSlide,
                  child: Container(
                    width: 76,
                    height: 76,
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _burstMode ? AppColors.amber : Colors.white,
                        width: 3.5,
                      ),
                    ),
                    child: AnimatedContainer(
                      duration: AppMotion.microInteraction,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _capturing
                            ? AppColors.indigo
                            : (_burstMode ? AppColors.amber : Colors.white),
                      ),
                      child: _burstMode
                          ? Center(
                              child: Text(
                                _burstProgress > 0
                                    ? '$_burstProgress/$_burstShotsPerTap'
                                    : '3×',
                                style: TextStyle(
                                  color: _capturing
                                      ? Colors.white
                                      : const Color(0xFF090B10),
                                  fontWeight: FontWeight.w800,
                                  fontSize: 15,
                                ),
                              ),
                            )
                          : null,
                    ),
                  ),
                ),

                // Bottom-right: Done / View Folder
                SpringTactile(
                  onTap: () => _exitCamera(
                    openFolderSubjectId: widget.lockedSubjectId != null
                        ? null
                        : _lastSnappedSlide?.subjectId,
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.frostedGlassDark,
                      borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.14),
                      ),
                    ),
                    child: const Text(
                      'Done',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _GlassCircleButton extends StatelessWidget {
  const _GlassCircleButton({
    required this.icon,
    required this.onTap,
    this.active = false,
    this.activeColor = AppColors.indigo,
  });

  final IconData icon;
  final VoidCallback onTap;
  final bool active;
  final Color activeColor;

  @override
  Widget build(BuildContext context) {
    return SpringTactile(
      onTap: onTap,
      focusBorderRadius: 999,
      child: AnimatedContainer(
        duration: AppMotion.hoverTransition,
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: active ? activeColor : AppColors.frostedGlassDark,
          shape: BoxShape.circle,
          border: Border.all(
            color: active
                ? activeColor.withValues(alpha: 0.8)
                : Colors.white.withValues(alpha: 0.16),
          ),
        ),
        child: Icon(icon, color: Colors.white, size: 20),
      ),
    );
  }
}

/// Frosted-glass zoom control bar (presets + fine slider up to 3x–8x) for
/// snapping distant lecture slides clearly from the back row.
class CameraZoomControls extends StatelessWidget {
  const CameraZoomControls({
    super.key,
    required this.minZoom,
    required this.maxZoom,
    required this.currentZoom,
    required this.zoomStops,
    required this.showSlider,
    required this.onToggleSlider,
    required this.onZoomChanged,
  });

  final double minZoom;
  final double maxZoom;
  final double currentZoom;
  final List<double> zoomStops;
  final bool showSlider;
  final VoidCallback onToggleSlider;
  final ValueChanged<double> onZoomChanged;

  double _nearestStop() {
    if (zoomStops.isEmpty) return currentZoom;
    var best = zoomStops.first;
    var bestDist = (currentZoom - best).abs();
    for (final stop in zoomStops.skip(1)) {
      final d = (currentZoom - stop).abs();
      if (d < bestDist) {
        bestDist = d;
        best = stop;
      }
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    final nearest = _nearestStop();

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showSlider && maxZoom > minZoom + 0.05) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            decoration: BoxDecoration(
              color: AppColors.frostedGlassDark,
              borderRadius: BorderRadius.circular(AppTheme.pillRadius),
              border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
            ),
            child: Row(
              children: [
                Text(
                  CameraScreen.formatZoomLabel(currentZoom),
                  style: AppTypography.tabular(
                    const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 7,
                      ),
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 14,
                      ),
                      activeTrackColor: AppColors.indigo,
                      inactiveTrackColor: Colors.white.withValues(alpha: 0.25),
                      thumbColor: Colors.white,
                    ),
                    child: Slider(
                      min: minZoom,
                      max: maxZoom,
                      value: currentZoom.clamp(minZoom, maxZoom),
                      onChanged: onZoomChanged,
                    ),
                  ),
                ),
                Text(
                  CameraScreen.formatZoomLabel(maxZoom),
                  style: AppTypography.tabular(
                    TextStyle(
                      color: Colors.white.withValues(alpha: 0.65),
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
        Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
            decoration: BoxDecoration(
              color: AppColors.frostedGlassDark,
              borderRadius: BorderRadius.circular(AppTheme.pillRadius),
              border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final stop in zoomStops) ...[
                    Builder(
                      builder: (context) {
                        final isActive = (stop - nearest).abs() < 0.01;
                        final label = isActive &&
                                (currentZoom - stop).abs() >= 0.15
                            ? CameraScreen.formatZoomLabel(currentZoom)
                            : CameraScreen.formatZoomLabel(stop);
                        return GestureDetector(
                          onTap: () {
                            HapticFeedback.selectionClick();
                            onZoomChanged(stop);
                          },
                          child: AnimatedContainer(
                            duration: AppMotion.microInteraction,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: isActive
                                  ? AppColors.indigo
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(
                                AppTheme.pillRadius,
                              ),
                            ),
                            child: Text(
                              label,
                              style: AppTypography.tabular(
                                TextStyle(
                                  color: isActive
                                      ? Colors.white
                                      : Colors.white.withValues(alpha: 0.78),
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                  const SizedBox(width: 4),
                  Tooltip(
                    message: 'Fine Zoom Slider',
                    child: InkWell(
                      onTap: onToggleSlider,
                      borderRadius: BorderRadius.circular(AppTheme.pillRadius),
                      child: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: showSlider
                              ? AppColors.indigo.withValues(alpha: 0.85)
                              : Colors.white.withValues(alpha: 0.12),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.tune_rounded,
                          color: Colors.white,
                          size: 14,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Captured slide metadata returned by [CaptureDetailsSheet].
class CaptureDetailsResult {
  const CaptureDetailsResult({
    this.subjectId,
    this.topicLabel = '',
    this.noteText = '',
    this.tags = '',
    this.sourceUrl = '',
    this.editedBytes,
  });

  final int? subjectId;
  final String topicLabel;
  final String noteText;
  final String tags;
  final String sourceUrl;
  final Uint8List? editedBytes;
}

/// Post-capture modal sheet to pick the target Subject Folder (when launched
/// from Home) and add an optional Topic Title + Brief Description / Sticky Note.
class CaptureDetailsSheet extends ConsumerStatefulWidget {
  const CaptureDetailsSheet({
    super.key,
    this.previewFile,
    this.previewBytes,
    this.previewRelPath,
    this.photoCount = 1,
    required this.lockSubject,
    this.initialSubjectId,
    this.fixedSubjectName,
    this.initialTopic = '',
    this.initialNote = '',
    this.initialTags = '',
    this.initialSourceUrl = '',
  });

  final File? previewFile;
  final Uint8List? previewBytes;
  final String? previewRelPath;
  final int photoCount;
  final bool lockSubject;
  final int? initialSubjectId;
  final String? fixedSubjectName;
  final String initialTopic;
  final String initialNote;
  final String initialTags;
  final String initialSourceUrl;

  static Future<CaptureDetailsResult?> show(
    BuildContext context, {
    File? previewFile,
    Uint8List? previewBytes,
    String? previewRelPath,
    int photoCount = 1,
    required bool lockSubject,
    int? initialSubjectId,
    String? fixedSubjectName,
    String initialTopic = '',
    String initialNote = '',
    String initialTags = '',
    String initialSourceUrl = '',
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;

    return showModalBottomSheet<CaptureDetailsResult>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: bg,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppTheme.sheetRadius),
        ),
        side: BorderSide(color: border),
      ),
      builder: (_) => CaptureDetailsSheet(
        previewFile: previewFile,
        previewBytes: previewBytes,
        previewRelPath: previewRelPath,
        photoCount: photoCount,
        lockSubject: lockSubject,
        initialSubjectId: initialSubjectId,
        fixedSubjectName: fixedSubjectName,
        initialTopic: initialTopic,
        initialNote: initialNote,
        initialTags: initialTags,
        initialSourceUrl: initialSourceUrl,
      ),
    );
  }

  @override
  ConsumerState<CaptureDetailsSheet> createState() =>
      _CaptureDetailsSheetState();
}

class _CaptureDetailsSheetState extends ConsumerState<CaptureDetailsSheet> {
  late final TextEditingController _topicCtrl;
  late final TextEditingController _noteCtrl;
  late final TextEditingController _urlCtrl;
  late final TextEditingController _timestampCtrl;
  late final Set<String> _selectedTags;
  int? _selectedSubjectId;
  String? _folderError;
  String? _urlError;
  Uint8List? _editedBytes;
  bool _openingEditor = false;

  @override
  void initState() {
    super.initState();
    _topicCtrl = TextEditingController(text: widget.initialTopic);
    _noteCtrl = TextEditingController(text: widget.initialNote);
    _urlCtrl = TextEditingController(text: widget.initialSourceUrl);
    _timestampCtrl = TextEditingController();
    _selectedTags = widget.initialTags
        .split(',')
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toSet();
    _selectedSubjectId = widget.initialSubjectId;
  }

  @override
  void dispose() {
    _topicCtrl.dispose();
    _noteCtrl.dispose();
    _urlCtrl.dispose();
    _timestampCtrl.dispose();
    super.dispose();
  }

  Widget _buildPreviewThumb(Color borderColor) {
    final memoryBytes = _editedBytes ?? widget.previewBytes;
    Widget child;
    if (memoryBytes != null) {
      child = Image.memory(
        memoryBytes,
        width: 58,
        height: 58,
        fit: BoxFit.cover,
      );
    } else if (widget.previewFile != null) {
      child = Image.file(
        widget.previewFile!,
        width: 58,
        height: 58,
        fit: BoxFit.cover,
      );
    } else if (widget.previewRelPath != null &&
        widget.previewRelPath!.isNotEmpty) {
      child = VaultSlideImage(
        relPath: widget.previewRelPath!,
        accent: AppColors.indigo,
        width: 58,
        height: 58,
      );
    } else {
      child = Container(
        width: 58,
        height: 58,
        color: AppColors.indigo.withValues(alpha: 0.14),
        child: const Icon(
          Icons.photo_camera_rounded,
          color: AppColors.indigo,
        ),
      );
    }
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(11),
        child: child,
      ),
    );
  }

  Future<void> _pickOrCreateNewFolder() async {
    final createdOrPicked = await SubjectPickerSheet.show(
      context,
      activeSubjectId: _selectedSubjectId,
    );
    if (createdOrPicked != null && createdOrPicked.id != null && mounted) {
      setState(() {
        _selectedSubjectId = createdOrPicked.id;
        _folderError = null;
      });
    }
  }

  Future<Uint8List?> _resolvePreviewBytes() async {
    if (_editedBytes != null) return _editedBytes;
    if (widget.previewBytes != null) return widget.previewBytes;
    if (!kIsWeb && widget.previewFile != null) {
      try {
        if (await widget.previewFile!.exists()) {
          return await widget.previewFile!.readAsBytes();
        }
      } catch (_) {}
    }
    final rel = widget.previewRelPath;
    if (rel != null && rel.isNotEmpty) {
      if (rel.startsWith('data:image/')) {
        try {
          return Uri.tryParse(rel)?.data?.contentAsBytes();
        } catch (_) {}
      } else if (!kIsWeb &&
          !rel.startsWith('demo://') &&
          !rel.startsWith('blob:')) {
        try {
          final file = await LocalFileService.instance.resolveRelativeFile(rel);
          if (await file.exists()) return await file.readAsBytes();
        } catch (_) {}
      }
    }
    return null;
  }

  Future<void> _openCropRotateEditor() async {
    if (_openingEditor || widget.photoCount > 1) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _openingEditor = true);
    HapticFeedback.selectionClick();
    try {
      final bytes = await _resolvePreviewBytes();
      if (!mounted) return;
      if (bytes == null) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Preview image is not editable on this platform.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
        return;
      }
      final edited = await SlideImageEditorSheet.show(
        context,
        sourceBytes: bytes,
        title: 'Crop & Rotate Slide',
      );
      if (edited != null && mounted) {
        setState(() => _editedBytes = edited);
      }
    } finally {
      if (mounted) setState(() => _openingEditor = false);
    }
  }

  void _submit() {
    if (!widget.lockSubject && _selectedSubjectId == null) {
      setState(() {
        _folderError = 'Please choose a subject folder above to save.';
      });
      return;
    }
    final builtUrl = SlideItem.buildTimestampedUrl(
      _urlCtrl.text.trim(),
      _timestampCtrl.text,
    );
    if (builtUrl == null) {
      setState(() {
        _urlError = 'Enter a valid https:// lecture or YouTube link.';
      });
      return;
    }
    HapticFeedback.mediumImpact();
    Navigator.of(context).pop(
      CaptureDetailsResult(
        subjectId: _selectedSubjectId ?? widget.initialSubjectId,
        topicLabel: _topicCtrl.text.trim(),
        noteText: _noteCtrl.text.trim(),
        tags: SlideItem.sanitizeTags(_selectedTags.join(',')),
        sourceUrl: builtUrl,
        editedBytes: _editedBytes,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final subjects = ref.watch(subjectsProvider).valueOrNull ?? const <Subject>[];
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final elev = isDark ? AppColors.darkSurfaceElevated : AppColors.lightCanvas;
    final muted = isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted;

    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          12,
          20,
          MediaQuery.viewInsetsOf(context).bottom + 20,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 14),
                decoration: BoxDecoration(
                  color: border,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            Row(
              children: [
                _buildPreviewThumb(border),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.photoCount > 1
                            ? 'Captured ${widget.photoCount} Burst Slides'
                            : (widget.lockSubject
                                ? 'Add Topic & Sticky Note'
                                : 'Save Captured Slide'),
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        widget.lockSubject
                            ? 'Stored in ${widget.fixedSubjectName ?? 'selected folder'} · Optional quick details'
                            : 'Choose folder & optional topic / sticky note',
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: muted),
                      ),
                    ],
                  ),
                ),
                if (widget.photoCount == 1)
                  IconButton(
                    tooltip: 'Crop & Rotate',
                    onPressed: _openingEditor ? null : _openCropRotateEditor,
                    icon: _openingEditor
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            Icons.crop_rotate_rounded,
                            color: _editedBytes != null
                                ? AppColors.cyan
                                : AppColors.indigo,
                          ),
                  ),
              ],
            ),
            if (!widget.lockSubject) ...[
              const SizedBox(height: 16),
              Text(
                'Save to Subject Folder',
                style: Theme.of(context)
                    .textTheme
                    .titleSmall
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final subject in subjects)
                    Builder(
                      builder: (context) {
                        final selected = subject.id == _selectedSubjectId;
                        final accent = AppColors.fromHex(subject.colorHex);
                        final selectedFg = accent.computeLuminance() > 0.35
                            ? Colors.black
                            : Colors.white;
                        return ChoiceChip(
                          selected: selected,
                          showCheckmark: true,
                          checkmarkColor: selectedFg,
                          selectedColor: accent,
                          backgroundColor: elev,
                          side: BorderSide(
                            color: selected ? accent : border,
                          ),
                          avatar: selected
                              ? null
                              : Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: accent,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                          label: Text(
                            subject.name,
                            style: TextStyle(
                              color: selected
                                  ? selectedFg
                                  : (isDark
                                      ? AppColors.darkTextPrimary
                                      : AppColors.lightTextPrimary),
                              fontWeight: FontWeight.w600,
                              fontSize: 12.5,
                            ),
                          ),
                          onSelected: (_) {
                            HapticFeedback.selectionClick();
                            setState(() {
                              _selectedSubjectId = subject.id;
                              _folderError = null;
                            });
                          },
                        );
                      },
                    ),
                  ActionChip(
                    avatar: Icon(
                      Icons.add_rounded,
                      size: 16,
                      color: isDark
                          ? AppColors.indigo
                          : const Color(0xFF4F46E5),
                    ),
                    backgroundColor: elev,
                    side: BorderSide(
                      color: AppColors.indigo.withValues(alpha: 0.4),
                    ),
                    label: Text(
                      'New Subject',
                      style: TextStyle(
                        color: isDark
                            ? AppColors.indigo
                            : const Color(0xFF4F46E5),
                        fontWeight: FontWeight.w700,
                        fontSize: 12.5,
                      ),
                    ),
                    onPressed: _pickOrCreateNewFolder,
                  ),
                ],
              ),
              if (_folderError != null) ...[
                const SizedBox(height: 6),
                Semantics(
                  container: true,
                  liveRegion: true,
                  child: Text(
                    _folderError!,
                    style: TextStyle(
                      color: isDark
                          ? AppColors.coral
                          : const Color(0xFFBE123C),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
            const SizedBox(height: 16),
            TextField(
              controller: _topicCtrl,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.title_rounded, size: 19),
                labelText: 'Topic Title (Optional)',
                hintText: 'e.g. Deadlock Avoidance, Apriori Algo',
                filled: true,
                fillColor: elev,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _noteCtrl,
              minLines: 2,
              maxLines: 3,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                prefixIcon: const Padding(
                  padding: EdgeInsets.only(bottom: 22),
                  child: Icon(Icons.sticky_note_2_outlined, size: 19),
                ),
                labelText: 'Brief Description / Sticky Notes (Optional)',
                hintText: 'Key formula, professor emphasis, exam hint...',
                filled: true,
                fillColor: elev,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppTheme.innerTileRadius),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Quick Tags (Optional)',
              style: Theme.of(context)
                  .textTheme
                  .labelMedium
                  ?.copyWith(color: muted),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final tag in SlideItem.quickTags)
                  FilterChip(
                    label: Text(tag, style: const TextStyle(fontSize: 12)),
                    selected: _selectedTags.contains(tag),
                    visualDensity: VisualDensity.compact,
                    onSelected: (on) {
                      HapticFeedback.selectionClick();
                      setState(() {
                        if (on) {
                          _selectedTags.add(tag);
                        } else {
                          _selectedTags.remove(tag);
                        }
                      });
                    },
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 3,
                  child: TextField(
                    controller: _urlCtrl,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: (_) {
                      if (_urlError != null) setState(() => _urlError = null);
                    },
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.link_rounded, size: 18),
                      labelText: 'Lecture Link (HTTPS)',
                      hintText: 'https://youtu.be/...',
                      errorText: _urlError,
                      filled: true,
                      fillColor: elev,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(
                          AppTheme.innerTileRadius,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: _timestampCtrl,
                    keyboardType: TextInputType.datetime,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: 'Time (mm:ss)',
                      hintText: '12:30',
                      filled: true,
                      fillColor: elev,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(
                          AppTheme.innerTileRadius,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(null),
                    child: Text(widget.lockSubject ? 'Skip' : 'Discard'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF4F46E5),
                      foregroundColor: Colors.white,
                    ),
                    onPressed: _submit,
                    icon: const Icon(Icons.check_rounded, size: 18),
                    label: Text(
                      widget.lockSubject ? 'Save Details' : 'Save Slide',
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
