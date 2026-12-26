package com.juansofly.ferrous.notifications

import android.content.Context
import android.content.SharedPreferences
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.Calendar
import java.util.Locale
import kotlin.random.Random

data class AnnotationSnapshotItem(
    val id: String,
    val bookId: String,
    val bookTitle: String,
    val bookAuthor: String,
    val selectedText: String,
    val note: String?,
    val chapterIndex: Int,
)

data class AnnotationReminderConfig(
    val enabled: Boolean,
    val hour: Int,
    val minute: Int,
    val skipIfViewedToday: Boolean,
    val lastViewedDate: String?,
    val lastNotifiedDate: String?,
    val annotationCount: Int,
)

/**
 * Manages persisted preferences (`SharedPreferences`) and the synced offline
 * annotation JSON snapshot (`filesDir/annotation_reminder_snapshot.json`) used
 * by the daily "Annotation of the Day" native alarm receiver without booting
 * a background Flutter isolate.
 */
class AnnotationReminderStore(context: Context) {

    companion object {
        private const val TAG = "AnnotationReminderStore"
        const val PREFS_NAME = "ferrous_annotation_reminders"
        const val SNAPSHOT_FILE_NAME = "annotation_reminder_snapshot.json"
        private const val SNAPSHOT_TMP_FILE_NAME = "annotation_reminder_snapshot.json.tmp"

        private const val KEY_ENABLED = "enabled"
        private const val KEY_HOUR = "hour"
        private const val KEY_MINUTE = "minute"
        private const val KEY_SKIP_IF_VIEWED_TODAY = "skip_if_viewed_today"
        private const val KEY_LAST_VIEWED_DATE = "last_viewed_date"
        private const val KEY_LAST_NOTIFIED_DATE = "last_notified_date"
        private const val KEY_LAST_SHOWN_ID = "last_shown_annotation_id"
        private const val KEY_SHOWN_IDS = "shown_annotation_ids"
        private const val KEY_ANNOTATION_COUNT = "annotation_count"
        private const val KEY_PERMISSION_REQUESTED_ONCE = "notification_permission_requested_once"

        const val DEFAULT_HOUR = 9
        const val DEFAULT_MINUTE = 0

        private val ioLock = Any()

        fun todayDateKey(nowMillis: Long = System.currentTimeMillis()): String {
            val cal = Calendar.getInstance().apply {
                timeInMillis = nowMillis
            }
            val year = cal.get(Calendar.YEAR)
            val month = cal.get(Calendar.MONTH) + 1
            val day = cal.get(Calendar.DAY_OF_MONTH)
            return String.format(Locale.US, "%04d-%02d-%02d", year, month, day)
        }
    }

    private val appContext: Context = context.applicationContext
    private val prefs: SharedPreferences =
        appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    private val snapshotFile: File
        get() = File(appContext.filesDir, SNAPSHOT_FILE_NAME)

    private val snapshotTmpFile: File
        get() = File(appContext.filesDir, SNAPSHOT_TMP_FILE_NAME)

    fun readConfig(): AnnotationReminderConfig = synchronized(ioLock) {
        AnnotationReminderConfig(
            enabled = prefs.getBoolean(KEY_ENABLED, false),
            hour = prefs.getInt(KEY_HOUR, DEFAULT_HOUR).coerceIn(0, 23),
            minute = prefs.getInt(KEY_MINUTE, DEFAULT_MINUTE).coerceIn(0, 59),
            skipIfViewedToday = prefs.getBoolean(KEY_SKIP_IF_VIEWED_TODAY, true),
            lastViewedDate = prefs.getString(KEY_LAST_VIEWED_DATE, null),
            lastNotifiedDate = prefs.getString(KEY_LAST_NOTIFIED_DATE, null),
            annotationCount = prefs.getInt(KEY_ANNOTATION_COUNT, 0).coerceAtLeast(0),
        )
    }

    fun hasRequestedPermissionOnce(): Boolean = synchronized(ioLock) {
        prefs.getBoolean(KEY_PERMISSION_REQUESTED_ONCE, false)
    }

    fun markPermissionRequestedOnce() {
        synchronized(ioLock) {
            prefs.edit().putBoolean(KEY_PERMISSION_REQUESTED_ONCE, true).apply()
        }
    }

    fun setLastViewedDate(dateKey: String) {
        val trimmed = dateKey.trim()
        if (trimmed.isEmpty()) return
        synchronized(ioLock) {
            val existing = prefs.getString(KEY_LAST_VIEWED_DATE, null)
            if (existing != null && existing >= trimmed) return
            prefs.edit().putString(KEY_LAST_VIEWED_DATE, trimmed).commit()
        }
    }

    fun setLastNotifiedDate(dateKey: String) {
        val trimmed = dateKey.trim()
        if (trimmed.isEmpty()) return
        synchronized(ioLock) {
            prefs.edit().putString(KEY_LAST_NOTIFIED_DATE, trimmed).commit()
        }
    }

    fun saveSyncedState(
        enabled: Boolean,
        hour: Int,
        minute: Int,
        skipIfViewedToday: Boolean,
        lastViewedDate: String?,
        items: List<AnnotationSnapshotItem>,
    ) = synchronized(ioLock) {
        writeSnapshotAtomic(items)

        val validIds = HashSet<String>(items.size)
        for (item in items) {
            validIds.add(item.id)
        }

        // Defensively copy before mutating SharedPreferences string set.
        val existingShown = HashSet(prefs.getStringSet(KEY_SHOWN_IDS, emptySet()) ?: emptySet())
        existingShown.retainAll(validIds)

        val existingLastShown = prefs.getString(KEY_LAST_SHOWN_ID, null)
        val retainedLastShown = if (existingLastShown != null && existingLastShown in validIds) {
            existingLastShown
        } else {
            null
        }

        val existingLastViewed = prefs.getString(KEY_LAST_VIEWED_DATE, null)
        val normalizedIncomingViewed = lastViewedDate?.trim()?.takeIf { it.isNotEmpty() }
        val mergedLastViewed = when {
            existingLastViewed == null -> normalizedIncomingViewed
            normalizedIncomingViewed == null -> existingLastViewed
            normalizedIncomingViewed > existingLastViewed -> normalizedIncomingViewed
            else -> existingLastViewed
        }

        prefs.edit().apply {
            putBoolean(KEY_ENABLED, enabled)
            putInt(KEY_HOUR, hour.coerceIn(0, 23))
            putInt(KEY_MINUTE, minute.coerceIn(0, 59))
            putBoolean(KEY_SKIP_IF_VIEWED_TODAY, skipIfViewedToday)
            putInt(KEY_ANNOTATION_COUNT, items.size)
            putStringSet(KEY_SHOWN_IDS, HashSet(existingShown))
            if (retainedLastShown != null) {
                putString(KEY_LAST_SHOWN_ID, retainedLastShown)
            } else {
                remove(KEY_LAST_SHOWN_ID)
            }
            if (mergedLastViewed != null) {
                putString(KEY_LAST_VIEWED_DATE, mergedLastViewed)
            }
        }.commit()
    }

    fun loadSnapshot(): List<AnnotationSnapshotItem> = synchronized(ioLock) {
        val file = snapshotFile
        if (!file.exists()) return@synchronized emptyList()

        return@synchronized try {
            val raw = file.readText(Charsets.UTF_8)
            if (raw.isBlank()) return@synchronized emptyList()
            val array = JSONArray(raw)
            val result = ArrayList<AnnotationSnapshotItem>(array.length())
            for (i in 0 until array.length()) {
                val obj = array.optJSONObject(i) ?: continue
                val id = obj.optString("id", "").trim()
                val bookId = obj.optString("bookId", "").trim()
                val selectedText = obj.optString("selectedText", "")
                if (id.isEmpty() || bookId.isEmpty() || selectedText.isBlank()) continue
                val note = if (obj.isNull("note")) {
                    null
                } else {
                    obj.optString("note", "").takeIf { it.isNotBlank() }
                }
                result.add(
                    AnnotationSnapshotItem(
                        id = id,
                        bookId = bookId,
                        bookTitle = obj.optString("bookTitle", ""),
                        bookAuthor = obj.optString("bookAuthor", ""),
                        selectedText = selectedText,
                        note = note,
                        chapterIndex = obj.optInt("chapterIndex", -1),
                    ),
                )
            }
            result
        } catch (e: Exception) {
            Log.w(TAG, "Failed to read annotation reminder snapshot: ${e.message}")
            emptyList()
        }
    }

    /**
     * Picks the next annotation using a shuffled-bag rotation that avoids
     * repeating any highlight until every annotation has been featured once,
     * and prevents immediate back-to-back repeats across cycle resets when
     * `items.size > 1`.
     *
     * When [advanceRotation] is `false` (used for test notifications),
     * persisted rotation state is left untouched; callers may pass [avoidId]
     * to prevent immediate consecutive repeats in previews.
     */
    fun selectNextAnnotation(
        advanceRotation: Boolean,
        avoidId: String? = null,
    ): AnnotationSnapshotItem? {
        val items = loadSnapshot()
        return selectNextAnnotation(
            items = items,
            advanceRotation = advanceRotation,
            avoidId = avoidId,
        )
    }

    fun selectNextAnnotation(
        items: List<AnnotationSnapshotItem>,
        advanceRotation: Boolean,
        avoidId: String? = null,
    ): AnnotationSnapshotItem? = synchronized(ioLock) {
        if (items.isEmpty()) return@synchronized null

        val shownIds = HashSet(prefs.getStringSet(KEY_SHOWN_IDS, emptySet()) ?: emptySet())
        val lastShownId = prefs.getString(KEY_LAST_SHOWN_ID, null)

        val unshown = items.filter { it.id !in shownIds }
        val basePool = if (unshown.isEmpty()) {
            shownIds.clear()
            if (items.size > 1 && lastShownId != null) {
                items.filter { it.id != lastShownId }.ifEmpty { items }
            } else {
                items
            }
        } else {
            unshown
        }

        val candidatePool = if (!advanceRotation && avoidId != null && basePool.size > 1) {
            basePool.filter { it.id != avoidId }.ifEmpty { basePool }
        } else if (!advanceRotation && avoidId != null && items.size > 1 && basePool.size == 1 && basePool[0].id == avoidId) {
            items.filter { it.id != avoidId }.ifEmpty { basePool }
        } else {
            basePool
        }

        val picked = candidatePool[Random.nextInt(candidatePool.size)]

        if (advanceRotation) {
            val updatedShown = HashSet(shownIds)
            updatedShown.add(picked.id)
            prefs.edit()
                .putStringSet(KEY_SHOWN_IDS, updatedShown)
                .putString(KEY_LAST_SHOWN_ID, picked.id)
                .commit()
        }

        picked
    }

    private fun writeSnapshotAtomic(items: List<AnnotationSnapshotItem>) {
        val array = JSONArray()
        for (item in items) {
            val obj = JSONObject().apply {
                put("id", item.id)
                put("bookId", item.bookId)
                put("bookTitle", item.bookTitle)
                put("bookAuthor", item.bookAuthor)
                put("selectedText", item.selectedText)
                put("note", item.note ?: JSONObject.NULL)
                put("chapterIndex", item.chapterIndex)
            }
            array.put(obj)
        }

        val target = snapshotFile
        val tmp = snapshotTmpFile
        val parent = target.parentFile
        if (parent != null && !parent.exists()) {
            parent.mkdirs()
        }

        tmp.writeText(array.toString(), Charsets.UTF_8)
        if (!tmp.renameTo(target)) {
            tmp.copyTo(target, overwrite = true)
            tmp.delete()
        }
    }
}
