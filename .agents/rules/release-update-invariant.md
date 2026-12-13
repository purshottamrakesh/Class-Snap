---
description: Enforce end-to-end app, GitHub repo, release binary, persistent signing, and zero-data-loss in-app update sync on every Class Snap update.
---

# Release & In-App Update Integrity Rule

Whenever modifying Class Snap features, fixes, or user-facing behavior, follow these invariants before reporting completion:

1. **Canonical Workspace Folder (`Class Snap App`):**
   - Always read, edit, build, test, and run Git commands inside `C:\My Projects\Class Snap App` (GitHub repo `https://github.com/purshottamrakesh/Class-Snap`). Never write files to or recreate the old `C:\My Projects\Digi-Notes App` directory.

2. **Full Pipeline Sync (App + Repo + Docs + Release):**
   - Bump `version` in `pubspec.yaml`, `AppUpdateService.currentVersion` / `currentBuild`, `docs/ci/release-apk.yml` default tag, and `README.md` release links consistently.
   - Commit cleanly on `main`, push `origin main`, push tag `vX.Y.Z`, and wait for GitHub Actions CI (`Android APK` + `iOS IPA`) plus live GitHub Release asset verification.

3. **Persistent Signing for Zero Data Loss on Updates:**
   - Never release CI Android APKs signed with ephemeral `debug` keys; always sign release builds with the persistent release keystore stored in GitHub Actions Secrets (`ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`) so existing users upgrade in-place without package conflicts or losing `app_vault/` slides, voice memos, or SQLite data.
   - Never commit `.jks`, `.keystore`, or `key.properties` files into Git.

4. **Live In-App Update Pop-Up, Top Screen Notification & Safe Upgrade Path:**
   - Preserve cold-launch and `AppLifecycleState.resumed` update checks (`AppUpdateService` + `DashboardScreen`), reactive update banner visibility, and offline-safe failure handling so users on older versions automatically see the update prompt and download path cleanly.
   - **Mandatory Plan for Future Releases (`v1.4.0+` onward — saved user requirement):**
     - Whenever a newer release is detected (`AppUpdateService.instance.checkOncePerSession` / resume check, respecting the user's update-check opt-out and deduplicating per tag), **always trigger a top-of-screen pop-up notification ("Update is available — Tap to update")** that opens `AppUpdateSheet` immediately on tap so users can update right away:
       1. **OS Heads-Up Banner Notification (`NotificationService`):** Create an `Importance.max` / high-priority notification channel (`class_snap_updates`) with payload `'app_update'` and wire an `openUpdateRequested` listener from notification tap directly to `AppUpdateSheet.show(...)`.
       2. **In-App Floating Top Pop-Up Pill (`app.dart` root overlay):** Display an interactive animated top-of-screen `FrostedGlassPill` overlay inside `SafeArea` across screens whenever a newer release is ready (`"Update <tag> is available · Tap to update"`), where tapping opens `AppUpdateSheet` for one-tap resumable APK download & install.
   - Populate structured GitHub Release notes (`<!-- class_snap_meta:... -->`) on every release tag and clearly warn + link `Backup Vault (.zip)` before any breaking transition.

5. **Verification Gate:**
   - Re-run `flutter analyze --no-fatal-infos`, `flutter test`, and verify live `gh release view vX.Y.Z` assets after CI completes.
