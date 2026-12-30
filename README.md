# Class Snap

**Offline-first lecture slide vault, voice-context recorder, and grounded on-device RAG study assistant for Android, iPhone (iOS), and Web** — zero shared backend cost, zero pre-seeded dummy clutter, and downloadable directly from GitHub Releases.

<p align="center">
  <a href="https://github.com/purshottamrakesh/Class-Snap/releases/latest">
    <img src="https://img.shields.io/badge/Download-Android%20APK%20%2B%20iOS%20IPA-6366F1?style=for-the-badge&logo=android&logoColor=white" alt="Download Android APK and iOS IPA" />
  </a>
  <a href="https://github.com/purshottamrakesh/Class-Snap/releases">
    <img src="https://img.shields.io/github/downloads/purshottamrakesh/Class-Snap/total?style=for-the-badge&label=Total%20Downloads&color=8B5CF6" alt="Total GitHub Release Downloads" />
  </a>
  <a href="#download--install-android-apk--ios-iphone">
    <img src="https://img.shields.io/badge/Platforms-Android%20%7C%20iPhone%20iOS%20%7C%20Web-06B6D4?style=for-the-badge&logo=flutter&logoColor=white" alt="Android, iPhone iOS, and Web" />
  </a>
  <a href="#architecture-0-backend-local-first">
    <img src="https://img.shields.io/badge/Storage-SQLite%20%2B%20FTS5-10B981?style=for-the-badge" alt="SQLite and FTS5" />
  </a>
  <a href="#security--privacy-guarantees">
    <img src="https://img.shields.io/badge/AI-Local%20RAG%20%2B%20BYOK-F59E0B?style=for-the-badge" alt="Local RAG and BYOK" />
  </a>
</p>

> **Quick Links:** [**Download Latest APK / IPA**](https://github.com/purshottamrakesh/Class-Snap/releases/latest) · [**Android Install**](#android-apk-any-device) · [**iPhone / iOS Setup**](#iphone--ipad-ios-variant) · [**Run Web View**](#run-web-view-locally)

---

## Screenshots

### Bento Study Dashboard — Dark Midnight & Daylight Light Modes
| Deep Midnight Bento (Desktop & Tablet) | Daylight Light Mode |
| :---: | :---: |
| ![Class Snap Dark Dashboard](docs/screenshots/dashboard-dark.png) | ![Class Snap Light Dashboard](docs/screenshots/dashboard-light.png) |

### On-Device Grounded RAG Assistant & Offline Portability
| Ask Notes (Grounded Citations + No-Answer Gate) | Notes-to-PDF, Hardened `.zip` Vault & App Updates |
| :---: | :---: |
| ![Class Snap Notes Assistant](docs/screenshots/notes-assistant.png) | ![Class Snap Portability & Backup](docs/screenshots/portability-backup.png) |

---

## Download & Install (Android APK & iOS iPhone)

### Android APK (Any Device)
1. Open [**GitHub Releases (Latest)**](https://github.com/purshottamrakesh/Class-Snap/releases/latest).
2. Download `Class-Snap-v1.4.0.apk` (universal release-signed APK for `armeabi-v7a`, `arm64-v8a`, and `x86_64`, plus `.sha256` verification file).
3. Allow **Install unknown apps** once (`REQUEST_INSTALL_PACKAGES`) and install. *(Upgrading from `v1.2.2+`? Tap the **top-of-screen update notification pill** or **Vault & Support → App Updates** to stream the update with automatic Wi-Fi/mobile network-switch resume, SHA-256 verification, and in-place installation without losing data — or export **Backup → Export Vault (.zip)** first when migrating from older previews.)*
4. On first launch, tap **Allow All Permissions** in the setup sheet (or grant individually) for **Camera**, **Microphone (Voice Notes)**, **Local Storage / Photos**, and **Lecture Notifications**.

### iPhone / iPad (iOS Variant)
1. Open [**GitHub Releases (Latest)**](https://github.com/purshottamrakesh/Class-Snap/releases/latest) and download `Class-Snap-v1.4.0-iOS-unsigned.ipa` to sideload via **AltStore**, **SideStore**, or **Sideloadly**, OR build directly from source on macOS (`ios/` configured for iOS 15.0+ Swift Package Manager):
   ```bash
   flutter config --enable-swift-package-manager
   flutter pub get
   flutter run -d ios
   ```
2. Includes full native iOS permission declarations (`NSCameraUsageDescription`, `NSMicrophoneUsageDescription`, `NSPhotoLibraryUsageDescription`, `NSPhotoLibraryAddUsageDescription`), background audio support, Apple **Files** document sharing (`UIFileSharingEnabled`), Keychain BYOK storage, and local `UNUserNotificationCenter` class reminders.

> [!NOTE]
> **Resumable In-App Updates & SHA-256 Integrity (`AppUpdateService`):** Class Snap periodically checks `api.github.com/repos/purshottamrakesh/Class-Snap/releases/latest` (opt-out toggleable under **App Updates**), streams Android APK updates cleanly over HTTP `Range` with automatic network-drop resume, verifies `PK\x03\x04` headers + streaming `.apk.sha256` digests before installation via Android `FileProvider`, and sends zero personal/device data — never crashing when offline.

---

## Core Workflow

1. **Clean Vault Start, Exam Countdowns, Study Streak & Subject Hub (`DashboardScreen`)**
   - Starts completely empty (no fake dummy subjects or sample slides on Android, iOS, or Web).
   - Organize lectures into color-coded Bento subject folders with live mastery rings, optional **Exam Date Countdowns** (`Today`, `Tomorrow`, `Exam in Xd`), an offline **Daily Study Streak** counter (`StudyStreakService`), and responsive Desktop Navigation Rail (`>= 780px`) or Mobile Frosted Glass Dock (`< 780px`) with a calm **Backup · Timetable · Vault & Support** action strip (`VaultSupportSheet`).
   - Built-in **Permissions Setup (`PermissionsSheet`)** requests Camera, Voice Microphone, Local Storage/Photos, and Class Notifications cleanly on startup or anytime inside **Vault & Support → Device Permissions**, schedules a one-time 12-hour post-install feedback/star reminder for new users, and offers an in-app **Feedback & Star Repo** sheet (`FeedbackSheet`).
2. **Photo-Only Direct Capture + Batch Multi-Image Import + Offline Crop/Rotate (`CameraScreen` & `FolderDetailScreen`)**
   - Opening camera from **Home** lets you choose which available subject folder (or `+ New Subject`) stores each captured photo; opening camera directly inside a **Subject Folder** saves straight into that folder.
   - Immediately after snapping a slide, add an optional **Topic Title**, **Brief Description / Sticky Note**, or run offline **90° Rotate & Crop** (`SlideImageEditorSheet`) before saving; toggle **SINGLE** vs **BURST 3×**, pinch/tap **1×–8×** zoom presets & slider (adapting to each device's `3×–8×` camera hardware limits), flip front/rear cameras, or batch-import multiple gallery/screenshot images at once directly into app-private `app_vault/` storage.
   - Auto-selects the current class folder via the **Weekly Timetable Auto-Matcher** (`TimetableScreen`) and schedules weekly class alerts 5 minutes before each lecture.
3. **5-Minute Study Voice Notes, Visible OCR Drawer & Quick Slide Share (`SlideViewerScreen` + `VoiceNoteBar`)**
   - Record up to 5 minutes explaining what the professor emphasized: AAC (`.m4a`) on Android & iOS (speaker-routed playback) and Opus/WAV browser blobs on Chrome Web.
   - Inspect, **Copy**, **Edit**, or immediately **Re-run OCR** on any slide directly inside `SlideViewerScreen`'s collapsible glass **OCR Text** drawer, refine angles/framing offline with **Crop & Rotate**, or export/share any individual slide via **Quick Share** (`PlatformBridge.shareFile`).
4. **Sequence, Multi-Select Delete, OCR & Active-Recall Revision (`FolderDetailScreen` + `RevisionModeScreen`)**
   - Drag-and-drop slides into your exam study order inside atomic SQLite transactions, or tap **Select** / long-press slides in List or Grid view to batch-delete multiple slides along with their images and voice memos.
   - Background & on-demand ML Kit text recognition (`OcrQueueService`) indexes slide text into SQLite for instant offline prefix search (`VaultSearchScreen`) — automatically using SQLite FTS5 when present and indexed SQLite `LIKE` fallback on Android OEM builds without FTS5.
   - Practice active-recall flashcards (`Pending`, `Revise Again`, `Mastered`) with an optional high-contrast clarity filter.
5. **Grounded Notes Assistant (`NotesAssistantScreen`)**
   - Add private text notes or parse text-searchable lecture PDFs (`PdfParserService`), then ask subject-scoped questions.
   - Retrieves top passages locally with BM25 scoring (`RagEngine`), displays verifiable passage citations, rejects unsupported questions with a deterministic **No-Answer Gate**, and optionally synthesizes answers using your own **BYOK** key (Gemini, Groq, or local Ollama).
6. **Streamed Vault Backup, Preview & Replace/Merge Restore (`PortabilitySheet`)**
   - **1-Tap Notes & Slides-to-PDF (`PdfExportService`):** Export any subject's ordered slide sequence, images, study notes, OCR text, and attached documents into an offline `.pdf` study packet.
   - **Streamed `.zip` Vault Backup & Restore (`ZipBackupService`):** Streams all SQLite tables (including exam dates) and `app_vault/` media directly to disk (up to **750 MB ZIP / 1 GB uncompressed**), 1-tap auto-saves into Android `Downloads/ClassSnap/` via `MediaStore` + Share/Save-to-Drive button + `Last Backup` timestamp, shows a pre-restore preview (`Replace All` vs collision-safe `Merge`), and cleanly refreshes caches & OCR/timetable schedules (Keystore/Keychain secrets strictly excluded).

---

## Architecture (₹0 Backend, Local-First)

| Layer | Implementation | Responsibility |
|---|---|---|
| **Database & Search** | `sqflite` v3 + auto FTS5/LIKE fallback (`DbHelper`) | App-private `class_snap.db` storing subjects (with `exam_date`), timetable, slides, notes, RAG chunks, and chat history across all Android OEMs & iOS. |
| **Permissions & Alerts** | `permission_handler` + `flutter_local_notifications` | Guided Camera, Microphone, Local Storage/Photos, and weekly Timetable lecture reminder alerts on Android & iOS. |
| **Private Media Vault & Native Bridge** | `app_vault/` (`LocalFileService`), `VoiceAudioService` & `PlatformBridge` | Traversal-guarded storage (`subjects/sub_{id}/slides` & `audio`), `MediaStore` `Downloads/ClassSnap/` export, `FileProvider` sharing/APK installer, plus Web `blob:`/`data:` support. |
| **On-Device OCR, Editor & Search** | `google_mlkit_text_recognition` (`OcrQueueService`) + `SlideImageEditorSheet` | Background & on-demand OCR indexing into SQLite + pure `dart:ui` offline crop & 90° rotation. |
| **Local RAG Engine** | Pure-Dart BM25 + overlapping chunker (`RagEngine`) | Strictly subject-scoped passage retrieval across notes, PDFs, and slide OCR/notes with deterministic No-Answer Gate. |
| **Optional BYOK AI** | `flutter_secure_storage` + `ByokAiService` | User-supplied Gemini (`x-goog-api-key` header), Groq, or SSRF-guarded local Ollama inference. |
| **Portability** | `syncfusion_flutter_pdf` + streamed `archive` (`zip_stream_helper_io`) | Multi-page subject PDF generation (`PdfExportService`) and Zip-Slip/Zip-Bomb-safe streamed `.zip` export, preview & replace/merge restore. |
| **Release & Resumable Updater** | `AppUpdateService` (`crypto` + HTTP `Range`) + GitHub Actions | Semver checking, `.apk.sha256` integrity verification, resumable partial APK downloads, and native in-place installation. |

---

## Security & Privacy Guarantees

- **Zero Hardcoded Secrets & Zero Analytics:** All user notes, photos, and voice recordings stay strictly on-device. No analytics SDKs, crash trackers, or third-party cloud databases exist in the codebase.
- **Android & iOS OS Hardening:** [AndroidManifest.xml](android/app/src/main/AndroidManifest.xml) sets `android:allowBackup="false"`, [network_security_config.xml](android/app/src/main/res/xml/network_security_config.xml) blocks cleartext HTTP across public hosts while allowing loopback-only (`localhost`, `127.0.0.1`, `10.0.2.2`) local Ollama, and iOS [Info.plist](ios/Runner/Info.plist) sets `NSAllowsLocalNetworking` + `ITSAppUsesNonExemptEncryption = false`.
- **BYOK Isolation & SSRF Defenses:** API keys live strictly in Android Keystore / iOS Keychain via `flutter_secure_storage` and are never included in `.zip` backups (`includesByokSecrets: false`). `ByokAiService.validateOllamaUri` restricts cleartext `http://` to loopback / RFC1918 LAN IPs, Gemini keys travel strictly in the `x-goog-api-key` header, and XML prompt delimiters are escaped against injection.
- **Hardened PDF Ingestion:** `PdfParserService` verifies `%PDF-` magic bytes, caps input at 10 MB and 250 pages, and strips NUL/control bytes before indexing.
- **Hardened Streamed `.zip` Vault Restore (`ZipBackupService`):**
  - Blocks **Zip-Slip** attacks (rejects `..`, `\`, drive prefixes, absolute paths, NUL/control bytes, and symbolic/hard links).
  - Enforces **Zip-Bomb** ceilings (750 MB input cap, 15,000 max entries, 150 MB per file, 64 MB JSON ceiling, 1 GB running decompressed ceiling verified against actual streamed byte counts).
  - Validates `manifest.json`, `database.json` schemas (`v1–v3`), and foreign-key integrity before showing a pre-restore preview (`Replace All` vs collision-free ID-remapped `Merge`) and executing an atomic SQLite transaction.
- **Supply-Chain Verified Resumable Updates:** `AppUpdateService` restricts downloads strictly to `https://github.com/purshottamrakesh/Class-Snap/` and official GitHub release asset CDNs (`objects.githubusercontent.com`, `release-assets.githubusercontent.com`), validates verified redirects, checks `PK\x03\x04` ZIP headers + streaming SHA-256 checksums, and installs cleanly through `FileProvider` + canonical path sandbox checks in `MainActivity.kt`.

---

## Quick Start & Local Development

### Prerequisites
- Flutter SDK (`>=3.4.0 <4.0.0` Dart SDK; local SDK folder `./flutter/` supported)
- Chrome (for Web view), Android SDK (`minSdk 24`, `compileSdk 37`) / Java 17, or Xcode 15.3+ (iOS 15.0+)

### Run Static Analysis & Automated Tests
```bash
git clone https://github.com/purshottamrakesh/Class-Snap.git
cd Class-Snap
flutter pub get
flutter analyze --no-fatal-infos
flutter test
```

### Run Web View Locally
```powershell
# Windows PowerShell (with bundled SDK):
.\flutter\bin\flutter.bat run -d chrome --web-port 8080

# Standard PATH:
flutter run -d chrome --web-port 8080
```

### Build Release APK & iOS IPA Updates
- Push locally via Android SDK / Xcode:
  ```bash
  flutter build apk --release
  flutter build ios --release --no-codesign
  ```
- **Automated GitHub Releases:** [.github/workflows/release-apk.yml](.github/workflows/release-apk.yml) (mirrored in [docs/ci/release-apk.yml](docs/ci/release-apk.yml)) runs `flutter analyze`, `flutter test`, builds `Class-Snap-<tag>.apk` + `Class-Snap-<tag>-iOS-unsigned.ipa` + `.sha256` checksums on tag pushes (`v*`), and publishes them directly to GitHub Releases. Existing user installs will be notified cleanly in-app via `AppUpdateService`.
- Future release notes can optionally include `<!-- class_snap_meta:{"min_version":"1.2.0","required":false,"billing_available":true} -->` to trigger structured upgrade prompts safely without breaking older versions.

---

## Project Structure

```text
.github/workflows/release-apk.yml        # GitHub Actions CI: analyze, test, build & publish Android APK + iOS IPA
docs/
├── ci/release-apk.yml                   # Synchronized CI workflow copy
└── screenshots/                         # Showcase PNG screenshots (Dark, Light, Assistant, Portability)
ios/                                     # iPhone/iPad Runner (SwiftPM, Info.plist permissions, Audio & Files)
android/                                 # Android Runner (`FileProvider`, `REQUEST_INSTALL_PACKAGES`, `MainActivity` channel, ProGuard)
lib/
├── app.dart                             # GoRouter scale-slide navigation & persistent Dark/Light AnimatedTheme
├── main.dart                            # App entrypoint & notification initialization
├── core/
│   ├── database/
│   │   ├── db_helper.dart               # SQLite v3 + auto FTS5/LIKE search, atomic replace & collision-safe merge
│   │   └── models/                      # Subject (exam_date), SlideItem, NoteItem, NoteChunk, ChatMessage, TimetableSlot
│   ├── media/voice_audio_service.dart   # Cross-platform 5-min mic recording (Android/iOS .m4a + Web Opus/WAV)
│   ├── notifications/notification_service.dart # Weekly class lecture alerts & OS notification channels
│   ├── permissions/
│   │   ├── permission_service.dart      # Camera, Mic, Local Storage/Photos & Notifications permission guard
│   │   └── permissions_sheet.dart       # Guided mobile permission setup & Settings deep-link modal
│   ├── platform/platform_bridge.dart    # Android MethodChannel bridge (in-place APK install, Downloads, Share)
│   ├── storage/local_file_service.dart  # App-private app_vault/ manager with path-traversal protection
│   ├── study/study_streak_service.dart  # Offline daily study streak tracker across capture & revision actions
│   ├── updates/
│   │   ├── app_update_service.dart      # Semver checker, HTTP Range resumable APK downloader & SHA-256 verifier
│   │   └── app_update_sheet.dart        # Resumable download progress, permission prompt & one-tap APK installer
│   ├── widgets/vault_slide_image.dart   # Shared renderer for app_vault files, Web blobs & data URIs
│   └── theme/                           # Deep Midnight Dark & Daylight Light tokens, BentoGlowCard & motion
└── features/
    ├── dashboard/                       # Clean vault start, Exam Countdown badges, Streak, VaultSupportSheet & Dock
    ├── camera/                          # Photo-only camera (Single/Burst 3x, 3x-8x Zoom, Flip), batch import & edit
    ├── folder_detail/                   # Drag-to-reorder sequence, multi-select batch delete, multi-import & PDF export
    ├── portability/
    │   ├── services/
    │   │   ├── pdf_export_service.dart  # Offline notes & slides-to-PDF study packet generator
    │   │   ├── zip_backup_service.dart  # Streamed .zip backup, preview & Replace/Merge atomic restore
    │   │   └── zip_stream_helper_io.dart # Native disk-streamed ZIP reader/writer (750 MB / 1 GB caps)
    │   └── widgets/portability_sheet.dart # Bento modal sheet for PDF export, 1-tap Downloads backup & restore
    ├── slide_viewer/                    # PhotoViewGallery, OCR Text drawer (Copy/Edit/Re-run), Quick Share & Crop/Rotate
    ├── ocr/services/ocr_queue_service.dart # Background & on-demand ML Kit OCR queue into SQLite search
    ├── search/vault_search_screen.dart  # Instant offline slide search across topics, OCR & notes
    ├── timetable/                       # Weekly schedule CRUD, live Auto-Folder Matcher & class alert toggle
    ├── revision/revision_mode_screen.dart # Active-recall Exam Revision Mode with voice memos & clarity filter
    └── assistant/                       # Grounded On-Device RAG chat, PDF parser & encrypted BYOK settings
test/
├── rag_engine_test.dart                 # Chunking, subject scoping, No-Answer, SSRF, FTS/LIKE & Timetable tests
├── portability_test.dart                # PDF, Zip-Slip/Bomb, Range/SHA-256 Updater, Crop/Rotate, Streak & UI tests
└── widget_test.dart                     # Mobile/Desktop shells, Folder, Assistant, Timetable, Revision & Search
```

---

## License

Built for students, by [@purshottamrakesh](https://github.com/purshottamrakesh).
