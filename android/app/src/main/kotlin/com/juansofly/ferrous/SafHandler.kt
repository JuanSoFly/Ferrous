package com.juansofly.ferrous

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import androidx.documentfile.provider.DocumentFile
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.*
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.lang.ref.WeakReference
import java.util.UUID
import org.json.JSONObject

/**
 * Handles Storage Access Framework operations for Android 10+ file access.
 * 
 * This handler:
 * 1. Opens the SAF folder picker (ACTION_OPEN_DOCUMENT_TREE)
 * 2. Persists URI permissions for future access
 * 3. Links or imports supported ebook files
 * 4. Returns book refs (URIs for linked, paths for imported)
 */
class SafHandler(
    appContext: Context,
    private val currentActivityProvider: () -> Activity?
) {
    private val appContext: Context = appContext.applicationContext

    @Volatile
    var isPickerInFlight: Boolean = false
        private set
    
    companion object {
        const val CHANNEL = "com.juansofly.ferrous/saf"
        const val REQUEST_CODE_OPEN_FOLDER = 1001
        const val REQUEST_CODE_OPEN_FILE = 1002
        
        private val SUPPORTED_EXTENSIONS = listOf("pdf", "epub", "cbz", "cbr", "docx", "txt", "mobi", "azw", "azw3")
        private const val PREFS_NAME = "saf_prefs"
        private const val PREFS_KEY_URIS = "persisted_uris"
        private const val PREFS_KEY_URI_MODES = "persisted_uri_modes"
        private const val BOOKS_DIR = "books"
        private const val SAF_CACHE_DIR = "saf_cache"
        private const val MODE_LINKED = "linked"
        private const val MODE_IMPORTED = "imported"
        private val CONTROL_CHARS_REGEX = Regex("[\\u0000-\\u001F\\u007F]")
        private val ILLEGAL_FILENAME_CHARS_REGEX = Regex("[\\\\/:*?\"<>|]")
        private val DOTS_ONLY_REGEX = Regex("^\\.+$")
    }
    
    private val prefsLock = Any()
    private var pendingResult: MethodChannel.Result? = null
    private var pendingPickerActivityRef: WeakReference<Activity>? = null
    private var pickerHostPaused: Boolean = false
    private var pendingPickMode: String = MODE_LINKED
    private val scope = CoroutineScope(Dispatchers.Main + SupervisorJob())
    
    /**
     * Handle method calls from Flutter via platform channel.
     */
    fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pickFolder" -> {
                val mode = if (call.argument<String>("mode") == MODE_IMPORTED) MODE_IMPORTED else MODE_LINKED
                openFolderPicker(mode, result)
            }
            "pickFiles" -> {
                val mode = if (call.argument<String>("mode") == MODE_IMPORTED) MODE_IMPORTED else MODE_LINKED
                openFilePicker(mode, result)
            }
            "releasePersistedUri" -> {
                val uriString = call.argument<String>("uri")
                if (uriString != null) {
                    scope.launch {
                        try {
                            withContext(Dispatchers.IO) {
                                releasePersistableUriPermission(uriString)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("RELEASE_URI_ERROR", e.message, null)
                        }
                    }
                } else {
                    result.error("INVALID_ARGS", "URI required", null)
                }
            }
            "deleteExternalDocument" -> {
                val uriString = call.argument<String>("uri")
                if (uriString != null) {
                    scope.launch(Dispatchers.IO) {
                        try {
                            val uri = Uri.parse(uriString)
                            val deleted = DocumentsContract.deleteDocument(appContext.contentResolver, uri)
                            withContext(Dispatchers.Main) {
                                result.success(deleted)
                            }
                        } catch (e: Exception) {
                            withContext(Dispatchers.Main) {
                                result.error("DELETE_DOC_ERROR", e.message, null)
                            }
                        }
                    }
                } else {
                    result.error("INVALID_ARGS", "URI required", null)
                }
            }
            "rescanFolders" -> {
                scope.launch {
                    try {
                        val books = rescanPersistedFolders()
                        result.success(books)
                    } catch (e: Exception) {
                        result.error("RESCAN_ERROR", e.message, null)
                    }
                }
            }
            "getPersistedFolders" -> {
                scope.launch {
                    try {
                        val folders = withContext(Dispatchers.IO) {
                            getPersistedFolderUris().map { it.toString() }
                        }
                        result.success(folders)
                    } catch (e: Exception) {
                        result.error("GET_FOLDERS_ERROR", e.message, null)
                    }
                }
            }
            "getPersistedFolderDetails" -> {
                scope.launch {
                    try {
                        val details = withContext(Dispatchers.IO) {
                            val persistedUris = getPersistedFolderUris()
                            val uriModes = getPersistedUriModes()
                            persistedUris.map { uri ->
                                val uriStr = uri.toString()
                                val mode = uriModes[uriStr] ?: MODE_IMPORTED
                                var displayName: String? = null
                                try {
                                    val doc = DocumentFile.fromTreeUri(appContext, uri)
                                    displayName = doc?.name
                                } catch (_: Exception) {}
                                mapOf(
                                    "uri" to uriStr,
                                    "mode" to mode,
                                    "displayName" to (displayName ?: ""),
                                    "isValid" to hasValidPermission(uri)
                                )
                            }
                        }
                        result.success(details)
                    } catch (e: Exception) {
                        result.error("DETAILS_ERROR", e.message, null)
                    }
                }
            }
            "rescanFolder" -> {
                val uriString = call.argument<String>("uri")
                if (uriString == null) {
                    result.error("INVALID_ARGS", "URI required", null)
                    return
                }
                val uri = Uri.parse(uriString)
                val requestedMode = call.argument<String>("mode")
                scope.launch {
                    try {
                        val hasPermission = withContext(Dispatchers.IO) {
                            hasValidPermission(uri)
                        }
                        if (!hasPermission) {
                            result.error("PERMISSION_REVOKED", "Permission revoked or folder no longer accessible", null)
                            return@launch
                        }
                        val mode = requestedMode ?: withContext(Dispatchers.IO) {
                            getPersistedUriModes()[uriString]
                        } ?: MODE_LINKED
                        val books = when (mode) {
                            MODE_IMPORTED -> copyFilesFromUri(uri)
                            else -> scanFilesFromUri(uri)
                        }
                        result.success(books)
                    } catch (e: Exception) {
                        result.error("RESCAN_ERROR", e.message, null)
                    }
                }
            }
            "updateFolderMode" -> {
                val uriString = call.argument<String>("uri")
                val mode = call.argument<String>("mode")
                if (uriString != null && mode != null) {
                    scope.launch {
                        try {
                            withContext(Dispatchers.IO) {
                                saveUriMode(Uri.parse(uriString), mode)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("UPDATE_MODE_ERROR", e.message, null)
                        }
                    }
                } else {
                    result.error("INVALID_ARGS", "URI and mode required", null)
                }
            }
            "removePersistedFolder" -> {
                val uriString = call.argument<String>("uri")
                if (uriString != null) {
                    scope.launch {
                        try {
                            withContext(Dispatchers.IO) {
                                removePersistedUri(Uri.parse(uriString))
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("REMOVE_FOLDER_ERROR", e.message, null)
                        }
                    }
                } else {
                    result.error("INVALID_ARGS", "URI required", null)
                }
            }
            "copyUriToCache" -> {
                val uriString = call.argument<String>("uri")
                if (uriString == null) {
                    result.error("INVALID_ARGS", "URI required", null)
                    return
                }
                val suggestedName = call.argument<String>("suggestedName")
                val force = call.argument<Boolean>("force") ?: false
                scope.launch {
                    try {
                        val path = copyUriToCache(Uri.parse(uriString), suggestedName, force)
                        result.success(path)
                    } catch (e: Exception) {
                        result.error("COPY_URI_ERROR", e.message, null)
                    }
                }
            }
            "getNativeLibraryDir" -> {
                result.success(appContext.applicationInfo.nativeLibraryDir)
            }
            "validateUriPermission" -> {
                val uriString = call.argument<String>("uri")
                if (uriString == null) {
                    result.error("INVALID_ARGS", "URI required", null)
                    return
                }
                scope.launch {
                    try {
                        val hasPermission = withContext(Dispatchers.IO) {
                            hasValidPermission(Uri.parse(uriString))
                        }
                        result.success(hasPermission)
                    } catch (e: Exception) {
                        result.error("PERMISSION_ERROR", e.message, null)
                    }
                }
            }
            "cleanupStalePermissions" -> {
                scope.launch {
                    try {
                        val removedCount = cleanupStalePermissions()
                        result.success(removedCount)
                    } catch (e: Exception) {
                        result.error("CLEANUP_ERROR", e.message, null)
                    }
                }
            }
            "cleanupCache" -> {
                scope.launch {
                    try {
                        withContext(Dispatchers.IO) {
                            cleanupSafCache()
                        }
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("CLEANUP_ERROR", e.message, null)
                    }
                }
            }
            else -> result.notImplemented()
        }
    }
    
    /**
     * Opens the system folder picker using ACTION_OPEN_DOCUMENT_TREE.
     */
    private fun openFolderPicker(mode: String, result: MethodChannel.Result) {
        cancelPendingPickerIfStale()
        if (pendingResult != null) {
            result.error("PICKER_BUSY", "Another file or folder picker is already active.", null)
            return
        }
        val activity = currentActivityProvider()
        if (activity == null || activity.isFinishing || activity.isDestroyed) {
            result.error("NO_ACTIVITY", "No active Activity available to open folder picker", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
            )
        }
        pendingPickMode = mode
        pendingResult = result
        pendingPickerActivityRef = WeakReference(activity)
        pickerHostPaused = false
        isPickerInFlight = true
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, REQUEST_CODE_OPEN_FOLDER)
        } catch (e: Exception) {
            isPickerInFlight = false
            pendingResult = null
            pendingPickerActivityRef = null
            pickerHostPaused = false
            result.error("PICKER_ERROR", "Unable to launch folder picker: ${e.message}", null)
        }
    }

    /**
     * Opens the system document picker using ACTION_OPEN_DOCUMENT.
     */
    private fun openFilePicker(mode: String, result: MethodChannel.Result) {
        cancelPendingPickerIfStale()
        if (pendingResult != null) {
            result.error("PICKER_BUSY", "Another file or folder picker is already active.", null)
            return
        }
        val activity = currentActivityProvider()
        if (activity == null || activity.isFinishing || activity.isDestroyed) {
            result.error("NO_ACTIVITY", "No active Activity available to open file picker", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            putExtra(
                Intent.EXTRA_MIME_TYPES,
                arrayOf(
                    "application/pdf",
                    "application/epub+zip",
                    "text/plain",
                    "application/x-mobipocket-ebook",
                    "application/vnd.amazon.ebook",
                    "application/octet-stream"
                )
            )
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
            )
        }
        pendingPickMode = mode
        pendingResult = result
        pendingPickerActivityRef = WeakReference(activity)
        pickerHostPaused = false
        isPickerInFlight = true
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, REQUEST_CODE_OPEN_FILE)
        } catch (e: Exception) {
            isPickerInFlight = false
            pendingResult = null
            pendingPickerActivityRef = null
            pickerHostPaused = false
            result.error("PICKER_ERROR", "Unable to launch file picker: ${e.message}", null)
        }
    }
    
    /**
     * Called from SharedEngineHostActivity.onActivityResult() to process folder or file selection.
     */
    fun handleActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != REQUEST_CODE_OPEN_FOLDER && requestCode != REQUEST_CODE_OPEN_FILE) return
        
        isPickerInFlight = false
        pickerHostPaused = false
        pendingPickerActivityRef = null
        val result = pendingResult
        pendingResult = null
        
        if (resultCode != Activity.RESULT_OK || data == null) {
            result?.success(emptyList<Map<String, Any?>>())
            return
        }

        if (requestCode == REQUEST_CODE_OPEN_FOLDER) {
            val treeUri = data.data
            if (treeUri == null) {
                result?.success(emptyList<Map<String, Any?>>())
                return
            }
            
            val mode = pendingPickMode

            // Persist permission and scan or copy files in background
            scope.launch {
                try {
                    withContext(Dispatchers.IO) {
                        val takeFlags = Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                        appContext.contentResolver.takePersistableUriPermission(treeUri, takeFlags)
                        savePersistedUri(treeUri, mode)
                    }
                } catch (e: Exception) {
                    result?.error("PERMISSION_ERROR", "Failed to persist permission: ${e.message}", null)
                    return@launch
                }

                try {
                    val books = when (mode) {
                        MODE_IMPORTED -> copyFilesFromUri(treeUri)
                        else -> scanFilesFromUri(treeUri)
                    }
                    result?.success(books)
                } catch (e: Exception) {
                    result?.error("SCAN_ERROR", "Failed to scan files: ${e.message}", null)
                }
            }
        } else if (requestCode == REQUEST_CODE_OPEN_FILE) {
            val uris = mutableListOf<Uri>()
            val clipData = data.clipData
            if (clipData != null) {
                for (i in 0 until clipData.itemCount) {
                    clipData.getItemAt(i)?.uri?.let { uris.add(it) }
                }
            } else {
                data.data?.let { uris.add(it) }
            }

            if (uris.isEmpty()) {
                result?.success(emptyList<Map<String, Any?>>())
                return
            }

            val mode = pendingPickMode
            scope.launch {
                try {
                    val books = processPickedFileUris(uris, mode)
                    result?.success(books)
                } catch (e: Exception) {
                    result?.error("PICK_FILES_ERROR", e.message, null)
                }
            }
        }
    }

    /**
     * Processes individually picked file URIs with quota tracking and fallback.
     */
    private suspend fun processPickedFileUris(
        uris: List<Uri>,
        requestedMode: String
    ): List<Map<String, Any?>> = withContext(Dispatchers.IO) {
        val resultBooks = mutableListOf<Map<String, Any?>>()
        val maxPersistedUris = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) 500 else 120
        var currentCount = appContext.contentResolver.persistedUriPermissions.size

        for (uri in uris) {
            try {
                val meta = getUriMetadata(uri)
                val displayName = meta.first ?: "document"
                val extension = displayName.substringAfterLast('.', "").lowercase()

                if (extension !in SUPPORTED_EXTENSIONS) {
                    continue
                }

                var effectiveMode = requestedMode
                if (effectiveMode == MODE_LINKED && currentCount >= maxPersistedUris) {
                    effectiveMode = MODE_IMPORTED
                }

                if (effectiveMode == MODE_LINKED) {
                    try {
                        val takeFlags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                        appContext.contentResolver.takePersistableUriPermission(uri, takeFlags)
                        savePersistedUri(uri, MODE_LINKED)
                        currentCount++

                        resultBooks.add(
                            mapOf(
                                "sourceType" to MODE_LINKED,
                                "uri" to uri.toString(),
                                "displayName" to displayName,
                                "size" to meta.second,
                                "lastModified" to meta.third,
                                "format" to extension,
                            )
                        )
                    } catch (e: SecurityException) {
                        // Fallback to MODE_IMPORTED if quota or permission fails
                        val importedRef = copySingleDocumentToBooks(uri, displayName, extension)
                        if (importedRef != null) {
                            resultBooks.add(importedRef)
                        }
                    }
                } else {
                    val importedRef = copySingleDocumentToBooks(uri, displayName, extension)
                    if (importedRef != null) {
                        resultBooks.add(importedRef)
                    }
                }
            } catch (e: Exception) {
                e.printStackTrace()
            }
        }
        resultBooks
    }

    private fun getUriMetadata(uri: Uri): Triple<String?, Long, Long> {
        var name: String? = null
        var size: Long = 0L
        var mtime: Long = 0L
        try {
            appContext.contentResolver.query(
                uri,
                arrayOf(
                    OpenableColumns.DISPLAY_NAME,
                    OpenableColumns.SIZE,
                    DocumentsContract.Document.COLUMN_LAST_MODIFIED
                ),
                null, null, null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                    val mtimeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
                    if (nameIdx != -1) name = cursor.getString(nameIdx)
                    if (sizeIdx != -1) size = cursor.getLong(sizeIdx)
                    if (mtimeIdx != -1) mtime = cursor.getLong(mtimeIdx)
                }
            }
        } catch (_: Exception) {}

        if (name == null) {
            try {
                val doc = DocumentFile.fromSingleUri(appContext, uri)
                name = doc?.name
                if (size == 0L) size = doc?.length() ?: 0L
                if (mtime == 0L) mtime = doc?.lastModified() ?: 0L
            } catch (_: Exception) {}
        }
        return Triple(name, size, mtime)
    }

    /**
     * Copies [uri] into a same-directory unique temporary file, fsyncs it for crash durability,
     * and atomically renames it to [finalDest]. If the rename falls back to copying and fails
     * partway through, both the temp file and any partial [finalDest] are cleaned up.
     */
    private fun copyUriAtomicallyToFile(
        uri: Uri,
        finalDest: File,
        throwOnUnavailable: Boolean = false
    ): Boolean {
        val parentDir = finalDest.parentFile ?: getBooksDirectory()
        val tempFile = File(parentDir, "${finalDest.name}.tmp_${UUID.randomUUID()}")
        try {
            val input = appContext.contentResolver.openInputStream(uri)
            if (input == null) {
                if (throwOnUnavailable) {
                    throw IllegalStateException("Unable to open URI stream. The file may no longer exist.")
                }
                return false
            }
            input.use { stream ->
                FileOutputStream(tempFile).use { output ->
                    stream.copyTo(output)
                    output.fd.sync()
                }
            }
            if (tempFile.length() == 0L) {
                tempFile.delete()
                if (throwOnUnavailable) {
                    throw IllegalStateException("Copied 0 bytes from URI: stream is empty or still syncing.")
                }
                return false
            }
            if (!tempFile.renameTo(finalDest)) {
                try {
                    FileInputStream(tempFile).use { src ->
                        FileOutputStream(finalDest).use { dst ->
                            src.copyTo(dst)
                            dst.fd.sync()
                        }
                    }
                } catch (copyError: Exception) {
                    if (finalDest.exists()) {
                        finalDest.delete()
                    }
                    throw copyError
                } finally {
                    if (tempFile.exists()) {
                        tempFile.delete()
                    }
                }
            }
            return true
        } catch (e: Exception) {
            if (tempFile.exists()) {
                tempFile.delete()
            }
            throw e
        }
    }

    private fun copySingleDocumentToBooks(
        uri: Uri,
        displayName: String,
        extension: String
    ): Map<String, Any?>? {
        try {
            val destDir = getBooksDirectory()
            val fallbackName = if (extension.isNotEmpty()) "book.$extension" else "book"
            val safeName = sanitizeFileName(displayName, fallback = fallbackName)
            val finalDest = getUniqueFile(destDir, safeName)
            if (!copyUriAtomicallyToFile(uri, finalDest)) {
                return null
            }

            return mapOf(
                "sourceType" to MODE_IMPORTED,
                "filePath" to finalDest.absolutePath,
                "sourceUri" to uri.toString(),
                "displayName" to displayName,
                "size" to finalDest.length(),
                "lastModified" to finalDest.lastModified(),
                "format" to extension,
            )
        } catch (e: Exception) {
            e.printStackTrace()
            return null
        }
    }

    fun releasePersistableUriPermission(uriString: String) {
        try {
            val uri = Uri.parse(uriString)
            if (DocumentsContract.isTreeUri(uri)) return
            val hasDirectGrant = appContext.contentResolver.persistedUriPermissions.any { it.uri == uri }
            if (hasDirectGrant) {
                removePersistedUri(uri)
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }
    }
    
    /**
     * Checks if we have a valid persisted permission for the given URI.
     */
    private fun hasValidPermission(uri: Uri): Boolean {
        val permissions = appContext.contentResolver.persistedUriPermissions

        // Direct match (exact tree URI or directly granted single document URI)
        if (permissions.any { it.isReadPermission && it.uri == uri }) {
            return true
        }

        // Tree-rooted document URI: require matching scheme, authority, and exact tree ID
        // against a root persisted tree permission (/tree/<treeId>).
        if (DocumentsContract.isTreeUri(uri)) {
            val targetTreeId = runCatching { DocumentsContract.getTreeDocumentId(uri) }.getOrNull()
            if (!targetTreeId.isNullOrEmpty()) {
                return permissions.any { perm ->
                    if (!perm.isReadPermission) return@any false
                    if (perm.uri.scheme != uri.scheme || perm.uri.authority != uri.authority) {
                        return@any false
                    }
                    val permSegments = perm.uri.pathSegments
                    val isRootTreeGrant = permSegments.size == 2 && permSegments[0] == "tree"
                    if (!isRootTreeGrant || !DocumentsContract.isTreeUri(perm.uri)) {
                        return@any false
                    }
                    runCatching { DocumentsContract.getTreeDocumentId(perm.uri) }.getOrNull() == targetTreeId
                }
            }
        }

        return false
    }
    
    /**
     * Removes stale URIs from preferences that no longer have valid permissions.
     * Returns the number of removed entries.
     */
    private suspend fun cleanupStalePermissions(): Int = withContext(Dispatchers.IO) {
        synchronized(prefsLock) {
            val validPermissions = appContext.contentResolver.persistedUriPermissions
                .filter { it.isReadPermission }
                .map { it.uri.toString() }
                .toSet()

            var removedCount = 0
            val prefs = getPrefs()
            val existingUris = prefs.getStringSet(PREFS_KEY_URIS, emptySet()) ?: emptySet()
            val staleUris = existingUris.filter { uriStr ->
                !validPermissions.contains(uriStr)
            }

            if (staleUris.isNotEmpty()) {
                val updated = existingUris.toMutableSet()
                staleUris.forEach {
                    updated.remove(it)
                    removedCount++
                }

                // Clean up both URI set and mode JSON atomically in one edit batch
                val modes = parseUriModesJson(prefs.getString(PREFS_KEY_URI_MODES, "{}"))
                staleUris.forEach { modes.remove(it) }
                prefs.edit()
                    .putStringSet(PREFS_KEY_URIS, updated)
                    .putString(PREFS_KEY_URI_MODES, modes.toString())
                    .apply()
            }

            removedCount
        }
    }
    
    /**
     * Copies all supported ebook files from a SAF tree URI to internal storage.
     * Returns list of imported book refs.
     */
    private suspend fun copyFilesFromUri(treeUri: Uri): List<Map<String, Any?>> = withContext(Dispatchers.IO) {
        val copiedBooks = mutableListOf<Map<String, Any?>>()
        val booksDir = getBooksDirectory()
        
        val documentFile = DocumentFile.fromTreeUri(appContext, treeUri)
        if (documentFile == null || !documentFile.exists()) {
            return@withContext copiedBooks
        }
        
        // Recursively scan for ebooks
        scanAndCopyFiles(documentFile, booksDir, copiedBooks)
        
        copiedBooks
    }

    /**
     * Recursively scans a DocumentFile directory and copies supported files.
     */
    private fun scanAndCopyFiles(
        documentFile: DocumentFile,
        destDir: File,
        copiedBooks: MutableList<Map<String, Any?>>
    ) {
        for (file in documentFile.listFiles()) {
            if (file.isDirectory) {
                // Recurse into subdirectories
                scanAndCopyFiles(file, destDir, copiedBooks)
            } else if (file.isFile) {
                val name = file.name ?: continue
                val extension = name.substringAfterLast('.', "").lowercase()
                
                if (extension in SUPPORTED_EXTENSIONS) {
                    try {
                        val fallbackName = if (extension.isNotEmpty()) "book.$extension" else "book"
                        val safeName = sanitizeFileName(name, fallback = fallbackName)
                        val destFile = File(destDir, safeName)
                        
                        // Skip if already copied (same name and size)
                        if (destFile.exists() && destFile.length() == file.length()) {
                            copiedBooks.add(
                                mapOf(
                                    "sourceType" to MODE_IMPORTED,
                                    "filePath" to destFile.absolutePath,
                                    "sourceUri" to file.uri.toString(),
                                    "displayName" to name,
                                    "size" to destFile.length(),
                                    "lastModified" to destFile.lastModified(),
                                    "format" to extension,
                                )
                            )
                            continue
                        }
                        
                        // Handle duplicate filenames
                        val finalDest = getUniqueFile(destDir, safeName)
                        
                        // Copy atomically via temp file + rename to avoid corrupt partial books
                        if (!copyUriAtomicallyToFile(file.uri, finalDest)) {
                            continue
                        }
                        
                        copiedBooks.add(
                            mapOf(
                                "sourceType" to MODE_IMPORTED,
                                "filePath" to finalDest.absolutePath,
                                "sourceUri" to file.uri.toString(),
                                "displayName" to name,
                                "size" to finalDest.length(),
                                "lastModified" to finalDest.lastModified(),
                                "format" to extension,
                            )
                        )
                    } catch (e: Exception) {
                        // Log and continue with other files
                        e.printStackTrace()
                    }
                }
            }
        }
    }

    /**
     * Scans a SAF tree URI and returns linked book refs without copying.
     */
    private suspend fun scanFilesFromUri(treeUri: Uri): List<Map<String, Any?>> = withContext(Dispatchers.IO) {
        val linkedBooks = mutableListOf<Map<String, Any?>>()
        val documentFile = DocumentFile.fromTreeUri(appContext, treeUri)
        if (documentFile == null || !documentFile.exists()) {
            return@withContext linkedBooks
        }
        scanAndCollectLinkedFiles(documentFile, linkedBooks)
        linkedBooks
    }

    /**
     * Recursively scans a DocumentFile directory and collects supported files as URIs.
     */
    private fun scanAndCollectLinkedFiles(
        documentFile: DocumentFile,
        linkedBooks: MutableList<Map<String, Any?>>
    ) {
        for (file in documentFile.listFiles()) {
            if (file.isDirectory) {
                scanAndCollectLinkedFiles(file, linkedBooks)
            } else if (file.isFile) {
                val name = file.name ?: continue
                val extension = name.substringAfterLast('.', "").lowercase()
                if (extension in SUPPORTED_EXTENSIONS) {
                    linkedBooks.add(
                        mapOf(
                            "sourceType" to MODE_LINKED,
                            "uri" to file.uri.toString(),
                            "displayName" to name,
                            "size" to file.length(),
                            "lastModified" to file.lastModified(),
                            "format" to extension,
                        )
                    )
                }
            }
        }
    }
    
    /**
     * Returns a unique filename if the file already exists.
     */
    private fun getUniqueFile(dir: File, name: String): File {
        var file = File(dir, name)
        if (!file.exists()) return file
        
        val baseName = name.substringBeforeLast('.')
        val extension = name.substringAfterLast('.', "")
        var counter = 1
        
        while (file.exists()) {
            val newName = if (extension.isNotEmpty()) {
                "${baseName}_$counter.$extension"
            } else {
                "${baseName}_$counter"
            }
            file = File(dir, newName)
            counter++
        }
        
        return file
    }
    
    /**
     * Rescans all previously persisted folder URIs for new books.
     * Automatically cleans up stale permissions.
     */
    private suspend fun rescanPersistedFolders(): List<Map<String, Any?>> = withContext(Dispatchers.IO) {
        // First, clean up any stale permissions
        cleanupStalePermissions()
        
        val allBooks = mutableListOf<Map<String, Any?>>()
        val persistedUris = getPersistedFolderUris()
        val uriModes = getPersistedUriModes()
        
        for (uri in persistedUris) {
            try {
                // Check if we still have permission
                val hasPermission = appContext.contentResolver.persistedUriPermissions
                    .any { it.uri == uri && it.isReadPermission }
                
                if (hasPermission) {
                    val mode = uriModes[uri.toString()] ?: MODE_IMPORTED
                    val books = when (mode) {
                        MODE_IMPORTED -> copyFilesFromUri(uri)
                        else -> scanFilesFromUri(uri)
                    }
                    allBooks.addAll(books)
                }
            } catch (e: Exception) {
                e.printStackTrace()
            }
        }
        
        allBooks
    }
    
    /**
     * Gets the internal books directory, creating it if needed.
     */
    private fun getBooksDirectory(): File {
        val dir = File(appContext.filesDir, BOOKS_DIR)
        if (!dir.exists()) {
            dir.mkdirs()
        }
        return dir
    }
    
    // --- SharedPreferences helpers for persisted URIs ---
    
    private fun getPrefs() = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    private fun parseUriModesJson(raw: String?): JSONObject {
        if (raw.isNullOrBlank()) return JSONObject()
        return runCatching { JSONObject(raw) }.getOrElse { JSONObject() }
    }
    
    private fun savePersistedUri(uri: Uri, mode: String) {
        synchronized(prefsLock) {
            val prefs = getPrefs()
            val existing = prefs.getStringSet(PREFS_KEY_URIS, emptySet()) ?: emptySet()
            val updated = existing.toMutableSet()
            val uriStr = uri.toString()
            updated.add(uriStr)
            val modes = parseUriModesJson(prefs.getString(PREFS_KEY_URI_MODES, "{}"))
            modes.put(uriStr, mode)
            prefs.edit()
                .putStringSet(PREFS_KEY_URIS, updated)
                .putString(PREFS_KEY_URI_MODES, modes.toString())
                .apply()
        }
    }
    
    private fun removePersistedUri(uri: Uri) {
        synchronized(prefsLock) {
            val prefs = getPrefs()
            val existing = prefs.getStringSet(PREFS_KEY_URIS, emptySet()) ?: emptySet()
            val updated = existing.toMutableSet()
            val uriStr = uri.toString()
            updated.remove(uriStr)
            val modes = parseUriModesJson(prefs.getString(PREFS_KEY_URI_MODES, "{}"))
            modes.remove(uriStr)
            prefs.edit()
                .putStringSet(PREFS_KEY_URIS, updated)
                .putString(PREFS_KEY_URI_MODES, modes.toString())
                .apply()
        }
        
        // Also release the system permission
        try {
            val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or 
                       Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            appContext.contentResolver.releasePersistableUriPermission(uri, flags)
        } catch (e: Exception) {
            // Ignore if already released
        }
    }
    
    private fun getPersistedFolderUris(): List<Uri> {
        val uriStrings = synchronized(prefsLock) {
            val prefs = getPrefs()
            (prefs.getStringSet(PREFS_KEY_URIS, emptySet()) ?: emptySet()).toList()
        }
        return uriStrings.mapNotNull { 
            try { Uri.parse(it) } catch (e: Exception) { null }
        }
    }

    private fun saveUriMode(uri: Uri, mode: String) {
        synchronized(prefsLock) {
            val prefs = getPrefs()
            val modes = parseUriModesJson(prefs.getString(PREFS_KEY_URI_MODES, "{}"))
            modes.put(uri.toString(), mode)
            prefs.edit().putString(PREFS_KEY_URI_MODES, modes.toString()).apply()
        }
    }

    private fun getPersistedUriModes(): Map<String, String> {
        val raw = synchronized(prefsLock) {
            val prefs = getPrefs()
            prefs.getString(PREFS_KEY_URI_MODES, "{}")
        }
        val obj = parseUriModesJson(raw)
        val map = mutableMapOf<String, String>()
        val keys = obj.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            map[key] = obj.optString(key, MODE_IMPORTED)
        }
        return map
    }

    /**
     * Copies a single SAF URI into cache and returns the temp file path.
     * Uses a caching mechanism based on URI hash, size, and last modified time.
     */
    private suspend fun copyUriToCache(
        uri: Uri,
        suggestedName: String?,
        force: Boolean = false
    ): String =
        withContext(Dispatchers.IO) {
            // Validate permission first
            if (!hasValidPermission(uri)) {
                throw SecurityException(
                    "Permission denied for URI. The file may have been moved or the app was reinstalled. " +
                    "Please re-add the folder containing this book."
                )
            }

            // Get metadata for cache key
            var size = 0L
            var mtime = 0L
            
            try {
                appContext.contentResolver.query(
                    uri,
                    arrayOf(
                        android.provider.OpenableColumns.SIZE,
                        android.provider.DocumentsContract.Document.COLUMN_LAST_MODIFIED
                    ),
                    null, null, null
                )?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val sizeIdx = cursor.getColumnIndex(android.provider.OpenableColumns.SIZE)
                        val mtimeIdx = cursor.getColumnIndex(android.provider.DocumentsContract.Document.COLUMN_LAST_MODIFIED)
                        if (sizeIdx != -1) size = cursor.getLong(sizeIdx)
                        if (mtimeIdx != -1) mtime = cursor.getLong(mtimeIdx)
                    }
                }
            } catch (e: Exception) {
                // Metadata query failed, fallback to fresh copy every time by using random key
                mtime = System.currentTimeMillis()
            }

            val cacheDir = File(appContext.cacheDir, SAF_CACHE_DIR)
            if (!cacheDir.exists()) cacheDir.mkdirs()

            val cacheKey = "${uri.toString().hashCode().toUInt()}_${size}_$mtime"
            val safeName = sanitizeFileName(suggestedName ?: "linked")
            val extension = safeName.substringAfterLast('.', "")
            val suffix = if (extension.isNotEmpty()) ".$extension" else ""
            
            // Check cache
            val cachedFile = File(cacheDir, "$cacheKey$suffix")
            val isSizeMatch = if (size > 0L) cachedFile.length() == size else cachedFile.length() > 0
            if (!force && cachedFile.exists() && cachedFile.length() > 0 && isSizeMatch) {
                // Cache hit! Update mtime to prevent early cleanup
                cachedFile.setLastModified(System.currentTimeMillis())
                return@withContext cachedFile.absolutePath
            }

            // Cache miss — copy atomically via a unique temp file + fsync + rename
            if (force && cachedFile.exists()) {
                cachedFile.delete()
            }
            copyUriAtomicallyToFile(uri, cachedFile, throwOnUnavailable = true)

            cachedFile.absolutePath
        }

    /**
     * Cleans up the SAF cache based on age and total size.
     */
    fun cleanupSafCache(
        maxAgeMs: Long = 24 * 60 * 60 * 1000L, // 24 hours
        maxSizeMB: Int = 50 // 50 MB budget
    ) {
        val cacheDir = File(appContext.cacheDir, SAF_CACHE_DIR)
        if (!cacheDir.exists()) return

        val files = cacheDir.listFiles() ?: return
        val now = System.currentTimeMillis()

        // Phase 0: Delete any orphaned atomic temp files (*.tmp_*) immediately
        files.filter { it.name.contains(".tmp_") }
             .forEach { it.deleteRecursively() }

        val remainingFiles = cacheDir.listFiles() ?: return

        // Phase 1: Delete files and directories older than maxAge
        remainingFiles.filter { now - it.lastModified() > maxAgeMs }
             .forEach { it.deleteRecursively() }

        // Helper to calculate recursive size for files and directories
        fun getRecursiveSize(f: File): Long {
            return if (f.isDirectory) {
                f.walkTopDown().filter { it.isFile }.sumOf { it.length() }
            } else {
                f.length()
            }
        }

        // Phase 2: If still exceeding budget, delete oldest first
        val remaining = cacheDir.listFiles()?.toList() ?: return
        val sorted = remaining.sortedBy { it.lastModified() }
        var totalSize = sorted.sumOf { getRecursiveSize(it) }
        val maxBytes = maxSizeMB * 1024L * 1024L

        for (file in sorted) {
            if (totalSize <= maxBytes) break
            totalSize -= getRecursiveSize(file)
            file.deleteRecursively()
        }
    }

    private fun sanitizeFileName(name: String, fallback: String = "book"): String {
        val cleaned = name
            .replace(CONTROL_CHARS_REGEX, "")
            .replace(ILLEGAL_FILENAME_CHARS_REGEX, "_")
            .trim()

        if (cleaned.isEmpty() || cleaned == "." || cleaned == ".." || DOTS_ONLY_REGEX.matches(cleaned)) {
            return fallback
        }

        val maxLen = 200
        if (cleaned.length <= maxLen) return cleaned

        val dotIdx = cleaned.lastIndexOf('.')
        if (dotIdx > 0 && cleaned.length - dotIdx <= 16) {
            val ext = cleaned.substring(dotIdx)
            val stem = cleaned.substring(0, (maxLen - ext.length).coerceAtLeast(1))
            return "$stem$ext"
        }
        return cleaned.substring(0, maxLen)
    }
    
    /**
     * Runs SAF cache cleanup asynchronously on an IO dispatcher.
     */
    fun cleanupSafCacheAsync() {
        scope.launch(Dispatchers.IO) {
            try {
                cleanupSafCache()
            } catch (_: Exception) {
            }
        }
    }

    /**
     * Marks that the Activity which launched an in-flight picker has paused.
     */
    fun onHostActivityPaused(activity: Activity) {
        if (pendingResult != null && pendingPickerActivityRef?.get() === activity) {
            pickerHostPaused = true
        }
    }

    /**
     * Releases any pending picker result if the launching Activity is permanently destroyed
     * without delivering [handleActivityResult], preventing permanent `PICKER_BUSY` wedging.
     */
    fun onHostActivityDestroyed(activity: Activity, isChangingConfigurations: Boolean) {
        if (!isChangingConfigurations && pendingResult != null && pendingPickerActivityRef?.get() === activity) {
            val stale = pendingResult
            pendingResult = null
            pendingPickerActivityRef = null
            pickerHostPaused = false
            isPickerInFlight = false
            stale?.success(emptyList<Map<String, Any?>>())
        }
    }

    private fun cancelPendingPickerIfStale(resumedActivity: Activity? = null) {
        val stale = pendingResult ?: return
        val launchingActivity = pendingPickerActivityRef?.get()
        val hostGone = launchingActivity == null || launchingActivity.isFinishing || launchingActivity.isDestroyed
        val differentHostResumed = resumedActivity != null && launchingActivity !== resumedActivity
        val sameHostResumedWithoutResult =
            resumedActivity != null && launchingActivity === resumedActivity && pickerHostPaused
        if (hostGone || differentHostResumed || sameHostResumedWithoutResult) {
            pendingResult = null
            pendingPickerActivityRef = null
            pickerHostPaused = false
            isPickerInFlight = false
            stale.success(emptyList<Map<String, Any?>>())
        }
    }

    /**
     * Clears the in-flight picker flag (and releases any orphaned pending result) if an
     * Activity resumed without receiving a result.
     */
    fun clearPickerInFlightIfIdle(resumedActivity: Activity? = null) {
        cancelPendingPickerIfStale(resumedActivity)
        if (pendingResult == null) {
            isPickerInFlight = false
        }
    }

    /**
     * Clean up coroutine scope when no longer needed.
     */
    fun dispose() {
        scope.cancel()
    }
}
