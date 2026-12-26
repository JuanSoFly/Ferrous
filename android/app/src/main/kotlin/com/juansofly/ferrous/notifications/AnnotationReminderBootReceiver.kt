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
 * Reschedules active daily annotation reminders after device reboot, system
 * clock or timezone changes, or app updates.
 */
class AnnotationReminderBootReceiver : BroadcastReceiver() {

    companion object {
        private const val TAG = "AnnotationReminderBoot"

        private val ALLOWED_ACTIONS = setOf(
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
        )
    }

    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action !in ALLOWED_ACTIONS) return

        val appContext = context.applicationContext
        val pendingResult = goAsync()

        CoroutineScope(SupervisorJob() + Dispatchers.IO).launch {
            try {
                Log.d(TAG, "Rescheduling daily annotation reminder after $action")
                AnnotationReminderScheduler.syncSchedule(appContext, forceNextDay = false)
            } catch (e: Exception) {
                Log.e(TAG, "Failed rescheduling after $action: ${e.message}", e)
            } finally {
                pendingResult.finish()
            }
        }
    }
}
