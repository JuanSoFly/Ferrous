package com.juansofly.ferrous

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.StatFs
import android.os.SystemClock
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.util.Log
import android.view.WindowManager
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.FilterOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.lang.ref.WeakReference
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.zip.Deflater
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream

/**
 * Native Android zero-temporary-storage streaming backup & restore engine.
 *
 * - Exports directly into a user-selected SAF destination (`ACTION_CREATE_DOCUMENT`)
 *   through a fixed 256 KB reusable RAM buffer with zero temp staging.
 * - Writes `manifest.json` as ZIP Entry #1 (DEFLATED) so inspecting multi-GB
 *   backups reads only Entry #1 in <10 ms.
 * - Compresses `.txt` books with `BEST_SPEED`, then switches once to
 *   `Deflater.NO_COMPRESSION` (DEFLATE stored blocks, single-pass with data
 *   descriptors) for covers and already-compressed binary books.
 * - Restores in a single streaming pass directly into `filesDir/books` and
 *   `coversDir` using per-file `.restore_tmp` atomic renames and O(1) directory
 *   renames for Replace-mode rollback safety.
 */
class BackupHandler(
    appContext: Context,
    private val currentActivityProvider: () -> Activity?,
) {
    private val appContext: Context = appContext.applicationContext

    @Volatile
    var isPickerInFlight: Boolean = false
        private set

    companion object {
        private const val TAG = "BackupHandler"
        const val CHANNEL = "com.juansofly.ferrous/backup"
        const val PROGRESS_CHANNEL = "com.juansofly.ferrous/backup_progress"
        const val REQUEST_CODE_CREATE_BACKUP = 1003
        const val REQUEST_CODE_OPEN_BACKUP = 1004

        private const val BOOKS_DIR = "books"
        private const val BUFFER_SIZE = 256 * 1024
        private const val INSPECT_BUFFER_SIZE = 64 * 1024
        private const val MAX_MANIFEST_BYTES = 50L * 1024L * 1024L
        private const val PROGRESS_EMIT_INTERVAL_MS = 100L
        private const val RESTORE_TMP_SUFFIX = ".restore_tmp"
        private const val OLD_BOOKS_PREFIX = "books_old_"
        private const val OLD_COVERS_PREFIX = "covers_old_"
    }

    private data class ExportEntrySpec(
        val archivePath: String,
        val bookId: String?,
        val displayName: String,
        val sourcePath: String?,
        val sourceUri: String?,
        val isCompressible: Boolean,
        val expectedBytes: Long,
        val isCover: Boolean,
    )

    private data class RestoreTransaction(
        val token: String,
        val mode: String,
        val booksDir: File,
        val coversDir: File,
        val oldBooksDir: File?,
        val oldCoversDir: File?,
        val createdFiles: MutableList<File> = mutableListOf(),
    )

    private class CountingOutputStream(out: OutputStream) : FilterOutputStream(out) {
        var bytesWritten: Long = 0L
            private set

        override fun write(b: Int) {
            out.write(b)
            bytesWritten += 1L
        }

        override fun write(b: ByteArray, off: Int, len: Int) {
            out.write(b, off, len)
            bytesWritten += len.toLong()
        }
    }

    private var pendingPickerResult: MethodChannel.Result? = null
    private var pendingPickerActivityRef: WeakReference<Activity>? = null
    private var pickerHostPaused: Boolean = false
    private var pendingSuggestedName: String = "ferrous-backup.ferrous"

    @Volatile
    private var progressSink: EventChannel.EventSink? = null

    private val cancelFlag = AtomicBoolean(false)
    private val operationActive = AtomicBoolean(false)
    private val pendingRestores = ConcurrentHashMap<String, RestoreTransaction>()
    private val scope = CoroutineScope(Dispatchers.Main + SupervisorJob())

    fun createProgressStreamHandler(): EventChannel.StreamHandler {
        return object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                progressSink = events
            }

            override fun onCancel(arguments: Any?) {
                progressSink = null
            }
        }
    }

    fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pickBackupSaveLocation" -> {
                val suggestedName = call.argument<String>("suggestedName")
                    ?.takeIf { it.isNotBlank() }
                    ?: "ferrous-backup.ferrous"
                openSaveLocationPicker(suggestedName, result)
            }

            "pickBackupFile" -> {
                openBackupFilePicker(result)
            }

            "exportBackup" -> {
                handleExportBackup(call, result)
            }

            "inspectBackup" -> {
                val srcUri = call.argument<String>("srcUri")
                if (srcUri.isNullOrBlank()) {
                    result.error("INVALID_ARGS", "srcUri is required", null)
                    return
                }
                scope.launch {
                    try {
                        val payload = inspectManifestOnly(Uri.parse(srcUri))
                        result.success(payload)
                    } catch (e: BackupNativeException) {
                        result.error(e.code, e.message, null)
                    } catch (e: Exception) {
                        result.error("INSPECT_ERROR", e.message ?: "Failed to inspect backup", null)
                    }
                }
            }

            "restoreBackup" -> {
                handleRestoreBackup(call, result)
            }

            "commitRestoreCleanup" -> {
                val token = call.argument<String>("restoreToken")
                if (token.isNullOrBlank()) {
                    result.success(true)
                    return
                }
                scope.launch(Dispatchers.IO) {
                    val tx = pendingRestores.remove(token)
                    if (tx != null) {
                        deleteDirectoryQuietly(tx.oldBooksDir)
                        deleteDirectoryQuietly(tx.oldCoversDir)
                    }
                    withContext(Dispatchers.Main) {
                        result.success(true)
                    }
                }
            }

            "rollbackRestore" -> {
                val token = call.argument<String>("restoreToken")
                if (token.isNullOrBlank()) {
                    result.success(true)
                    return
                }
                scope.launch(Dispatchers.IO) {
                    val tx = pendingRestores.remove(token)
                    if (tx != null) {
                        rollbackTransaction(tx)
                    }
                    withContext(Dispatchers.Main) {
                        result.success(true)
                    }
                }
            }

            "cancelActiveOperation" -> {
                cancel()
                result.success(true)
            }

            "getAvailableStorageBytes" -> {
                result.success(queryAvailableStorageBytes())
            }

            "getInternalBooksDirectoryPath" -> {
                val dir = File(appContext.filesDir, BOOKS_DIR)
                if (!dir.exists()) {
                    dir.mkdirs()
                }
                result.success(dir.absolutePath)
            }

            "cleanupInterruptedRestore" -> {
                val coversDirPath = call.argument<String>("coversDir")
                scope.launch(Dispatchers.IO) {
                    val cleaned = cleanupInterruptedRestore(coversDirPath)
                    withContext(Dispatchers.Main) {
                        result.success(cleaned)
                    }
                }
            }

            else -> result.notImplemented()
        }
    }

    fun cancel() {
        cancelFlag.set(true)
    }

    fun onHostActivityPaused(activity: Activity) {
        if (pendingPickerResult != null && pendingPickerActivityRef?.get() === activity) {
            pickerHostPaused = true
        }
    }

    fun onHostActivityDestroyed(activity: Activity, isChangingConfigurations: Boolean) {
        if (!isChangingConfigurations &&
            pendingPickerResult != null &&
            pendingPickerActivityRef?.get() === activity
        ) {
            val stale = pendingPickerResult
            pendingPickerResult = null
            pendingPickerActivityRef = null
            pickerHostPaused = false
            isPickerInFlight = false
            stale?.success(null)
        }
    }

    private fun cancelPendingPickerIfStale(resumedActivity: Activity? = null) {
        val stale = pendingPickerResult ?: return
        val launchingActivity = pendingPickerActivityRef?.get()
        val hostGone =
            launchingActivity == null || launchingActivity.isFinishing || launchingActivity.isDestroyed
        val differentHostResumed = resumedActivity != null && launchingActivity !== resumedActivity
        val sameHostResumedWithoutResult =
            resumedActivity != null && launchingActivity === resumedActivity && pickerHostPaused
        if (hostGone || differentHostResumed || sameHostResumedWithoutResult) {
            pendingPickerResult = null
            pendingPickerActivityRef = null
            pickerHostPaused = false
            isPickerInFlight = false
            stale.success(null)
        }
    }

    fun clearPickerInFlightIfIdle(resumedActivity: Activity? = null) {
        cancelPendingPickerIfStale(resumedActivity)
        if (pendingPickerResult == null) {
            isPickerInFlight = false
        }
    }

    fun dispose() {
        cancelFlag.set(true)
        progressSink = null
        scope.cancel()
    }

    private fun openSaveLocationPicker(suggestedName: String, result: MethodChannel.Result) {
        cancelPendingPickerIfStale()
        if (pendingPickerResult != null) {
            result.error("PICKER_BUSY", "Another file picker is already active.", null)
            return
        }
        val activity = currentActivityProvider()
        if (activity == null || activity.isFinishing || activity.isDestroyed) {
            result.error("NO_ACTIVITY", "No active Activity available to open save picker.", null)
            return
        }

        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "application/octet-stream"
            putExtra(Intent.EXTRA_TITLE, suggestedName)
        }

        pendingPickerResult = result
        pendingPickerActivityRef = WeakReference(activity)
        pickerHostPaused = false
        pendingSuggestedName = suggestedName
        isPickerInFlight = true

        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, REQUEST_CODE_CREATE_BACKUP)
        } catch (e: Exception) {
            isPickerInFlight = false
            pendingPickerResult = null
            pendingPickerActivityRef = null
            pickerHostPaused = false
            result.error("PICKER_ERROR", "Unable to launch save location picker: ${e.message}", null)
        }
    }

    private fun openBackupFilePicker(result: MethodChannel.Result) {
        cancelPendingPickerIfStale()
        if (pendingPickerResult != null) {
            result.error("PICKER_BUSY", "Another file picker is already active.", null)
            return
        }
        val activity = currentActivityProvider()
        if (activity == null || activity.isFinishing || activity.isDestroyed) {
            result.error("NO_ACTIVITY", "No active Activity available to open backup picker.", null)
            return
        }

        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
        }

        pendingPickerResult = result
        pendingPickerActivityRef = WeakReference(activity)
        pickerHostPaused = false
        isPickerInFlight = true

        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, REQUEST_CODE_OPEN_BACKUP)
        } catch (e: Exception) {
            isPickerInFlight = false
            pendingPickerResult = null
            pendingPickerActivityRef = null
            pickerHostPaused = false
            result.error("PICKER_ERROR", "Unable to launch backup picker: ${e.message}", null)
        }
    }

    fun handleActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != REQUEST_CODE_CREATE_BACKUP && requestCode != REQUEST_CODE_OPEN_BACKUP) {
            return
        }

        isPickerInFlight = false
        pickerHostPaused = false
        pendingPickerActivityRef = null
        val result = pendingPickerResult
        val suggested = pendingSuggestedName
        pendingPickerResult = null

        if (result == null) return

        if (resultCode != Activity.RESULT_OK || data == null || data.data == null) {
            result.success(null)
            return
        }

        val uri = data.data!!
        val meta = queryUriMetadata(uri)
        val displayName = meta.first?.takeIf { it.isNotBlank() }
            ?: if (requestCode == REQUEST_CODE_CREATE_BACKUP) suggested else "backup.ferrous"

        if (requestCode == REQUEST_CODE_CREATE_BACKUP) {
            result.success(
                mapOf(
                    "uri" to uri.toString(),
                    "displayName" to displayName,
                ),
            )
        } else {
            result.success(
                mapOf(
                    "uri" to uri.toString(),
                    "displayName" to displayName,
                    "size" to (meta.second ?: 0L),
                ),
            )
        }
    }

    private fun handleExportBackup(call: MethodCall, result: MethodChannel.Result) {
        val destUriString = call.argument<String>("destUri")
        val manifestJson = call.argument<String>("manifestJson")
        val rawEntries = call.argument<List<*>>("entries")
            ?.filterIsInstance<Map<*, *>>()
            ?: emptyList()

        if (destUriString.isNullOrBlank() || manifestJson == null) {
            result.error("INVALID_ARGS", "destUri and manifestJson are required", null)
            return
        }

        if (!operationActive.compareAndSet(false, true)) {
            result.error("OPERATION_IN_PROGRESS", "Another backup or restore is already running.", null)
            return
        }
        cancelFlag.set(false)

        val entries = rawEntries.mapNotNull { raw ->
            val archivePath = (raw["archivePath"] as? String)?.trim() ?: return@mapNotNull null
            ExportEntrySpec(
                archivePath = archivePath,
                bookId = raw["bookId"] as? String,
                displayName = (raw["displayName"] as? String) ?: archivePath,
                sourcePath = raw["sourcePath"] as? String,
                sourceUri = raw["sourceUri"] as? String,
                isCompressible = (raw["isCompressible"] as? Boolean) ?: false,
                expectedBytes = (raw["expectedBytes"] as? Number)?.toLong() ?: 0L,
                isCover = (raw["isCover"] as? Boolean) ?: false,
            )
        }

        scope.launch {
            setKeepScreenOn(true)
            try {
                val summary = exportStreaming(
                    destUri = Uri.parse(destUriString),
                    manifestJson = manifestJson,
                    entries = entries,
                )
                result.success(summary)
            } catch (_: CancellationException) {
                result.error("CANCELLED", "Backup export cancelled.", null)
            } catch (e: BackupNativeException) {
                result.error(e.code, e.message, null)
            } catch (e: Exception) {
                Log.e(TAG, "exportBackup failed", e)
                result.error("EXPORT_ERROR", e.message ?: "Backup export failed.", null)
            } finally {
                setKeepScreenOn(false)
                operationActive.set(false)
            }
        }
    }

    private suspend fun exportStreaming(
        destUri: Uri,
        manifestJson: String,
        entries: List<ExportEntrySpec>,
    ): Map<String, Any> = withContext(Dispatchers.IO) {
        val manifestBytes = manifestJson.toByteArray(Charsets.UTF_8)
        val totalBytes = manifestBytes.size.toLong() + entries.sumOf { it.expectedBytes.coerceAtLeast(0L) }
        val totalItems = entries.size + 1

        val compressibleEntries = entries.filter { it.isCompressible }
        val storedEntries = entries.filter { !it.isCompressible }.sortedByDescending { it.isCover }

        val skippedFiles = mutableListOf<Map<String, Any?>>()
        var bundledBookFileCount = 0
        var coverCount = 0
        var bytesProcessed = 0L
        var itemsProcessed = 0
        val startElapsedMs = SystemClock.elapsedRealtime()
        var lastEmitMs = 0L

        val buffer = ByteArray(BUFFER_SIZE)
        var rawOut: OutputStream? = null
        var zos: ZipOutputStream? = null
        var succeeded = false

        fun maybeEmitProgress(phase: String, currentItemName: String, force: Boolean = false) {
            val now = SystemClock.elapsedRealtime()
            if (!force && now - lastEmitMs < PROGRESS_EMIT_INTERVAL_MS) return
            lastEmitMs = now
            val elapsedSec = ((now - startElapsedMs).coerceAtLeast(1L)) / 1000.0
            val speed = bytesProcessed / elapsedSec
            emitProgressEvent(
                phase = phase,
                bytesProcessed = bytesProcessed,
                totalBytes = totalBytes,
                itemsProcessed = itemsProcessed,
                totalItems = totalItems,
                currentItemName = currentItemName,
                bytesPerSecond = speed,
            )
        }

        fun checkCancelled() {
            if (cancelFlag.get()) {
                throw CancellationException("CANCELLED")
            }
        }

        fun streamSingleEntry(spec: ExportEntrySpec, zipOut: ZipOutputStream) {
            checkCancelled()
            if (!isValidArchiveEntryPath(spec.archivePath)) {
                skippedFiles.add(
                    mapOf(
                        "bookId" to spec.bookId,
                        "title" to spec.displayName,
                        "archivePath" to spec.archivePath,
                        "reason" to "Invalid archive entry path",
                    ),
                )
                itemsProcessed++
                maybeEmitProgress("streaming", spec.displayName, force = true)
                return
            }

            // Always open input stream BEFORE calling putNextEntry so a missing/revoked
            // linked SAF file can be skipped cleanly without corrupting the ZIP stream.
            val inputStream: InputStream? = try {
                openSourceInputStream(spec)
            } catch (e: Exception) {
                skippedFiles.add(
                    mapOf(
                        "bookId" to spec.bookId,
                        "title" to spec.displayName,
                        "archivePath" to spec.archivePath,
                        "reason" to (e.message ?: "Unable to open source file"),
                    ),
                )
                itemsProcessed++
                maybeEmitProgress("streaming", spec.displayName, force = true)
                return
            }

            if (inputStream == null) {
                skippedFiles.add(
                    mapOf(
                        "bookId" to spec.bookId,
                        "title" to spec.displayName,
                        "archivePath" to spec.archivePath,
                        "reason" to "Source file unavailable",
                    ),
                )
                itemsProcessed++
                maybeEmitProgress("streaming", spec.displayName, force = true)
                return
            }

            maybeEmitProgress("streaming", spec.displayName, force = true)
            inputStream.use { input ->
                zipOut.putNextEntry(ZipEntry(spec.archivePath))
                while (true) {
                    checkCancelled()
                    val read = input.read(buffer)
                    if (read <= 0) break
                    zipOut.write(buffer, 0, read)
                    bytesProcessed += read.toLong()
                    maybeEmitProgress("streaming", spec.displayName)
                }
                zipOut.closeEntry()
            }

            if (spec.isCover) {
                coverCount++
            } else {
                bundledBookFileCount++
            }
            itemsProcessed++
            maybeEmitProgress("streaming", spec.displayName, force = true)
        }

        try {
            checkCancelled()
            val openedOut = openDestinationOutputStream(destUri)
                ?: throw BackupNativeException("OUTPUT_OPEN_FAILED", "Could not open backup destination for writing.")
            rawOut = openedOut

            val counter = CountingOutputStream(openedOut)
            val bufferedOut = BufferedOutputStream(counter, BUFFER_SIZE)
            val zipOut = ZipOutputStream(bufferedOut)
            zos = zipOut

            // 1. Entry #1: manifest.json (DEFLATED)
            maybeEmitProgress("writing_manifest", "manifest.json", force = true)
            zipOut.setLevel(Deflater.DEFAULT_COMPRESSION)
            zipOut.putNextEntry(ZipEntry("manifest.json"))
            zipOut.write(manifestBytes)
            zipOut.closeEntry()
            bytesProcessed += manifestBytes.size.toLong()
            itemsProcessed++
            maybeEmitProgress("writing_manifest", "manifest.json", force = true)

            // 2. Compressible text books (.txt) with fast DEFLATE
            if (compressibleEntries.isNotEmpty()) {
                zipOut.setLevel(Deflater.BEST_SPEED)
                for (spec in compressibleEntries) {
                    streamSingleEntry(spec, zipOut)
                }
            }

            // 3. Switch ONCE to NO_COMPRESSION (DEFLATE stored blocks, single-pass) for covers & binary books
            if (storedEntries.isNotEmpty()) {
                zipOut.setLevel(Deflater.NO_COMPRESSION)
                for (spec in storedEntries) {
                    streamSingleEntry(spec, zipOut)
                }
            }

            checkCancelled()
            zipOut.finish()
            zipOut.flush()
            bufferedOut.flush()
            zipOut.close()
            zos = null
            rawOut = null
            succeeded = true

            mapOf(
                "bytesWritten" to counter.bytesWritten,
                "bundledBookFileCount" to bundledBookFileCount,
                "coverCount" to coverCount,
                "skippedFiles" to skippedFiles,
            )
        } catch (t: Throwable) {
            try {
                zos?.close()
            } catch (_: Exception) {
            }
            try {
                rawOut?.close()
            } catch (_: Exception) {
            }
            if (!succeeded) {
                deleteSafDocumentQuietly(destUri)
            }
            throw t
        }
    }

    private suspend fun inspectManifestOnly(srcUri: Uri): Map<String, Any?> = withContext(Dispatchers.IO) {
        val meta = queryUriMetadata(srcUri)
        val displayName = meta.first?.takeIf { it.isNotBlank() } ?: "backup.ferrous"
        val backupFileSize = meta.second ?: 0L

        val input = appContext.contentResolver.openInputStream(srcUri)
            ?: throw BackupNativeException("INPUT_OPEN_FAILED", "Unable to open the selected backup file.")

        var manifestJson: String? = null
        input.use { rawIn ->
            ZipInputStream(BufferedInputStream(rawIn, INSPECT_BUFFER_SIZE)).use { zis ->
                while (true) {
                    val entry = zis.nextEntry ?: break
                    if (entry.name == "manifest.json") {
                        manifestJson = readBoundedUtf8(zis, MAX_MANIFEST_BYTES)
                        break
                    }
                    zis.closeEntry()
                }
            }
        }

        val resolvedManifest = manifestJson
            ?: throw BackupNativeException(
                "MISSING_MANIFEST",
                "This file does not contain a Ferrous backup manifest.",
            )

        mapOf(
            "manifestJson" to resolvedManifest,
            "backupFileSize" to backupFileSize,
            "displayName" to displayName,
            "availableStorageBytes" to queryAvailableStorageBytes(),
        )
    }

    private fun handleRestoreBackup(call: MethodCall, result: MethodChannel.Result) {
        val srcUriString = call.argument<String>("srcUri")
        val mode = call.argument<String>("mode") ?: "merge"
        val booksDirPath = call.argument<String>("booksDir")
        val coversDirPath = call.argument<String>("coversDir")
        val bookTargetNames = toStringMap(call.argument<Map<*, *>>("bookTargetNames"))
        val bookEntryIds = toStringMap(call.argument<Map<*, *>>("bookEntryIds"))
        val coverEntryIds = toStringMap(call.argument<Map<*, *>>("coverEntryIds"))
        val skipBookEntries = (call.argument<List<*>>("skipBookEntries") ?: emptyList<Any>())
            .filterIsInstance<String>()
            .toSet()
        val totalExpectedBytes = (call.argument<Number>("totalExpectedBytes"))?.toLong() ?: 0L

        if (srcUriString.isNullOrBlank() || booksDirPath.isNullOrBlank() || coversDirPath.isNullOrBlank()) {
            result.error("INVALID_ARGS", "srcUri, booksDir, and coversDir are required", null)
            return
        }

        if (!operationActive.compareAndSet(false, true)) {
            result.error("OPERATION_IN_PROGRESS", "Another backup or restore is already running.", null)
            return
        }
        cancelFlag.set(false)

        scope.launch {
            setKeepScreenOn(true)
            try {
                val summary = restoreStreaming(
                    srcUri = Uri.parse(srcUriString),
                    mode = mode,
                    booksDirPath = booksDirPath,
                    coversDirPath = coversDirPath,
                    bookTargetNames = bookTargetNames,
                    bookEntryIds = bookEntryIds,
                    coverEntryIds = coverEntryIds,
                    skipBookEntries = skipBookEntries,
                    totalExpectedBytes = totalExpectedBytes,
                )
                result.success(summary)
            } catch (_: CancellationException) {
                result.error("CANCELLED", "Restore cancelled.", null)
            } catch (e: BackupNativeException) {
                result.error(e.code, e.message, null)
            } catch (e: Exception) {
                Log.e(TAG, "restoreBackup failed", e)
                result.error("RESTORE_ERROR", e.message ?: "Restore failed.", null)
            } finally {
                setKeepScreenOn(false)
                operationActive.set(false)
            }
        }
    }

    private suspend fun restoreStreaming(
        srcUri: Uri,
        mode: String,
        booksDirPath: String,
        coversDirPath: String,
        bookTargetNames: Map<String, String>,
        bookEntryIds: Map<String, String>,
        coverEntryIds: Map<String, String>,
        skipBookEntries: Set<String>,
        totalExpectedBytes: Long,
    ): Map<String, Any> = withContext(Dispatchers.IO) {
        val booksDir = File(booksDirPath)
        val coversDir = File(coversDirPath)
        val timestamp = System.currentTimeMillis()
        var oldBooksDir: File? = null
        var oldCoversDir: File? = null

        if (mode == "replace") {
            if (booksDir.exists() && booksDir.listFiles()?.isNotEmpty() == true) {
                val backupDir = File(booksDir.parentFile, "$OLD_BOOKS_PREFIX$timestamp")
                if (!booksDir.renameTo(backupDir)) {
                    throw BackupNativeException("RENAME_FAILED", "Could not stage existing books directory for safe replacement.")
                }
                oldBooksDir = backupDir
            }
            if (coversDir.exists() && coversDir.listFiles()?.isNotEmpty() == true) {
                val backupDir = File(coversDir.parentFile, "$OLD_COVERS_PREFIX$timestamp")
                if (!coversDir.renameTo(backupDir)) {
                    // Roll back books rename if covers rename failed
                    oldBooksDir?.let { it.renameTo(booksDir) }
                    throw BackupNativeException("RENAME_FAILED", "Could not stage existing covers directory for safe replacement.")
                }
                oldCoversDir = backupDir
            }
        }

        if (!booksDir.exists()) booksDir.mkdirs()
        if (!coversDir.exists()) coversDir.mkdirs()

        val booksCanonical = booksDir.canonicalPath
        val coversCanonical = coversDir.canonicalPath

        val token = UUID.randomUUID().toString()
        val tx = RestoreTransaction(
            token = token,
            mode = mode,
            booksDir = booksDir,
            coversDir = coversDir,
            oldBooksDir = oldBooksDir,
            oldCoversDir = oldCoversDir,
        )
        pendingRestores[token] = tx

        val extractedBooks = mutableMapOf<String, String>()
        val extractedBookSizes = mutableMapOf<String, Long>()
        val extractedCovers = mutableMapOf<String, String>()
        val totalItems = (bookEntryIds.size - skipBookEntries.size).coerceAtLeast(0) + coverEntryIds.size
        var bytesProcessed = 0L
        var itemsProcessed = 0
        val startElapsedMs = SystemClock.elapsedRealtime()
        var lastEmitMs = 0L
        val buffer = ByteArray(BUFFER_SIZE)

        fun maybeEmitProgress(currentName: String, force: Boolean = false) {
            val now = SystemClock.elapsedRealtime()
            if (!force && now - lastEmitMs < PROGRESS_EMIT_INTERVAL_MS) return
            lastEmitMs = now
            val elapsedSec = ((now - startElapsedMs).coerceAtLeast(1L)) / 1000.0
            val speed = bytesProcessed / elapsedSec
            emitProgressEvent(
                phase = "extracting",
                bytesProcessed = bytesProcessed,
                totalBytes = totalExpectedBytes,
                itemsProcessed = itemsProcessed,
                totalItems = totalItems,
                currentItemName = currentName,
                bytesPerSecond = speed,
            )
        }

        fun checkCancelled() {
            if (cancelFlag.get()) {
                throw CancellationException("CANCELLED")
            }
        }

        try {
            val rawIn = appContext.contentResolver.openInputStream(srcUri)
                ?: throw BackupNativeException("INPUT_OPEN_FAILED", "Unable to open the backup file for reading.")

            rawIn.use { stream ->
                ZipInputStream(BufferedInputStream(stream, BUFFER_SIZE)).use { zis ->
                    while (true) {
                        checkCancelled()
                        val entry = zis.nextEntry ?: break
                        if (entry.isDirectory) {
                            zis.closeEntry()
                            continue
                        }

                        val entryName = entry.name
                        if (!isValidArchiveEntryPath(entryName)) {
                            throw BackupNativeException(
                                "INVALID_ARCHIVE_ENTRY",
                                "Unsafe or unexpected path inside backup archive: $entryName",
                            )
                        }

                        if (entryName == "manifest.json" || skipBookEntries.contains(entryName)) {
                            zis.closeEntry()
                            continue
                        }

                        if (entryName.startsWith("books/")) {
                            val segment = entryName.removePrefix("books/")
                            val bookId = bookEntryIds[entryName] ?: segment.substringBeforeLast('.')
                            val desiredName = sanitizeSingleSegment(
                                bookTargetNames[entryName] ?: segment,
                                fallback = segment,
                            )
                            val finalFile = resolveUniqueTargetFile(booksDir, desiredName, bookId)
                            ensureChildPath(booksCanonical, finalFile)
                            val tmpFile = File(booksDir, "${finalFile.name}$RESTORE_TMP_SUFFIX")
                            ensureChildPath(booksCanonical, tmpFile)

                            val displayName = finalFile.name
                            maybeEmitProgress(displayName, force = true)
                            val written = extractEntryAtomic(
                                zis = zis,
                                tmpFile = tmpFile,
                                finalFile = finalFile,
                                buffer = buffer,
                                checkCancelled = ::checkCancelled,
                                onChunk = { chunk ->
                                    bytesProcessed += chunk
                                    maybeEmitProgress(displayName)
                                },
                            )
                            tx.createdFiles.add(finalFile)
                            extractedBooks[bookId] = finalFile.absolutePath
                            extractedBookSizes[bookId] = written
                            itemsProcessed++
                            maybeEmitProgress(displayName, force = true)
                        } else if (entryName.startsWith("covers/")) {
                            val segment = entryName.removePrefix("covers/")
                            val bookId = coverEntryIds[entryName] ?: segment.substringBeforeLast('.')
                            val safeCoverName = sanitizeSingleSegment("$bookId.png", fallback = segment)
                            val finalFile = File(coversDir, safeCoverName)
                            ensureChildPath(coversCanonical, finalFile)
                            val tmpFile = File(coversDir, "${finalFile.name}$RESTORE_TMP_SUFFIX")
                            ensureChildPath(coversCanonical, tmpFile)
                            val existedBefore = finalFile.exists()

                            extractEntryAtomic(
                                zis = zis,
                                tmpFile = tmpFile,
                                finalFile = finalFile,
                                buffer = buffer,
                                checkCancelled = ::checkCancelled,
                                onChunk = { chunk ->
                                    bytesProcessed += chunk
                                    maybeEmitProgress("Covers")
                                },
                            )
                            if (!existedBefore) {
                                tx.createdFiles.add(finalFile)
                            }
                            extractedCovers[bookId] = finalFile.absolutePath
                            itemsProcessed++
                            maybeEmitProgress("Covers")
                        }

                        zis.closeEntry()
                    }
                }
            }

            checkCancelled()

            mapOf(
                "restoreToken" to token,
                "extractedBooks" to extractedBooks,
                "extractedBookSizes" to extractedBookSizes,
                "extractedCovers" to extractedCovers,
            )
        } catch (t: Throwable) {
            pendingRestores.remove(token)
            rollbackTransaction(tx)
            throw t
        }
    }

    private fun extractEntryAtomic(
        zis: ZipInputStream,
        tmpFile: File,
        finalFile: File,
        buffer: ByteArray,
        checkCancelled: () -> Unit,
        onChunk: (Long) -> Unit,
    ): Long {
        var totalWritten = 0L
        try {
            if (tmpFile.exists()) {
                tmpFile.delete()
            }
            FileOutputStream(tmpFile).use { fos ->
                BufferedOutputStream(fos, BUFFER_SIZE).use { bos ->
                    while (true) {
                        checkCancelled()
                        val read = zis.read(buffer)
                        if (read <= 0) break
                        bos.write(buffer, 0, read)
                        totalWritten += read.toLong()
                        onChunk(read.toLong())
                    }
                    bos.flush()
                }
            }
            if (finalFile.exists()) {
                finalFile.delete()
            }
            if (!tmpFile.renameTo(finalFile)) {
                throw IOException("Failed to move restored file into place: ${finalFile.name}")
            }
            return totalWritten
        } catch (t: Throwable) {
            try {
                if (tmpFile.exists()) tmpFile.delete()
            } catch (_: Exception) {
            }
            throw t
        }
    }

    private fun rollbackTransaction(tx: RestoreTransaction) {
        for (file in tx.createdFiles) {
            try {
                if (file.exists()) file.delete()
            } catch (_: Exception) {
            }
        }
        cleanupTmpFilesInDir(tx.booksDir)
        cleanupTmpFilesInDir(tx.coversDir)

        if (tx.oldBooksDir != null && tx.oldBooksDir.exists()) {
            deleteDirectoryQuietly(tx.booksDir)
            tx.oldBooksDir.renameTo(tx.booksDir)
        }
        if (tx.oldCoversDir != null && tx.oldCoversDir.exists()) {
            deleteDirectoryQuietly(tx.coversDir)
            tx.oldCoversDir.renameTo(tx.coversDir)
        }
    }

    private fun cleanupInterruptedRestore(coversDirPath: String?): Int {
        var cleaned = 0
        val booksDir = File(appContext.filesDir, BOOKS_DIR)
        cleaned += cleanupTmpFilesInDir(booksDir)
        cleaned += recoverOrPruneOldDirs(appContext.filesDir, booksDir, OLD_BOOKS_PREFIX)

        if (!coversDirPath.isNullOrBlank()) {
            val coversDir = File(coversDirPath)
            cleaned += cleanupTmpFilesInDir(coversDir)
            coversDir.parentFile?.let { parent ->
                cleaned += recoverOrPruneOldDirs(parent, coversDir, OLD_COVERS_PREFIX)
            }
        }
        return cleaned
    }

    private fun cleanupTmpFilesInDir(dir: File): Int {
        if (!dir.exists() || !dir.isDirectory) return 0
        var count = 0
        dir.listFiles()?.forEach { file ->
            if (file.isFile && file.name.endsWith(RESTORE_TMP_SUFFIX)) {
                if (file.delete()) count++
            }
        }
        return count
    }

    private fun recoverOrPruneOldDirs(parent: File, targetDir: File, prefix: String): Int {
        if (!parent.exists() || !parent.isDirectory) return 0
        val oldDirs = parent.listFiles()
            ?.filter { it.isDirectory && it.name.startsWith(prefix) }
            ?.sortedByDescending { it.name }
            ?: return 0
        if (oldDirs.isEmpty()) return 0

        var actions = 0
        val targetIsEmpty = !targetDir.exists() || (targetDir.listFiles()?.isEmpty() ?: true)
        var startIndex = 0
        if (targetIsEmpty) {
            val newest = oldDirs.first()
            if (targetDir.exists()) {
                targetDir.delete()
            }
            if (newest.renameTo(targetDir)) {
                actions++
                startIndex = 1
            }
        }
        for (i in startIndex until oldDirs.size) {
            deleteDirectoryQuietly(oldDirs[i])
            actions++
        }
        return actions
    }

    private fun openDestinationOutputStream(destUri: Uri): OutputStream? {
        return try {
            appContext.contentResolver.openOutputStream(destUri, "wt")
        } catch (_: IllegalArgumentException) {
            appContext.contentResolver.openOutputStream(destUri, "w")
        } catch (_: UnsupportedOperationException) {
            appContext.contentResolver.openOutputStream(destUri, "w")
        }
    }

    private fun openSourceInputStream(spec: ExportEntrySpec): InputStream? {
        if (!spec.sourcePath.isNullOrBlank()) {
            val file = File(spec.sourcePath)
            if (file.exists() && file.isFile) {
                return FileInputStream(file)
            }
        }
        if (!spec.sourceUri.isNullOrBlank()) {
            return appContext.contentResolver.openInputStream(Uri.parse(spec.sourceUri))
        }
        return null
    }

    private fun readBoundedUtf8(input: InputStream, maxBytes: Long): String {
        val baos = ByteArrayOutputStream()
        val buf = ByteArray(16 * 1024)
        var total = 0L
        while (true) {
            val read = input.read(buf)
            if (read <= 0) break
            total += read.toLong()
            if (total > maxBytes) {
                throw BackupNativeException(
                    "MANIFEST_TOO_LARGE",
                    "Backup manifest exceeds the 50 MB safety limit.",
                )
            }
            baos.write(buf, 0, read)
        }
        return baos.toString(Charsets.UTF_8.name())
    }

    private fun isValidArchiveEntryPath(entryPath: String): Boolean {
        if (entryPath == "manifest.json") return true
        if (entryPath.contains('\\') || entryPath.contains("..")) return false
        if (entryPath.startsWith('/') || entryPath.endsWith('/')) return false

        val parts = entryPath.split('/')
        if (parts.size != 2) return false
        val folder = parts[0]
        val fileName = parts[1]
        if (folder != "books" && folder != "covers") return false
        if (fileName.isEmpty() || fileName == "." || fileName == "..") return false
        return true
    }

    private fun sanitizeSingleSegment(name: String, fallback: String): String {
        val cleaned = name
            .substringAfterLast('/')
            .substringAfterLast('\\')
            .replace(Regex("[\\x00-\\x1F\\\\/:*?\"<>|]"), "_")
            .replace("..", "_")
            .trim()
            .trimStart('.')
        return cleaned.ifEmpty {
            fallback.replace(Regex("[\\x00-\\x1F\\\\/:*?\"<>|]"), "_").ifEmpty { "file" }
        }
    }

    private fun resolveUniqueTargetFile(dir: File, desiredName: String, bookId: String): File {
        val firstChoice = File(dir, desiredName)
        if (!firstChoice.exists()) return firstChoice

        val dot = desiredName.lastIndexOf('.')
        val base = if (dot > 0) desiredName.substring(0, dot) else desiredName
        val ext = if (dot > 0) desiredName.substring(dot) else ""
        val shortId = bookId.take(8).replace(Regex("[^a-zA-Z0-9_-]"), "")

        val withId = File(dir, "${base}_$shortId$ext")
        if (!withId.exists()) return withId

        var counter = 2
        while (true) {
            val candidate = File(dir, "${base}_${shortId}_$counter$ext")
            if (!candidate.exists()) return candidate
            counter++
        }
    }

    private fun ensureChildPath(rootCanonical: String, child: File) {
        val childCanonical = child.canonicalPath
        val prefix = if (rootCanonical.endsWith(File.separator)) rootCanonical else rootCanonical + File.separator
        if (!childCanonical.startsWith(prefix)) {
            throw BackupNativeException("INVALID_PATH", "Resolved path escapes target directory.")
        }
    }

    private fun toStringMap(raw: Map<*, *>?): Map<String, String> {
        if (raw == null) return emptyMap()
        val result = mutableMapOf<String, String>()
        for ((k, v) in raw) {
            if (k is String && v is String) {
                result[k] = v
            }
        }
        return result
    }

    private fun queryAvailableStorageBytes(): Long {
        return try {
            StatFs(appContext.filesDir.path).availableBytes
        } catch (_: Exception) {
            0L
        }
    }

    private fun queryUriMetadata(uri: Uri): Pair<String?, Long?> {
        var displayName: String? = null
        var size: Long? = null
        try {
            appContext.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIdx >= 0 && !cursor.isNull(nameIdx)) {
                        displayName = cursor.getString(nameIdx)
                    }
                    val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                        size = cursor.getLong(sizeIdx)
                    }
                }
            }
        } catch (_: Exception) {
        }
        return Pair(displayName, size)
    }

    private fun deleteSafDocumentQuietly(uri: Uri) {
        try {
            DocumentsContract.deleteDocument(appContext.contentResolver, uri)
        } catch (_: Exception) {
        }
    }

    private fun deleteDirectoryQuietly(dir: File?) {
        if (dir == null || !dir.exists()) return
        try {
            dir.deleteRecursively()
        } catch (_: Exception) {
        }
    }

    private fun emitProgressEvent(
        phase: String,
        bytesProcessed: Long,
        totalBytes: Long,
        itemsProcessed: Int,
        totalItems: Int,
        currentItemName: String,
        bytesPerSecond: Double,
    ) {
        val sink = progressSink ?: return
        val payload = mapOf(
            "phase" to phase,
            "bytesProcessed" to bytesProcessed,
            "totalBytes" to totalBytes,
            "itemsProcessed" to itemsProcessed,
            "totalItems" to totalItems,
            "currentItemName" to currentItemName,
            "bytesPerSecond" to bytesPerSecond,
        )
        scope.launch(Dispatchers.Main) {
            try {
                sink.success(payload)
            } catch (_: Exception) {
            }
        }
    }

    private fun setKeepScreenOn(keepOn: Boolean) {
        val activity = currentActivityProvider() ?: return
        if (activity.isFinishing || activity.isDestroyed) return
        try {
            if (keepOn) {
                activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            } else {
                activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            }
        } catch (_: Exception) {
        }
    }

    private class BackupNativeException(
        val code: String,
        override val message: String,
    ) : Exception(message)
}
