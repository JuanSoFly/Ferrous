package com.juansofly.ferrous.notifications

import android.Manifest
import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.juansofly.ferrous.MainActivity
import com.juansofly.ferrous.R

/**
 * Builds and posts expandable `BigTextStyle` daily "Annotation of the Day"
 * notifications so users can read the full highlight and note directly in the
 * Android notification shade, or tap to jump straight to the detail sheet.
 */
object AnnotationReminderNotifier {

    private const val TAG = "AnnotationReminderNotif"

    const val CHANNEL_ID = "ferrous_annotation_daily_channel"
    const val NOTIFICATION_ID = 4301
    const val EXTRA_OPEN_ANNOTATION_ID = "com.juansofly.ferrous.extra.OPEN_ANNOTATION_ID"
    const val EXTRA_OPEN_ANNOTATION_BOOK_ID = "com.juansofly.ferrous.extra.OPEN_ANNOTATION_BOOK_ID"
    const val MAX_BIG_TEXT_CHARS = 4000

    private const val TAP_REQUEST_CODE = 4303
    private const val TRUNCATION_SUFFIX = "\u2026\n(Tap to read full annotation)"
    private val HORIZONTAL_WHITESPACE_REGEX = Regex("[ \\t\\u000B\\f]+")
    private val EXCESS_NEWLINES_REGEX = Regex("\\n{3,}")
    private val COLLAPSE_WHITESPACE_REGEX = Regex("\\s+")

    fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        val existing = manager.getNotificationChannel(CHANNEL_ID)
        if (existing != null) return

        val channel = NotificationChannel(
            CHANNEL_ID,
            "Daily Annotation Reminders",
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            description = "Daily Annotation of the Day reading highlights and notes"
        }
        manager.createNotificationChannel(channel)
    }

    fun isChannelEnabled(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return true
        ensureChannel(context)
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return true
        val channel = manager.getNotificationChannel(CHANNEL_ID) ?: return true
        return channel.importance != NotificationManager.IMPORTANCE_NONE
    }

    fun hasPostNotificationsPermission(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
    }

    fun canPostNotifications(context: Context): Boolean {
        if (!hasPostNotificationsPermission(context)) return false
        if (!NotificationManagerCompat.from(context).areNotificationsEnabled()) return false
        return isChannelEnabled(context)
    }

    fun buildBodyText(item: AnnotationSnapshotItem): String {
        val quote = normalizePreservingParagraphs(item.selectedText)
        val note = item.note?.let { normalizePreservingParagraphs(it) }?.takeIf { it.isNotEmpty() }

        val full = if (note != null) {
            "\u201C$quote\u201D\n\nNote:\n$note"
        } else {
            "\u201C$quote\u201D"
        }

        if (full.length <= MAX_BIG_TEXT_CHARS) {
            return full
        }

        val keepLength = (MAX_BIG_TEXT_CHARS - TRUNCATION_SUFFIX.length).coerceAtLeast(0)
        return full.substring(0, keepLength).trimEnd() + TRUNCATION_SUFFIX
    }

    fun buildCollapsedPreview(item: AnnotationSnapshotItem): String {
        val quote = COLLAPSE_WHITESPACE_REGEX.replace(item.selectedText.trim(), " ")
        val note = item.note?.trim()?.takeIf { it.isNotEmpty() }?.let {
            COLLAPSE_WHITESPACE_REGEX.replace(it, " ")
        }
        val preview = if (note != null) {
            "\u201C$quote\u201D \u2022 Note: $note"
        } else {
            "\u201C$quote\u201D"
        }
        return if (preview.length > 240) {
            preview.substring(0, 239).trimEnd() + "\u2026"
        } else {
            preview
        }
    }

    fun buildSummaryText(item: AnnotationSnapshotItem): String {
        val parts = mutableListOf<String>()
        val author = item.bookAuthor.trim()
        if (author.isNotEmpty()) {
            parts.add(author)
        }
        if (item.chapterIndex >= 0) {
            parts.add("Chapter ${item.chapterIndex + 1}")
        }
        return if (parts.isNotEmpty()) {
            parts.joinToString(" \u2022 ")
        } else {
            "Annotation of the Day"
        }
    }

    @SuppressLint("MissingPermission")
    fun showNotification(context: Context, item: AnnotationSnapshotItem): Boolean {
        val appContext = context.applicationContext
        ensureChannel(appContext)
        if (!canPostNotifications(appContext)) {
            Log.w(TAG, "Cannot post daily annotation notification: permission or channel disabled")
            return false
        }

        val tapIntent = Intent(appContext, MainActivity::class.java).apply {
            addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP,
            )
            putExtra(EXTRA_OPEN_ANNOTATION_ID, item.id)
            putExtra(EXTRA_OPEN_ANNOTATION_BOOK_ID, item.bookId)
        }

        val tapPendingIntent = PendingIntent.getActivity(
            appContext,
            TAP_REQUEST_CODE,
            tapIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val title = item.bookTitle.trim().ifEmpty { "Annotation of the Day" }
        val subText = if (item.chapterIndex >= 0) {
            "Ch. ${item.chapterIndex + 1} \u2022 Annotation of the Day"
        } else {
            "Annotation of the Day"
        }
        val collapsedPreview = buildCollapsedPreview(item)
        val fullBody = buildBodyText(item)
        val summaryText = buildSummaryText(item)

        val publicNotification = NotificationCompat.Builder(appContext, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentTitle("Annotation of the Day")
            .setContentText(title)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .build()

        val notification = NotificationCompat.Builder(appContext, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentTitle(title)
            .setSubText(subText)
            .setContentText(collapsedPreview)
            .setStyle(
                NotificationCompat.BigTextStyle()
                    .setBigContentTitle(title)
                    .setSummaryText(summaryText)
                    .bigText(fullBody),
            )
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setAutoCancel(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setPublicVersion(publicNotification)
            .setContentIntent(tapPendingIntent)
            .build()

        return try {
            NotificationManagerCompat.from(appContext).notify(NOTIFICATION_ID, notification)
            true
        } catch (e: SecurityException) {
            Log.w(TAG, "SecurityException posting annotation notification: ${e.message}")
            false
        }
    }

    private fun normalizePreservingParagraphs(text: String): String {
        val unified = text.replace("\r\n", "\n").replace('\r', '\n').trim()
        val lines = unified.split('\n').map { line ->
            HORIZONTAL_WHITESPACE_REGEX.replace(line.trim(), " ")
        }
        return EXCESS_NEWLINES_REGEX.replace(lines.joinToString("\n"), "\n\n").trim()
    }
}
