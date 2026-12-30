# Class Snap `v1.4.0+8` — Security Hardening, Bug Fixes & Bento UX Plan

> **Canonical Workspace:** `C:\My Projects\Class Snap App` (GitHub: `https://github.com/purshottamrakesh/Class-Snap`)  
> **Baseline Commit:** `79bcb685f0206542b2fda4d76f2e221c30598b4d` (`v1.3.0+7` on `main`)  
> **Release Hold Rule:** **DO NOT commit, push, tag, or release an APK/IPA** until the user explicitly says to commit, push, and release after reviewing implementation and verification results.

---

## Agreed `/grill-me` Decisions (All Locked)

1. **Security Scope (Q1):** Full App Security Hardening (global crash screen, mask all raw DB/path/stack errors across UI & Android MethodChannel, least-privilege `FileProvider`, DB `subject_id` scoping, BYOK keyboard caching & rate-limit cooldown, safe Gemini JSON parsing, Web CSP, opt-in Salted SHA-256 PIN Lock with 5-attempt lockout, and Android `FLAG_SECURE` screen shield).
2. **Bugs & Update Pop-Up (Q2):** Fix all audited `v1.3.0` bugs (`allowMultiple: true` image import, math/Greek PDF symbols, `VaultSlideImage` flicker) **and** implement the mandatory `v1.4.0+` top-of-screen floating update pill & OS heads-up update notification from `.agents/rules/release-update-invariant.md`.
3. **Bento UI, Toggle Animations & Ergonomics (Q3):** Sliding-thumb animated segmented toggles, 3D Revision Flashcard Flip & mastery celebration glow, 3-mode clarity filter (`Original` / `Crisp Contrast` / `Dark Invert`), Slide Viewer bottom thumbnail scrubber strip, Dashboard subject sort chips (`Recent`, `Exam Soonest`, `Progress`), and Slide quick-tag chips (`Formula`, `Exam`, `Diagram`, `Code`, `Doubt`).
4. **App Lock, Screen Shield & Lecture Links (Q4):** Pure-Dart salted SHA-256 App PIN Lock (stored in `flutter_secure_storage`, zero extra native deps) + Android `FLAG_SECURE` privacy screen shield toggle + optional HTTPS-verified YouTube/Lecture link & timestamp (`source_url`) on slides.
5. **Trigger & Version Target (Q5):** Opt-in PIN Lock (off by default; locks on cold launch + `>60s` background return & guards Backup/BYOK once enabled) and target local unreleased version `1.4.0+8` with backward-compatible SQLite/backup schema `v4` (`v1`–`v3` `.zip` backups must still restore cleanly).

---

## Audit Matrix: 5 Security Prompts

| # | Security Prompt | Status in `v1.3.0+7` | Required Action in `v1.4.0+8` |
|---|---|---|---|
| 1 | API keys & secrets in frontend & Git history | No hardcoded secrets or `.jks`/`.keystore`/`key.properties` in code; BYOK stored in Keystore/Keychain (RAM-only on Web). | Disable keyboard cache/suggestions/autofill on BYOK key `TextField` (`lib/features/assistant/widgets/byok_settings_sheet.dart`). Add CSP meta tag to `web/index.html`. Run a Git-history secret scan via CLI (`git log -S` / grep for key patterns). |
| 2 | Sensitive data in logs, Sentry, or Google Analytics | Zero analytics, Sentry, or telemetry SDKs in `pubspec.yaml`. | Suppress raw framework exception dumps in release mode and replace raw `e.message` in `MainActivity.kt` `result.error(...)` calls with safe fixed messages. |
| 3 | Safe crash error (never DB name, file path, stack trace) + rate limiting | **Missing** global crash handler in `lib/main.dart`, and **12+ raw `$e` leaks** across UI screens. No sign-up/login/OTP exists. | Add `FlutterError.onError`, `PlatformDispatcher.instance.onError`, `ErrorWidget.builder` in `lib/main.dart` + central `SafeErrorFormatter` to scrub paths/DB names/SQL/stack traces across all listed screens. Add BYOK query cooldown throttling + 5-attempt exponential lockout on opt-in App PIN Lock. |
| 4 | Server-side price/discount/total & payment verification | **N/A** (₹0, zero checkout/billing backend). | Keep `billingAvailable = false`; document invariant that any future paid tier must verify store receipts server-side. |
| 5 | Ownership / IDOR checks on every ID | **N/A** (no multi-user backend). Local boundaries need tightening. | Restrict `android/app/src/main/res/xml/file_paths.xml` from root `path="."` to `cache-path` `updates/` & `shares/` only (stage shared copies into `cacheDir/shares/` in `MainActivity.kt`). Enforce `AND subject_id = ?` on SQLite slide mutations in `lib/core/database/db_helper.dart`. Guard empty Gemini `candidates` in `lib/features/assistant/services/byok_ai_service.dart`. |

---

## Detailed Implementation Checklist

### A. Security Hardening
- [ ] **Global Crash Boundary & `SafeErrorFormatter`:** Create `lib/core/security/safe_error_formatter.dart` (strips `/data/`, `C:\`, `.db`, `sqlite`, `package:`, stack traces, URLs) and wire `FlutterError.onError`, `PlatformDispatcher.instance.onError`, and a clean Bento `ErrorWidget.builder` in `lib/main.dart`.
- [ ] **Scrub raw `$e` strings from user-facing UI:**
  - `lib/features/dashboard/dashboard_screen.dart` (`Could not load vault`)
  - `lib/features/revision/revision_mode_screen.dart` (`Could not start Revision Mode`)
  - `lib/features/slide_viewer/slide_viewer_screen.dart` (`Error: $e`)
  - `lib/features/camera/camera_screen.dart` (camera error, save slide, image import, voice note error)
  - `lib/features/folder_detail/folder_detail_screen.dart` (import image, PDF export)
  - `lib/features/portability/widgets/portability_sheet.dart` (PDF export, backup export, restore blocked)
  - `lib/features/portability/services/zip_stream_helper_io.dart` (corrupted ZIP message)
  - `lib/features/assistant/notes_assistant_screen.dart` (PDF import failed)
  - `lib/features/slide_viewer/widgets/voice_note_bar.dart` (recording error snackbar)
  - `lib/features/slide_viewer/widgets/slide_image_editor_sheet.dart` (processing edit error)
  - `lib/core/updates/app_update_service.dart` (transfer/error messages)
- [ ] **Least-Privilege Android `FileProvider` & `FLAG_SECURE`:**
  - Restrict `android/app/src/main/res/xml/file_paths.xml` strictly to `<cache-path name="apk_updates" path="updates/" />` and `<cache-path name="shared_exports" path="shares/" />` (remove `<files-path path="." />` and `<external-files-path path="." />`).
  - Update `MainActivity.kt` `handleShareFile` to stage a temporary copy of any app-owned file into `cacheDir/shares/` (cleaning stale share files) before creating the `FileProvider` URI, replace raw `e.message` in `result.error(...)` with safe fixed strings, and add a `setSecureScreen(enabled: Boolean)` method toggling `WindowManager.LayoutParams.FLAG_SECURE` (exposed via `lib/core/platform/platform_bridge.dart`).
- [ ] **BYOK & Web CSP Hardening:**
  - In `lib/features/assistant/widgets/byok_settings_sheet.dart`: set `autocorrect: false`, `enableSuggestions: false`, and `autofillHints: const []` on the API key field.
  - In `lib/features/assistant/services/byok_ai_service.dart`: safely check `candidates != null && candidates.isNotEmpty`, `parts` non-empty, and add a lightweight per-session query cooldown throttle (`>= 1500ms`) so accidental rapid taps don't hammer quotas or LAN Ollama.
  - Add strict Content-Security-Policy `<meta http-equiv="Content-Security-Policy" ...>` in `web/index.html` compatible with Flutter Web CanvasKit/bootstrap, `blob:`, `data:`, and opt-in GitHub/BYOK HTTPS origins.
- [ ] **SQLite Scoping (`lib/core/database/db_helper.dart`):**
  - Enforce `WHERE id = ? AND subject_id = ?` in `updateSlide`, `deleteSlide`, and `deleteSlides` (keeping callers updated cleanly).
- [ ] **Opt-In Salted SHA-256 App PIN Lock:**
  - Create `lib/core/security/app_lock_service.dart` using `crypto` + random salt + multi-round SHA-256 stored in `flutter_secure_storage` (Android Keystore / iOS Keychain; RAM-only on Web).
  - Rate-limiting: 5 failed attempts trigger exponential cooldown (`30s` -> `60s` -> `300s`).
  - Off by default; once enabled in **Vault & Support**, lock on cold launch, after `>60s` background return (`WidgetsBindingObserver`), and before opening BYOK Settings or Backup/Restore.
  - Add clean **PIN Lock** + **Screenshot Shield (`FLAG_SECURE`)** controls inside `lib/features/dashboard/widgets/vault_support_sheet.dart`.

### B. Verified Bug Fixes & Schema `v4`
- [ ] **Batch Multi-Image Picker:** Add `allowMultiple: true` in `FilePicker.pickFiles(type: FileType.image, allowMultiple: true)` inside both `lib/features/camera/camera_screen.dart` (`_importPhotoFromFiles`) and `lib/features/folder_detail/folder_detail_screen.dart` (`_importPhotoFromGallery`), looping cleanly over all picked files.
- [ ] **Math & Greek Symbols in PDF Export:** Extend `PdfExportService.pdfSafeText` (`lib/features/portability/services/pdf_export_service.dart`) to transliterate common math/Greek symbols (`π -> pi`, `α -> alpha`, `β -> beta`, `θ -> theta`, `Δ -> Delta`, `∑ -> sum`, `√ -> sqrt`, `± -> +/-`, `× -> x`, `÷ -> /`, `∞ -> inf`, etc.) instead of blanking them to `' '`.
- [ ] **Stop Thumbnail Flicker:** Memoize resolved vault `File` lookup (or cache resolved `vaultDirectory.path` synchronously once initialized) in `lib/core/widgets/vault_slide_image.dart` and `lib/core/storage/local_file_service.dart`.
- [ ] **SQLite & Backup Schema `v4` (Backward Compatible):**
  - Bump `DbHelper._dbVersion = 4` and `ZipBackupService.supportedSchemaVersion = 4`.
  - Add `tags TEXT DEFAULT ''` and `source_url TEXT DEFAULT ''` on `slides` (`ALTER TABLE` safe migration in `_open`/`onUpgrade`/`onOpen`).
  - Validate `tags` (allowlisted/length-capped) and `source_url` (strictly `https://` optional URL, empty allowed) in `ZipBackupService.validateDatabasePayload`, defaulting missing fields in `v1`–`v3` backups to `''`.

### C. Top-of-Screen Update Pop-Up (Rule #4 Mandatory Requirement)
- [ ] In `lib/core/notifications/notification_service.dart`: create high-priority Android channel `class_snap_updates` (`Importance.max`, payload `'app_update'`), expose `ValueNotifier<bool> openUpdateRequested`, and add `showUpdateAvailableNotification(AppReleaseInfo release)` deduplicated per tag.
- [ ] In `lib/app.dart`: mount an animated floating top-of-screen `FrostedGlassPill` overlay inside `SafeArea` above routes whenever `AppUpdateService.instance.latestResult` reports a newer release (`"Update <tag> is available · Tap to update"`), with dismiss-for-session and tap opening `AppUpdateSheet`. Wire `openUpdateRequested` listener cleanly.

### D. Aesthetic Bento UI, Toggle Animations & Study Utilities
- [ ] **Animated Sliding Segmented Pill Toggle:** Create a reusable `AnimatedSlidingSegment` widget (spring/cubic sliding thumb) and adopt it in `FolderDetailScreen` (List/Grid), `CameraScreen` (`SINGLE`/`BURST 3x`), `SlideViewerScreen` (`Notes & Voice`/`OCR Text`), and `NotesAssistantScreen` (`Ask Notes`/`Notes & PDFs`).
- [ ] **3D Revision Flashcard Flip & Mastery Celebration:** Add smooth 3D `Matrix4` Y-axis card flip in `lib/features/revision/revision_mode_screen.dart` (front = slide image recall, back = topic + note + OCR + voice memo) plus subtle celebratory glow when a subject queue hits 100% Mastered.
- [ ] **3-Mode Clarity Filter & Bottom Thumbnail Scrubber:** Replace the boolean clarity toggle in `lib/features/slide_viewer/slide_viewer_screen.dart` (and `revision_mode_screen.dart`) with `Original` / `Crisp Contrast` / `Dark Invert` (color matrix), plus a compact horizontal thumbnail scrubber strip to jump directly to any slide.
- [ ] **Dashboard Subject Sort Chips:** Add `Recent`, `Exam Soonest`, and `Progress` sort chips above the Bento Subject Grid in `lib/features/dashboard/dashboard_screen.dart`.
- [ ] **Slide Quick-Tag Chips & YouTube/Lecture Timestamp Link:** Add optional quick tags (`Formula`, `Exam`, `Diagram`, `Code`, `Doubt`) and optional HTTPS-verified YouTube/Lecture link + timestamp (`mm:ss` helper) in `CaptureDetailsSheet` (`camera_screen.dart`), `_EditTopicNoteDialog` (`slide_viewer_screen.dart`), and filter pills inside `FolderDetailScreen`.

### E. Version Prep & Verification Gate (NO RELEASE YET)
- [ ] Update `pubspec.yaml` (`version: 1.4.0+8`), `AppUpdateService.currentVersion = '1.4.0'`, `AppUpdateService.currentBuild = 8` (do **not** tag/push/release APK until user says so).
- [ ] Add unit & widget tests covering: `SafeErrorFormatter`, `AppLockService` salted PIN + 5-attempt lockout, `PdfExportService` math symbol transliteration, `ZipBackupService` schema `v4` & `v1`–`v3` backward compat, `ByokAiService` empty Gemini response + cooldown, `DbHelper` subject-scoped slide deletion, `AnimatedSlidingSegment`, 3-mode clarity filter, 3D flip, and top update pill.
- [ ] Run in `C:\My Projects\Class Snap App`:
  - Git history secret scan (`git log -p` / grep for API key prefixes, `.jks`, `key.properties`)
  - `.\flutter\bin\flutter.bat analyze --no-fatal-infos`
  - `.\flutter\bin\flutter.bat test`
  - `.\flutter\bin\flutter.bat build web --no-wasm-dry-run`
  - SonarQube (`sonar-analyze`) on modified/new files (if logged in/configured)
  - Accessibility pass via `flutter_a11y_agent` subagent on the updated UI widgets
- [ ] **Stop and wait for user approval before any `git commit`, `git push`, tag, or GitHub APK/IPA release.**
