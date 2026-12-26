package com.juansofly.ferrous.bubble

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.juansofly.ferrous.FerrousApplication
import com.juansofly.ferrous.FerrousEngineHost
import com.juansofly.ferrous.MainActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Bidirectional platform channel (`com.juansofly.ferrous/bubbles`) bridging
 * Ferrous's Dart bubble session/TTS/memory layers with native Android overlay
 * windowing, foreground service lifecycle, permissions, audio focus, and
 * thermal status events.
 */
class BubbleChannel(
    private val app: FerrousApplication,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    companion object {
        private const val TAG = "BubbleChannel"
        const val CHANNEL_NAME = "com.juansofly.ferrous/bubbles"
        const val EXTRA_PROMOTE_BOOK_ID = "promote_book_id"
        private const val REQUEST_CODE_POST_NOTIFICATIONS = 2201
    }

    private val appContext: Context = app.applicationContext
    private val engineHost: FerrousEngineHost = app.engineHost
    private val mainHandler = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(messenger, CHANNEL_NAME)

    val audioFocusManager = TtsAudioFocusManager(appContext) { event ->
        notifyAudioFocusChanged(event)
    }

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "hasOverlayPermission" -> {
                result.success(Settings.canDrawOverlays(appContext))
            }

            "requestOverlayPermission" -> {
                result.success(openOverlayPermissionSettings())
            }

            "hasNotificationPermission" -> {
                result.success(hasNotificationPermission())
            }

            "requestNotificationPermission" -> {
                result.success(requestNotificationPermission())
            }

            "openBatteryOptimizationInfo" -> {
                val openSettings = call.argument<Boolean>("openSettings") ?: true
                result.success(queryOrOpenBatteryOptimizationInfo(openSettings))
            }

            "openAppDetailsSettings" -> {
                result.success(openAppDetailsSettings())
            }

            "enterBubbleSession" -> {
                handleEnterBubbleSession(call, result)
            }

            "updateBubbleHead" -> {
                handleUpdateBubbleHead(call, result)
            }

            "collapseBubble" -> {
                handleCollapseBubble(result)
            }

            "promoteToFullApp" -> {
                handlePromoteToFullApp(call, result)
            }

            "closeAllBubblesAndExit" -> {
                handleCloseAllBubblesAndExit(call, result)
            }

            "setTtsForegroundActive" -> {
                handleSetTtsForegroundActive(call, result)
            }

            "getNativeOverlayState" -> {
                val service = BubbleOverlayService.instance
                result.success(
                    mapOf(
                        "isServiceRunning" to (service != null),
                        "isCanvasVisible" to (engineHost.currentHostMode == FerrousEngineHost.HostMode.BUBBLE),
                        "isExpanding" to (service?.isExpandedOrExpanding == true),
                        "hostMode" to engineHost.currentHostMode.name.lowercase(),
                        "isSuppressedForMainApp" to (service?.isSuppressedForMain == true),
                    ),
                )
            }

            else -> result.notImplemented()
        }
    }

    // --- Dart -> Kotlin handlers ---

    private fun handleEnterBubbleSession(call: MethodCall, result: MethodChannel.Result) {
        if (!Settings.canDrawOverlays(appContext)) {
            Log.w(TAG, "enterBubbleSession rejected: SYSTEM_ALERT_WINDOW not granted")
            result.success(false)
            return
        }

        val state = parseHeadState(call)
        val startExpanded = call.argument<Boolean>("startExpanded") ?: false

        try {
            BubbleOverlayService.startSession(
                context = appContext,
                state = state,
                startExpanded = startExpanded,
            )

            // Only move MainActivity to back when collapsing directly into the head.
            // When startExpanded is true, FerrousEngineHost.attach() moves MainActivity
            // to back AFTER BubbleCanvasActivity claims ownership, preserving BAL safety
            // and avoiding a spurious appIsPaused() race.
            var moveFailed = false
            if (!startExpanded && engineHost.currentHostMode == FerrousEngineHost.HostMode.MAIN) {
                val moved = (engineHost.currentActivity as? MainActivity)?.moveTaskToBack(true) ?: false
                moveFailed = !moved
            }
            result.success(true)
            if (moveFailed) {
                Log.w(TAG, "moveTaskToBack(true) returned false; keeping MainActivity in suspended mode")
                mainHandler.post {
                    notifyHostModeChanged(FerrousEngineHost.HostMode.MAIN)
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "enterBubbleSession failed: ${e.message}", e)
            result.error("BUBBLE_START_FAILED", e.message, null)
        }
    }

    private fun handleUpdateBubbleHead(call: MethodCall, result: MethodChannel.Result) {
        val state = parseHeadState(call)
        BubbleOverlayService.instance?.updateHeadState(state)
        result.success(true)
    }

    private fun handleCollapseBubble(result: MethodChannel.Result) {
        // Re-show the native collapsed head BEFORE finishing BubbleCanvasActivity
        // so there is zero visual gap during collapse.
        BubbleOverlayService.instance?.showHeadForCollapse()
        engineHost.finishBubbleCanvasIfRunning()
        result.success(true)
    }

    private fun handlePromoteToFullApp(call: MethodCall, result: MethodChannel.Result) {
        val bookId = call.argument<String>("bookId") ?: ""
        val keepRemainingBubbles = call.argument<Boolean>("keepRemainingBubbles") ?: false

        val keepRemaining = keepRemainingBubbles && BubbleOverlayService.isRunning
        if (keepRemaining) {
            // Suppress restoring the native head during the brief transition so it
            // does not flash over MainActivity before HostMode.MAIN hides it.
            BubbleOverlayService.instance?.prepareForPromoteOrShutdown()
            engineHost.finishBubbleCanvasIfRunning()
        } else {
            BubbleOverlayService.instance?.prepareForPromoteOrShutdown()
            BubbleOverlayService.stop(appContext)
            engineHost.finishBubbleCanvasIfRunning()
        }

        try {
            val intent = Intent(appContext, MainActivity::class.java).apply {
                addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP,
                )
                if (bookId.isNotEmpty()) {
                    putExtra(EXTRA_PROMOTE_BOOK_ID, bookId)
                }
            }
            appContext.startActivity(intent)
            result.success(true)
        } catch (e: Exception) {
            Log.e(TAG, "promoteToFullApp failed: ${e.message}", e)
            if (keepRemaining) {
                BubbleOverlayService.instance?.showHeadForCollapse()
            }
            result.error("PROMOTE_FAILED", e.message, null)
        }
    }

    private fun handleCloseAllBubblesAndExit(call: MethodCall, result: MethodChannel.Result) {
        val closeMainApp = call.argument<Boolean>("closeMainApp") ?: false
        val preserveAudioFocus = call.argument<Boolean>("preserveAudioFocus") ?: false

        if (!preserveAudioFocus) {
            audioFocusManager.abandonFocus()
        }
        BubbleOverlayService.instance?.prepareForPromoteOrShutdown()
        BubbleOverlayService.stop(appContext)
        engineHost.finishBubbleCanvasIfRunning()

        if (closeMainApp) {
            engineHost.finishMainActivityIfBackgrounded()
        }

        result.success(true)
    }

    private fun handleSetTtsForegroundActive(call: MethodCall, result: MethodChannel.Result) {
        val active = call.argument<Boolean>("active") ?: false
        val title = call.argument<String>("title") ?: ""
        val isPlaying = call.argument<Boolean>("isPlaying") ?: false

        if (active && isPlaying) {
            audioFocusManager.requestFocus()
        } else if (!active) {
            audioFocusManager.abandonFocus()
        }

        BubbleOverlayService.instance?.updateTtsForegroundState(
            active = active,
            title = title,
            isPlaying = isPlaying,
        )
        result.success(true)
    }

    private fun parseHeadState(call: MethodCall): BubbleHeadState {
        // Note: Flutter StandardMessageCodec sends ARGB ints >= 0x80000000 as Long.
        val accentColor = (call.argument<Number>("accentColor"))?.toInt()
            ?: BubbleHeadState.DEFAULT_ACCENT_COLOR
        val count = ((call.argument<Number>("count"))?.toInt() ?: 1).coerceAtLeast(1)
        val surfaceColor = (call.argument<Number>("surfaceColor"))?.toInt()
        val borderColor = (call.argument<Number>("borderColor"))?.toInt()

        return BubbleHeadState(
            activeBookId = call.argument<String>("activeBookId") ?: "",
            title = call.argument<String>("title") ?: "Ferrous",
            coverPath = call.argument<String>("coverPath"),
            count = count,
            isTtsPlaying = call.argument<Boolean>("isTtsPlaying") ?: false,
            isEInk = call.argument<Boolean>("isEInk") ?: false,
            accentColor = accentColor,
            autoTuckEnabled = call.argument<Boolean>("autoTuckEnabled") ?: true,
            themeName = call.argument<String>("themeName"),
            surfaceColor = surfaceColor,
            borderColor = borderColor,
            cornerStyle = call.argument<String>("cornerStyle"),
        )
    }

    // --- Permission & OEM settings helpers ---

    private fun hasNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            return true
        }
        return ContextCompat.checkSelfPermission(
            appContext,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun requestNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            return true
        }
        if (hasNotificationPermission()) {
            return true
        }
        val activity = engineHost.currentActivity
        if (activity != null && !activity.isFinishing && !activity.isDestroyed) {
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                REQUEST_CODE_POST_NOTIFICATIONS,
            )
            return true
        }
        return openAppDetailsSettings()
    }

    private fun openOverlayPermissionSettings(): Boolean {
        val packageUri = Uri.parse("package:${appContext.packageName}")
        val overlayIntent = Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, packageUri).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return tryStartSettingsIntent(overlayIntent) || openAppDetailsSettings()
    }

    private fun queryOrOpenBatteryOptimizationInfo(openSettings: Boolean): Map<String, Any> {
        val powerManager = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
        val isIgnoring = try {
            powerManager?.isIgnoringBatteryOptimizations(appContext.packageName) ?: true
        } catch (_: Exception) {
            true
        }

        var opened = false
        if (openSettings) {
            val batteryIntent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            opened = tryStartSettingsIntent(batteryIntent) || openAppDetailsSettings()
        }

        return mapOf(
            "isIgnoringBatteryOptimizations" to isIgnoring,
            "manufacturer" to (Build.MANUFACTURER ?: ""),
            "sdkInt" to Build.VERSION.SDK_INT,
            "openedSettings" to opened,
        )
    }

    private fun openAppDetailsSettings(): Boolean {
        val intent = Intent(
            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.parse("package:${appContext.packageName}"),
        ).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return tryStartSettingsIntent(intent)
    }

    private fun tryStartSettingsIntent(intent: Intent): Boolean {
        return try {
            appContext.startActivity(intent)
            true
        } catch (e: Exception) {
            Log.w(TAG, "Unable to launch settings intent ${intent.action}: ${e.message}")
            false
        }
    }

    // --- Kotlin -> Dart event notifications ---

    fun notifyExpandRequested(
        headScreenX: Double,
        headScreenY: Double,
        onComplete: (() -> Unit)? = null,
    ) {
        val args = mapOf(
            "headScreenX" to headScreenX,
            "headScreenY" to headScreenY,
        )
        invokeOnMainThread("onExpandRequested", args) { _ ->
            onComplete?.invoke()
        }
    }

    fun notifyCollapsedStackDismissed(onHandled: ((Boolean) -> Unit)? = null) {
        invokeOnMainThread("onCollapsedStackDismissed", null) { handled ->
            onHandled?.invoke(handled)
        }
    }

    fun notifyUserLeaveHint() {
        invokeOnMainThread("onUserLeaveHint", null)
    }

    fun notifyAudioFocusChanged(event: String) {
        invokeOnMainThread("onAudioFocusChanged", mapOf("event" to event))
    }

    fun notifyThermalStatusChanged(level: Int) {
        invokeOnMainThread("onThermalStatusChanged", mapOf("level" to level))
    }

    fun notifyNotificationTtsAction(action: String) {
        invokeOnMainThread("onNotificationTtsAction", mapOf("action" to action))
    }

    fun notifyHostModeChanged(mode: FerrousEngineHost.HostMode) {
        invokeOnMainThread("onHostModeChanged", mapOf("mode" to mode.name.lowercase()))
    }

    private fun invokeOnMainThread(
        method: String,
        arguments: Any?,
        onResult: ((handled: Boolean) -> Unit)? = null,
    ) {
        val dispatch = Runnable {
            try {
                channel.invokeMethod(
                    method,
                    arguments,
                    object : MethodChannel.Result {
                        override fun success(result: Any?) {
                            onResult?.invoke(true)
                        }

                        override fun error(
                            errorCode: String,
                            errorMessage: String?,
                            errorDetails: Any?,
                        ) {
                            Log.w(TAG, "Dart handler error for $method: $errorCode $errorMessage")
                            onResult?.invoke(false)
                        }

                        override fun notImplemented() {
                            onResult?.invoke(false)
                        }
                    },
                )
            } catch (e: Exception) {
                Log.w(TAG, "Failed to invoke $method on Dart channel: ${e.message}")
                onResult?.invoke(false)
            }
        }

        if (Looper.myLooper() == Looper.getMainLooper()) {
            dispatch.run()
        } else {
            mainHandler.post(dispatch)
        }
    }
}
