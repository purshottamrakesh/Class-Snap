package com.example.class_snap

import android.content.ClipData
import android.content.ContentValues
import android.content.Intent
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.Settings
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.example.class_snap/platform"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "canRequestPackageInstalls" -> {
                        val allowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            packageManager.canRequestPackageInstalls()
                        } else {
                            true
                        }
                        result.success(allowed)
                    }

                    "openInstallUnknownAppsSettings" -> {
                        try {
                            openUnknownSourcesSettings()
                            result.success(true)
                        } catch (_: Exception) {
                            result.error("SETTINGS_ERROR", "Unable to open install settings.", null)
                        }
                    }

                    "setSecureScreen" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        runOnUiThread {
                            if (enabled) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                            }
                            result.success(true)
                        }
                    }

                    "installApk" -> handleInstallApk(call, result)
                    "saveFileToDownloads" -> handleSaveFileToDownloads(call, result)
                    "shareFile" -> handleShareFile(call, result)
                    else -> result.notImplemented()
                }
            }
    }

    private fun resolveAppOwnedFile(rawPath: String?): File? {
        if (rawPath.isNullOrBlank()) return null
        val candidate = File(rawPath).canonicalFile
        val allowedRoots = listOfNotNull(
            filesDir?.canonicalFile,
            cacheDir?.canonicalFile,
            externalCacheDir?.canonicalFile,
            getExternalFilesDir(null)?.canonicalFile
        )
        val withinApp = allowedRoots.any { root ->
            val rootPath = root.path
            val candPath = candidate.path
            candPath == rootPath || candPath.startsWith("$rootPath${File.separator}")
        }
        return if (withinApp && candidate.exists() && candidate.isFile) candidate else null
    }

    private fun openUnknownSourcesSettings() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val intent = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:$packageName")
            ).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
        }
    }

    private fun handleInstallApk(call: MethodCall, result: MethodChannel.Result) {
        val rawPath = call.argument<String>("path")
        val openSettingsIfNeeded = call.argument<Boolean>("openSettingsIfNeeded") ?: true
        val apkFile = resolveAppOwnedFile(rawPath)
        val updatesRoot = File(cacheDir, "updates").canonicalFile
        val inUpdatesDir = apkFile != null &&
            apkFile.canonicalFile.path.startsWith("${updatesRoot.path}${File.separator}")
        if (apkFile == null || !inUpdatesDir || apkFile.length() <= 0L) {
            result.error("INVALID_APK", "Verified APK file was not found in app update storage.", null)
            return
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !packageManager.canRequestPackageInstalls()
        ) {
            if (openSettingsIfNeeded) {
                openUnknownSourcesSettings()
            }
            result.success("needs_permission")
            return
        }

        try {
            val uri = FileProvider.getUriForFile(
                this,
                "$packageName.fileprovider",
                apkFile
            )
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            result.success("launched")
        } catch (_: Exception) {
            result.error("INSTALL_FAILED", "Unable to launch package installer.", null)
        }
    }

    private fun handleSaveFileToDownloads(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        val rawFileName = call.argument<String>("fileName") ?: "class_snap_export.zip"
        val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
        val rawSubFolder = call.argument<String>("subFolder") ?: "ClassSnap"

        val sourceFile = resolveAppOwnedFile(sourcePath)
        if (sourceFile == null) {
            result.error("SOURCE_MISSING", "Export file missing from app cache.", null)
            return
        }

        val safeFileName = File(rawFileName).name
            .replace(Regex("[\\\\/:*?\"<>|\\x00-\\x1F]"), "_")
            .ifBlank { "class_snap_export.zip" }
        val safeSubFolder = rawSubFolder
            .replace(Regex("[^a-zA-Z0-9_-]"), "")
            .ifBlank { "ClassSnap" }

        Thread {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    val relativeDir = "${Environment.DIRECTORY_DOWNLOADS}/$safeSubFolder"
                    val values = ContentValues().apply {
                        put(MediaStore.MediaColumns.DISPLAY_NAME, safeFileName)
                        put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                        put(MediaStore.MediaColumns.RELATIVE_PATH, relativeDir)
                        put(MediaStore.MediaColumns.IS_PENDING, 1)
                    }
                    val uri = contentResolver.insert(
                        MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                        values
                    ) ?: throw IOException("MediaStore rejected Downloads insert.")

                    try {
                        contentResolver.openOutputStream(uri)?.use { out ->
                            sourceFile.inputStream().use { input ->
                                input.copyTo(out, bufferSize = 64 * 1024)
                            }
                        } ?: throw IOException("Could not open Downloads output stream.")

                        val ready = ContentValues().apply {
                            put(MediaStore.MediaColumns.IS_PENDING, 0)
                        }
                        contentResolver.update(uri, ready, null, null)
                    } catch (err: Exception) {
                        try {
                            contentResolver.delete(uri, null, null)
                        } catch (_: Exception) {}
                        throw err
                    }

                    runOnUiThread {
                        result.success(
                            mapOf(
                                "uri" to uri.toString(),
                                "displayPath" to "Downloads/$safeSubFolder/$safeFileName"
                            )
                        )
                    }
                } else {
                    @Suppress("DEPRECATION")
                    val downloadsDir = Environment.getExternalStoragePublicDirectory(
                        Environment.DIRECTORY_DOWNLOADS
                    )
                    val targetDir = File(downloadsDir, safeSubFolder)
                    if (!targetDir.exists() && !targetDir.mkdirs()) {
                        throw IOException("Could not create Downloads/$safeSubFolder folder.")
                    }
                    val destFile = resolveUniqueFile(targetDir, safeFileName)
                    sourceFile.inputStream().use { input ->
                        destFile.outputStream().use { out ->
                            input.copyTo(out, bufferSize = 64 * 1024)
                        }
                    }
                    MediaScannerConnection.scanFile(
                        applicationContext,
                        arrayOf(destFile.absolutePath),
                        arrayOf(mimeType),
                        null
                    )
                    runOnUiThread {
                        result.success(
                            mapOf(
                                "uri" to Uri.fromFile(destFile).toString(),
                                "displayPath" to "Downloads/$safeSubFolder/${destFile.name}"
                            )
                        )
                    }
                }
            } catch (_: Exception) {
                runOnUiThread {
                    result.error(
                        "SAVE_DOWNLOADS_FAILED",
                        "Unable to save file to Downloads. Please check storage space and try again.",
                        null
                    )
                }
            }
        }.start()
    }

    private fun resolveUniqueFile(dir: File, fileName: String): File {
        var candidate = File(dir, fileName)
        if (!candidate.exists()) return candidate
        val dot = fileName.lastIndexOf('.')
        val stem = if (dot > 0) fileName.substring(0, dot) else fileName
        val ext = if (dot > 0) fileName.substring(dot) else ""
        var i = 1
        while (candidate.exists() && i < 1000) {
            candidate = File(dir, "${stem}_$i$ext")
            i++
        }
        return candidate
    }

    private fun stageFileForSharing(sourceFile: File): File {
        val sharesDir = File(cacheDir, "shares")
        if (!sharesDir.exists()) {
            sharesDir.mkdirs()
        }
        val cutoff = System.currentTimeMillis() - (60L * 60L * 1000L)
        sharesDir.listFiles()?.forEach { old ->
            if (old.isFile && old.lastModified() < cutoff) {
                try {
                    old.delete()
                } catch (_: Exception) {}
            }
        }
        val safeName = sourceFile.name
            .replace(Regex("[\\\\/:*?\"<>|\\x00-\\x1F]"), "_")
            .ifBlank { "shared_export" }
        val staged = File(sharesDir, "${System.currentTimeMillis()}_$safeName")
        sourceFile.inputStream().use { input ->
            staged.outputStream().use { out ->
                input.copyTo(out, bufferSize = 64 * 1024)
            }
        }
        return staged
    }

    private fun handleShareFile(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        val mimeType = call.argument<String>("mimeType") ?: "*/*"
        val title = call.argument<String>("title") ?: "Share"
        val text = call.argument<String>("text")

        val file = resolveAppOwnedFile(path)
        if (file == null) {
            result.error("FILE_MISSING", "Share file not found in app storage.", null)
            return
        }

        try {
            val stagedFile = stageFileForSharing(file)
            val uri = FileProvider.getUriForFile(
                this,
                "$packageName.fileprovider",
                stagedFile
            )
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = mimeType
                putExtra(Intent.EXTRA_STREAM, uri)
                if (!text.isNullOrBlank()) {
                    putExtra(Intent.EXTRA_TEXT, text)
                }
                clipData = ClipData.newRawUri("", uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            val chooser = Intent.createChooser(intent, title).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(chooser)
            result.success(true)
        } catch (_: Exception) {
            result.error("SHARE_FAILED", "Unable to share file right now.", null)
        }
    }
}
