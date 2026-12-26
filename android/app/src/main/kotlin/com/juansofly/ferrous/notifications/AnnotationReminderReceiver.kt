package com.juansofly.ferrous.notifications

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * Handles the daily "Annotation of the Day" alarm fire.
 *
 * Enforces opt-in state, non-empty snapshot, same-day deduplication, smart-skip
 * if the user already visited the Annotations tab today, and notification
 * permission before posting a rotating `BigTextStyle` highlight and
 * rescheduling tomorrow's alarm.
 */
class AnnotationReminderReceiver : BroadcastReceiver() {

    companion object {
        private const val TAG = "AnnotationReminderRcv"
    }

    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action
        if (action != null && action != AnnotationReminderScheduler.ACTION_DAILY_REMINDER) {
            return
        }

        val appContext = context.applicationContext
        val pendingResult = goAsync()

        CoroutineScope(SupervisorJob() + Dispatchers.IO).launch {
            try {
                handleAlarmFire(appContext)
            } catch (e: Exception) {
                Log.e(TAG, "Failed handling daily annotation reminder alarm: ${e.message}", e)
            } finally {
                pendingResult.finish()
            }
        }
    }

    private fun handleAlarmFire(appContext: Context) {
        val store = AnnotationReminderStore(appContext)
        val config = store.readConfig()
        val snapshot = store.loadSnapshot()

        if (!config.enabled || snapshot.isEmpty()) {
            AnnotationReminderScheduler.cancel(appContext)
            return
        }

        val today = AnnotationReminderStore.todayDateKey()

        if (config.lastNotifiedDate == today) {
            Log.d(TAG, "Already notified today ($today); rescheduling for tomorrow")
            AnnotationReminderScheduler.syncSchedule(appContext, forceNextDay = true)
            return
        }

        if (config.skipIfViewedToday && config.lastViewedDate == today) {
            Log.d(TAG, "Smart-skipping daily annotation reminder: user already viewed annotations today ($today)")
            AnnotationReminderScheduler.syncSchedule(appContext, forceNextDay = true)
            return
        }

        if (!AnnotationReminderNotifier.canPostNotifications(appContext)) {
            Log.w(TAG, "Skipping daily annotation reminder: notification permission or channel disabled")
            AnnotationReminderScheduler.syncSchedule(appContext, forceNextDay = true)
            return
        }

        val picked = store.selectNextAnnotation(snapshot, advanceRotation = true)
        if (picked != null) {
            val posted = AnnotationReminderNotifier.showNotification(appContext, picked)
            if (posted) {
                store.setLastNotifiedDate(today)
            }
        }

        AnnotationReminderScheduler.syncSchedule(appContext, forceNextDay = true)
    }
}
