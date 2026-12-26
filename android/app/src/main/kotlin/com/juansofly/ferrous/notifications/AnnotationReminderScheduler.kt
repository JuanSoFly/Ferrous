package com.juansofly.ferrous.notifications

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.util.Log
import java.util.Calendar
import java.util.Date

/**
 * Schedules or cancels the daily "Annotation of the Day" alarm using
 * [AlarmManager.setAndAllowWhileIdle] (no `SCHEDULE_EXACT_ALARM` special
 * permission needed on Android 12–16).
 */
object AnnotationReminderScheduler {

    private const val TAG = "AnnotationReminderSched"

    const val ALARM_REQUEST_CODE = 4302
    const val ACTION_DAILY_REMINDER = "com.juansofly.ferrous.action.DAILY_ANNOTATION_REMINDER"

    private const val MIN_LEAD_TIME_MILLIS = 60_000L

    fun computeNextTriggerMillis(
        hour: Int,
        minute: Int,
        nowMillis: Long = System.currentTimeMillis(),
        forceNextDay: Boolean = false,
        alreadyNotifiedToday: Boolean = false,
    ): Long {
        val calendar = Calendar.getInstance().apply {
            timeInMillis = nowMillis
            set(Calendar.HOUR_OF_DAY, hour.coerceIn(0, 23))
            set(Calendar.MINUTE, minute.coerceIn(0, 59))
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }

        if (forceNextDay || alreadyNotifiedToday || calendar.timeInMillis <= nowMillis + MIN_LEAD_TIME_MILLIS) {
            calendar.add(Calendar.DAY_OF_YEAR, 1)
        }
        return calendar.timeInMillis
    }

    fun syncSchedule(context: Context, forceNextDay: Boolean = false) {
        val appContext = context.applicationContext
        val store = AnnotationReminderStore(appContext)
        val config = store.readConfig()

        if (!config.enabled || config.annotationCount <= 0) {
            cancel(appContext)
            return
        }

        val alarmManager = appContext.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
        if (alarmManager == null) {
            Log.w(TAG, "AlarmManager unavailable; cannot schedule daily annotation reminder")
            return
        }

        val nowMillis = System.currentTimeMillis()
        val todayKey = AnnotationReminderStore.todayDateKey(nowMillis)
        val alreadyNotifiedToday = config.lastNotifiedDate == todayKey

        val nextTriggerMillis = computeNextTriggerMillis(
            hour = config.hour,
            minute = config.minute,
            nowMillis = nowMillis,
            forceNextDay = forceNextDay,
            alreadyNotifiedToday = alreadyNotifiedToday,
        )

        val pendingIntent = buildAlarmPendingIntent(
            context = appContext,
            flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        ) ?: return

        alarmManager.setAndAllowWhileIdle(
            AlarmManager.RTC_WAKEUP,
            nextTriggerMillis,
            pendingIntent,
        )
        Log.d(TAG, "Scheduled daily annotation reminder for ${Date(nextTriggerMillis)}")
    }

    fun cancel(context: Context) {
        val appContext = context.applicationContext
        val alarmManager = appContext.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
        val existing = buildAlarmPendingIntent(
            context = appContext,
            flags = PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE,
        )
        if (existing != null) {
            alarmManager?.cancel(existing)
            existing.cancel()
            Log.d(TAG, "Cancelled daily annotation reminder alarm")
        }
    }

    private fun buildAlarmPendingIntent(context: Context, flags: Int): PendingIntent? {
        val intent = Intent(context, AnnotationReminderReceiver::class.java).apply {
            action = ACTION_DAILY_REMINDER
        }
        return PendingIntent.getBroadcast(
            context,
            ALARM_REQUEST_CODE,
            intent,
            flags,
        )
    }
}
