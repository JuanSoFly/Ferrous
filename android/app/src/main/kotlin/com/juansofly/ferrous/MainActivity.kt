package com.juansofly.ferrous

import android.app.ActivityManager
import android.content.Intent
import android.graphics.BitmapFactory
import android.os.Build
import android.os.Bundle
import android.util.Log

/**
 * Primary full-screen Activity for Ferrous.
 *
 * Shares the application-owned [io.flutter.embedding.engine.FlutterEngine] via
 * [SharedEngineHostActivity] + [FerrousEngineHost] so switching between
 * [MainActivity] and [BubbleCanvasActivity] preserves one Dart isolate and
 * Hive database instance cleanly.
 */
class MainActivity : SharedEngineHostActivity() {

    companion object {
        private const val TAG = "MainActivity"
    }

    override val hostMode: FerrousEngineHost.HostMode = FerrousEngineHost.HostMode.MAIN

    override val isTransparentHost: Boolean = false

    override val switchLaunchThemeFromMetaData: Boolean = true

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        engineHost.registerMainActivity(this)
        ferrousApp.handleAnnotationReminderIntent(intent)

        // Set task description for recent apps/task switcher icon.
        // Without this, Android may show a generic icon in the recent apps view.
        try {
            val taskDescription = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                ActivityManager.TaskDescription(
                    getString(R.string.app_name),
                    R.mipmap.ic_launcher,
                )
            } else {
                val icon = BitmapFactory.decodeResource(resources, R.mipmap.ic_launcher)
                @Suppress("DEPRECATION")
                ActivityManager.TaskDescription(
                    getString(R.string.app_name),
                    icon,
                )
            }
            setTaskDescription(taskDescription)
        } catch (e: Exception) {
            Log.e(TAG, "Failed to set task description", e)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        ferrousApp.handleAnnotationReminderIntent(intent)
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (!isChangingConfigurations && !isFinishing) {
            ferrousApp.notifyMainActivityUserLeaveHint()
        }
    }

    override fun onDestroy() {
        engineHost.unregisterMainActivity(this)
        super.onDestroy()
    }
}
