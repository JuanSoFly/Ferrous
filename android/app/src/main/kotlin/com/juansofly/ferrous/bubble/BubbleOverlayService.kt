package com.juansofly.ferrous.bubble

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.content.res.Configuration
import android.graphics.PointF
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.util.DisplayMetrics
import android.util.Log
import android.view.View
import android.view.WindowInsets
import android.view.WindowManager
import androidx.annotation.RequiresApi
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.juansofly.ferrous.BubbleCanvasActivity
import com.juansofly.ferrous.FerrousApplication
import com.juansofly.ferrous.FerrousEngineHost
import com.juansofly.ferrous.R
import kotlin.math.hypot

/**
 * Foreground [Service] owning the lightweight native collapsed floating bubble
 * head ([BubbleHeadView]), the bottom magnetic dismiss target
 * ([BubbleDismissView]), Android 14-16 `specialUse|mediaPlayback` foreground
 * notification controls, API 29+ thermal status observation, and lockscreen
 * visibility handling.
 *
 * Android 15+ BAL compliance:
 * When the user taps the collapsed bubble head, [BubbleHeadView] remains
 * visibly attached on screen while [BubbleCanvasActivity] starts, and is hidden
 * only after [BubbleCanvasActivity.onFirstFrameDisplayedCallback] fires.
 */
class BubbleOverlayService : Service(), BubbleHeadView.Listener {

    companion object {
        private const val TAG = "BubbleOverlayService"

        private const val NOTIFICATION_CHANNEL_ID = "ferrous_bubble_channel"
        private const val NOTIFICATION_ID = 4201

        private const val ACTION_START_SESSION = "com.juansofly.ferrous.bubble.ACTION_START_SESSION"
        private const val ACTION_STOP_SESSION = "com.juansofly.ferrous.bubble.ACTION_STOP_SESSION"
        private const val ACTION_NOTIFICATION_OPEN = "com.juansofly.ferrous.bubble.ACTION_NOTIFICATION_OPEN"
        private const val ACTION_TOGGLE_HEAD_VISIBILITY = "com.juansofly.ferrous.bubble.ACTION_TOGGLE_HEAD_VISIBILITY"
        private const val ACTION_TTS_TOGGLE = "com.juansofly.ferrous.bubble.ACTION_TTS_TOGGLE"
        private const val ACTION_TTS_STOP = "com.juansofly.ferrous.bubble.ACTION_TTS_STOP"

        private const val EXTRA_BOOK_ID = "extra_book_id"
        private const val EXTRA_TITLE = "extra_title"
        private const val EXTRA_COVER_PATH = "extra_cover_path"
        private const val EXTRA_COUNT = "extra_count"
        private const val EXTRA_IS_TTS_PLAYING = "extra_is_tts_playing"
        private const val EXTRA_IS_EINK = "extra_is_eink"
        private const val EXTRA_ACCENT_COLOR = "extra_accent_color"
        private const val EXTRA_AUTO_TUCK = "extra_auto_tuck"
        private const val EXTRA_START_EXPANDED = "extra_start_expanded"
        private const val EXTRA_THEME_NAME = "extra_theme_name"
        private const val EXTRA_SURFACE_COLOR = "extra_surface_color"
        private const val EXTRA_BORDER_COLOR = "extra_border_color"
        private const val EXTRA_CORNER_STYLE = "extra_corner_style"

        private const val EXPAND_CALLBACK_TIMEOUT_MS = 250L
        private const val DISMISS_SHUTDOWN_FALLBACK_MS = 1_200L

        @Volatile
        var instance: BubbleOverlayService? = null
            private set

        val isRunning: Boolean
            get() = instance != null

        fun startSession(
            context: Context,
            state: BubbleHeadState,
            startExpanded: Boolean,
        ) {
            val appContext = context.applicationContext
            val intent = Intent(appContext, BubbleOverlayService::class.java).apply {
                action = ACTION_START_SESSION
                putExtra(EXTRA_BOOK_ID, state.activeBookId)
                putExtra(EXTRA_TITLE, state.title)
                putExtra(EXTRA_COVER_PATH, state.coverPath)
                putExtra(EXTRA_COUNT, state.count)
                putExtra(EXTRA_IS_TTS_PLAYING, state.isTtsPlaying)
                putExtra(EXTRA_IS_EINK, state.isEInk)
                putExtra(EXTRA_ACCENT_COLOR, state.accentColor)
                putExtra(EXTRA_AUTO_TUCK, state.autoTuckEnabled)
                putExtra(EXTRA_START_EXPANDED, startExpanded)
                state.themeName?.let { putExtra(EXTRA_THEME_NAME, it) }
                state.surfaceColor?.let { putExtra(EXTRA_SURFACE_COLOR, it) }
                state.borderColor?.let { putExtra(EXTRA_BORDER_COLOR, it) }
                state.cornerStyle?.let { putExtra(EXTRA_CORNER_STYLE, it) }
            }
            ContextCompat.startForegroundService(appContext, intent)
        }

        fun stop(context: Context) {
            val running = instance
            if (running != null) {
                running.shutdownService()
            } else {
                context.applicationContext.stopService(
                    Intent(context.applicationContext, BubbleOverlayService::class.java),
                )
            }
        }
    }

    private lateinit var windowManager: WindowManager
    private lateinit var notificationManager: NotificationManager
    private val mainHandler = Handler(Looper.getMainLooper())

    private var headView: BubbleHeadView? = null
    private var dismissView: BubbleDismissView? = null
    private var headAttached: Boolean = false
    private var dismissAttached: Boolean = false

    private var headState: BubbleHeadState = BubbleHeadState()
    private var ttsForegroundActive: Boolean = false
    private var ttsNotificationTitle: String = ""
    private var ttsIsPlaying: Boolean = false

    private var isExpanded: Boolean = false
    private var isExpanding: Boolean = false
    private var isHeadManuallyHidden: Boolean = false
    private var isScreenOff: Boolean = false
    private var isShuttingDown: Boolean = false
    private var isSuppressedForMainApp: Boolean = false
    private var suppressRestoreOnCanvasFinish: Boolean = false

    val isExpandedOrExpanding: Boolean
        get() = (isExpanded || isExpanding) && !isShuttingDown

    val isSuppressedForMain: Boolean
        get() = isSuppressedForMainApp

    private var thermalListenerObj: Any? = null
    private var screenReceiverRegistered: Boolean = false

    private val screenStateReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                Intent.ACTION_SCREEN_OFF -> onScreenTurnedOff()
                Intent.ACTION_USER_PRESENT -> onScreenUnlocked()
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        createNotificationChannelIfNeeded()
        isSuppressedForMainApp =
            FerrousApplication.from(this).engineHost.currentHostMode ==
                FerrousEngineHost.HostMode.MAIN
        registerScreenStateReceiver()
        registerThermalStatusListener()
        bindCanvasActivityCallbacks()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action

        when (action) {
            ACTION_STOP_SESSION -> {
                shutdownService()
                return START_NOT_STICKY
            }
            ACTION_NOTIFICATION_OPEN -> {
                handleNotificationTap()
                return START_REDELIVER_INTENT
            }
            ACTION_TOGGLE_HEAD_VISIBILITY -> {
                toggleManualHeadVisibility()
                return START_REDELIVER_INTENT
            }
            ACTION_TTS_TOGGLE -> {
                FerrousApplication.from(this).bubbleChannel?.notifyNotificationTtsAction("toggle")
                return START_REDELIVER_INTENT
            }
            ACTION_TTS_STOP -> {
                FerrousApplication.from(this).bubbleChannel?.notifyNotificationTtsAction("stop")
                return START_REDELIVER_INTENT
            }
        }

        if (intent != null && intent.hasExtra(EXTRA_TITLE)) {
            headState = BubbleHeadState(
                activeBookId = intent.getStringExtra(EXTRA_BOOK_ID) ?: headState.activeBookId,
                title = intent.getStringExtra(EXTRA_TITLE) ?: headState.title,
                coverPath = intent.getStringExtra(EXTRA_COVER_PATH),
                count = intent.getIntExtra(EXTRA_COUNT, headState.count).coerceAtLeast(1),
                isTtsPlaying = intent.getBooleanExtra(EXTRA_IS_TTS_PLAYING, headState.isTtsPlaying),
                isEInk = intent.getBooleanExtra(EXTRA_IS_EINK, headState.isEInk),
                accentColor = intent.getIntExtra(EXTRA_ACCENT_COLOR, headState.accentColor),
                autoTuckEnabled = intent.getBooleanExtra(EXTRA_AUTO_TUCK, headState.autoTuckEnabled),
                themeName = intent.getStringExtra(EXTRA_THEME_NAME) ?: headState.themeName,
                surfaceColor = if (intent.hasExtra(EXTRA_SURFACE_COLOR)) {
                    intent.getIntExtra(EXTRA_SURFACE_COLOR, 0)
                } else {
                    headState.surfaceColor
                },
                borderColor = if (intent.hasExtra(EXTRA_BORDER_COLOR)) {
                    intent.getIntExtra(EXTRA_BORDER_COLOR, 0)
                } else {
                    headState.borderColor
                },
                cornerStyle = intent.getStringExtra(EXTRA_CORNER_STYLE) ?: headState.cornerStyle,
            )
            if (headState.isTtsPlaying && ttsNotificationTitle.isEmpty()) {
                ttsForegroundActive = true
                ttsIsPlaying = true
                ttsNotificationTitle = headState.title
            }
        }

        val startExpanded = intent?.getBooleanExtra(EXTRA_START_EXPANDED, false) ?: false
        isSuppressedForMainApp = !startExpanded &&
            FerrousApplication.from(this).engineHost.currentHostMode ==
                FerrousEngineHost.HostMode.MAIN

        if (!promoteToForeground()) {
            stopSelf()
            return START_NOT_STICKY
        }

        if (!Settings.canDrawOverlays(this)) {
            Log.w(TAG, "SYSTEM_ALERT_WINDOW permission missing; stopping BubbleOverlayService")
            shutdownService()
            return START_NOT_STICKY
        }

        isShuttingDown = false
        suppressRestoreOnCanvasFinish = false
        isHeadManuallyHidden = false

        ensureOverlayViewsAttached()
        applyHeadStateToViews()

        if (startExpanded) {
            isExpanding = true
            isExpanded = false
            // Keep native head visible until BubbleCanvasActivity renders its first frame (BAL-safe).
            headView?.cancelIdleTuckTimer()
            headView?.restoreFromTuck(immediate = true)
            headView?.visibility = View.VISIBLE
            launchBubbleCanvasActivity()
        } else {
            isExpanded = false
            isExpanding = false
            if (!isScreenOff && !isSuppressedForMainApp) {
                headView?.visibility = View.VISIBLE
                headView?.restoreFromTuck(immediate = true)
                headView?.scheduleIdleTuckTimer()
            } else if (isSuppressedForMainApp) {
                headView?.cancelAllAnimations()
                headView?.visibility = View.GONE
            }
        }

        return START_REDELIVER_INTENT
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        val bounds = getDisplayBounds()
        headView?.repositionForDisplayBounds(bounds)
        updateDismissViewLayoutForBounds(bounds)
    }

    override fun onDestroy() {
        isShuttingDown = true
        mainHandler.removeCallbacksAndMessages(null)
        unbindCanvasActivityCallbacks()
        unregisterThermalStatusListener()
        unregisterScreenStateReceiver()
        detachOverlayViews()
        if (instance === this) {
            instance = null
        }
        super.onDestroy()
    }

    // --- Public API invoked by FerrousEngineHost & BubbleChannel ---

    fun onHostModeChanged(mode: FerrousEngineHost.HostMode) {
        val apply = Runnable {
            if (isShuttingDown) return@Runnable
            when (mode) {
                FerrousEngineHost.HostMode.MAIN -> {
                    isSuppressedForMainApp = true
                    isExpanded = false
                    isExpanding = false
                    headView?.cancelAllAnimations()
                    headView?.cancelIdleTuckTimer()
                    headView?.visibility = View.GONE
                    dismissView?.hide(immediate = true)
                    refreshForegroundNotification()
                }
                FerrousEngineHost.HostMode.NONE -> {
                    if (isSuppressedForMainApp) {
                        isSuppressedForMainApp = false
                    }
                    if (!isShuttingDown &&
                        !isExpanded &&
                        !isExpanding &&
                        !isHeadManuallyHidden &&
                        !isScreenOff &&
                        Settings.canDrawOverlays(this)
                    ) {
                        ensureOverlayViewsAttached()
                        headView?.visibility = View.VISIBLE
                        headView?.restoreFromTuck(immediate = true)
                        headView?.scheduleIdleTuckTimer()
                    }
                    refreshForegroundNotification()
                }
                FerrousEngineHost.HostMode.BUBBLE -> {
                    isSuppressedForMainApp = false
                }
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            apply.run()
        } else {
            mainHandler.post(apply)
        }
    }

    fun updateHeadState(newState: BubbleHeadState) {
        mainHandler.post {
            if (isShuttingDown) return@post
            headState = newState
            applyHeadStateToViews()
            refreshForegroundNotification()
        }
    }

    fun updateTtsForegroundState(active: Boolean, title: String, isPlaying: Boolean) {
        mainHandler.post {
            if (isShuttingDown) return@post
            val typeChanged = ttsForegroundActive != active
            ttsForegroundActive = active
            ttsIsPlaying = active && isPlaying
            ttsNotificationTitle = if (title.isNotBlank()) title else headState.title

            if (headState.isTtsPlaying != ttsIsPlaying) {
                headState = headState.copy(isTtsPlaying = ttsIsPlaying)
                headView?.updateState(headState)
            }

            if (typeChanged) {
                promoteToForeground()
            } else {
                refreshForegroundNotification()
            }
        }
    }

    /**
     * Re-shows the native collapsed head immediately prior to finishing
     * [BubbleCanvasActivity] so collapse transitions cleanly with zero blink.
     */
    fun showHeadForCollapse() {
        mainHandler.post {
            if (isShuttingDown) return@post
            isExpanded = false
            isExpanding = false
            isHeadManuallyHidden = false
            suppressRestoreOnCanvasFinish = false

            ensureOverlayViewsAttached()
            applyHeadStateToViews()

            if (!isScreenOff && !isSuppressedForMainApp) {
                headView?.visibility = View.VISIBLE
                headView?.restoreFromTuck(immediate = true)
                headView?.scheduleIdleTuckTimer()
            }
            refreshForegroundNotification()
        }
    }

    /**
     * Suppresses automatic restoration of the collapsed head when
     * [BubbleCanvasActivity] finishes (used when promoting to [MainActivity]
     * or shutting down all bubbles).
     */
    fun prepareForPromoteOrShutdown() {
        suppressRestoreOnCanvasFinish = true
    }

    fun shutdownService() {
        mainHandler.post {
            if (isShuttingDown) return@post
            isShuttingDown = true
            suppressRestoreOnCanvasFinish = true
            detachOverlayViews()
            stopForegroundCompat()
            stopSelf()
        }
    }

    // --- BubbleHeadView.Listener ---

    override fun onTapped(headCenterScreenX: Float, headCenterScreenY: Float) {
        if (isShuttingDown || isExpanding) return
        requestExpandFromCollapsedHead(headCenterScreenX, headCenterScreenY)
    }

    override fun onDragStarted() {
        if (isShuttingDown) return
        dismissView?.updateState(
            bookCount = headState.count,
            isEInk = headState.isEInk,
            themeName = headState.themeName,
            surfaceColor = headState.surfaceColor,
            borderColor = headState.borderColor,
            cornerStyle = headState.cornerStyle,
        )
        dismissView?.show()
    }

    override fun onDragMoved(headCenterScreenX: Float, headCenterScreenY: Float): PointF? {
        val dismiss = dismissView ?: return null
        val bounds = getDisplayBounds()
        val targetCenter = dismiss.getTargetCenterInScreen(
            screenWidth = bounds.screenWidth,
            screenHeight = bounds.screenHeight,
            bottomInsetPx = bounds.bottomInset,
        )
        val distance = hypot(
            (headCenterScreenX - targetCenter.x).toDouble(),
            (headCenterScreenY - targetCenter.y).toDouble(),
        ).toFloat()

        val insideMagneticZone = distance <= dismiss.magneticRadiusPx
        dismiss.setHovered(insideMagneticZone)
        return if (insideMagneticZone) targetCenter else null
    }

    override fun onDragEnded(droppedOnDismiss: Boolean) {
        dismissView?.hide()
        if (!droppedOnDismiss) return

        // Hide the collapsed head immediately for crisp user feedback
        headView?.cancelAllAnimations()
        headView?.visibility = View.GONE

        val app = FerrousApplication.from(this)
        val channel = app.bubbleChannel
        if (channel == null) {
            shutdownService()
            return
        }

        var fallbackTriggered = false
        val fallbackShutdown = Runnable {
            if (!isShuttingDown) {
                fallbackTriggered = true
                shutdownService()
            }
        }
        mainHandler.postDelayed(fallbackShutdown, DISMISS_SHUTDOWN_FALLBACK_MS)

        channel.notifyCollapsedStackDismissed(
            onHandled = { handledByDart ->
                if (!handledByDart && !fallbackTriggered) {
                    mainHandler.removeCallbacks(fallbackShutdown)
                    shutdownService()
                }
            },
        )
    }

    override fun getDisplayBounds(): DisplayBounds {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Api30DisplayHelper.getDisplayBounds(windowManager)
        } else {
            val metrics = DisplayMetrics()
            @Suppress("DEPRECATION")
            windowManager.defaultDisplay?.getRealMetrics(metrics)
            val width = if (metrics.widthPixels > 0) metrics.widthPixels else resources.displayMetrics.widthPixels
            val height = if (metrics.heightPixels > 0) metrics.heightPixels else resources.displayMetrics.heightPixels
            DisplayBounds(
                screenWidth = width,
                screenHeight = height,
                topInset = getDimensionPixelSizeByName("status_bar_height"),
                bottomInset = getDimensionPixelSizeByName("navigation_bar_height"),
            )
        }
    }

    // --- BAL-safe expand & BubbleCanvasActivity handoff ---

    private fun requestExpandFromCollapsedHead(headScreenX: Float, headScreenY: Float) {
        isExpanding = true
        suppressRestoreOnCanvasFinish = false

        // CRITICAL for Android 15+ BAL: Keep the native overlay head VISIBLE
        // while calling startActivity(BubbleCanvasActivity). It is hidden only
        // once BubbleCanvasActivity reports onFlutterUiDisplayed().
        headView?.cancelIdleTuckTimer()
        headView?.restoreFromTuck(immediate = true)
        if (headView?.visibility != View.VISIBLE && !isScreenOff && !isSuppressedForMainApp) {
            headView?.visibility = View.VISIBLE
        }

        val app = FerrousApplication.from(this)
        app.ensureEngineInitialized()
        val channel = app.bubbleChannel

        var launched = false
        val launchOnce = {
            if (!launched && !isShuttingDown) {
                launched = true
                launchBubbleCanvasActivity()
            }
        }

        if (channel == null) {
            launchOnce()
            return
        }

        val timeoutRunnable = Runnable { launchOnce() }
        mainHandler.postDelayed(timeoutRunnable, EXPAND_CALLBACK_TIMEOUT_MS)

        channel.notifyExpandRequested(
            headScreenX = headScreenX.toDouble(),
            headScreenY = headScreenY.toDouble(),
            onComplete = {
                mainHandler.removeCallbacks(timeoutRunnable)
                launchOnce()
            },
        )
    }

    private fun launchBubbleCanvasActivity() {
        try {
            val intent = BubbleCanvasActivity.createLaunchIntent(this)
            startActivity(intent)
        } catch (e: Exception) {
            Log.e(TAG, "Failed to launch BubbleCanvasActivity: ${e.message}", e)
            isExpanding = false
            isExpanded = false
            val app = FerrousApplication.from(this)
            if (app.engineHost.currentHostMode == FerrousEngineHost.HostMode.MAIN) {
                isSuppressedForMainApp = true
                headView?.cancelAllAnimations()
                headView?.visibility = View.GONE
                refreshForegroundNotification()
                app.bubbleChannel?.notifyHostModeChanged(FerrousEngineHost.HostMode.MAIN)
            } else if (!isScreenOff && !isHeadManuallyHidden && !isSuppressedForMainApp) {
                headView?.visibility = View.VISIBLE
                headView?.scheduleIdleTuckTimer()
            }
        }
    }

    private fun bindCanvasActivityCallbacks() {
        BubbleCanvasActivity.onFirstFrameDisplayedCallback = {
            mainHandler.post { onBubbleCanvasFirstFrameDisplayed() }
        }
        BubbleCanvasActivity.onBubbleCanvasFinishedCallback = {
            mainHandler.post { onBubbleCanvasFinished() }
        }
    }

    private fun unbindCanvasActivityCallbacks() {
        BubbleCanvasActivity.onFirstFrameDisplayedCallback = null
        BubbleCanvasActivity.onBubbleCanvasFinishedCallback = null
    }

    private fun onBubbleCanvasFirstFrameDisplayed() {
        if (isShuttingDown) return
        isExpanded = true
        isExpanding = false
        // Safe to hide the collapsed native head now that BubbleCanvasActivity
        // has drawn its first Flutter frame (BAL-safe + zero visual flicker).
        headView?.cancelAllAnimations()
        headView?.visibility = View.GONE
        dismissView?.hide(immediate = true)
    }

    private fun onBubbleCanvasFinished() {
        if (isShuttingDown) return
        isExpanded = false
        isExpanding = false
        if (suppressRestoreOnCanvasFinish) {
            suppressRestoreOnCanvasFinish = false
            return
        }
        if (!isHeadManuallyHidden && !isScreenOff && !isSuppressedForMainApp) {
            headView?.visibility = View.VISIBLE
            headView?.restoreFromTuck(immediate = true)
            headView?.scheduleIdleTuckTimer()
        }
    }

    // --- Screen lock / unlock & notification actions ---

    private fun onScreenTurnedOff() {
        isScreenOff = true
        headView?.cancelAllAnimations()
        headView?.visibility = View.GONE
        dismissView?.hide(immediate = true)
    }

    private fun onScreenUnlocked() {
        isScreenOff = false
        if (!isExpanded && !isExpanding && !isHeadManuallyHidden && !isShuttingDown && !isSuppressedForMainApp) {
            headView?.visibility = View.VISIBLE
            headView?.restoreFromTuck(immediate = true)
            headView?.scheduleIdleTuckTimer()
        }
    }

    private fun handleNotificationTap() {
        if (isShuttingDown) return
        if (isHeadManuallyHidden) {
            isHeadManuallyHidden = false
            refreshForegroundNotification()
        }
        val center = headView?.getHeadCenterOnScreen() ?: PointF(0f, 0f)
        if (!isExpanded) {
            requestExpandFromCollapsedHead(center.x, center.y)
        } else {
            launchBubbleCanvasActivity()
        }
    }

    private fun toggleManualHeadVisibility() {
        if (isShuttingDown) return
        isHeadManuallyHidden = !isHeadManuallyHidden
        if (isHeadManuallyHidden) {
            headView?.cancelAllAnimations()
            headView?.visibility = View.GONE
            dismissView?.hide(immediate = true)
        } else if (!isExpanded && !isExpanding && !isScreenOff && !isSuppressedForMainApp) {
            ensureOverlayViewsAttached()
            headView?.visibility = View.VISIBLE
            headView?.restoreFromTuck(immediate = true)
            headView?.scheduleIdleTuckTimer()
        }
        refreshForegroundNotification()
    }

    // --- Overlay WindowManager attachment ---

    private fun ensureOverlayViewsAttached() {
        val bounds = getDisplayBounds()

        if (dismissView == null) {
            dismissView = BubbleDismissView(this)
        }
        if (!dismissAttached) {
            try {
                windowManager.addView(dismissView, dismissView!!.createWindowLayoutParams(bounds.bottomInset))
                dismissAttached = true
            } catch (e: Exception) {
                Log.e(TAG, "Failed to add BubbleDismissView: ${e.message}")
            }
        }

        if (headView == null) {
            headView = BubbleHeadView(this, windowManager, this)
        }
        if (!headAttached) {
            try {
                windowManager.addView(headView, headView!!.createWindowLayoutParams(bounds))
                headAttached = true
            } catch (e: Exception) {
                Log.e(TAG, "Failed to add BubbleHeadView: ${e.message}")
            }
        }
    }

    private fun updateDismissViewLayoutForBounds(bounds: DisplayBounds) {
        val dismiss = dismissView ?: return
        if (!dismissAttached) return
        try {
            windowManager.updateViewLayout(dismiss, dismiss.createWindowLayoutParams(bounds.bottomInset))
        } catch (e: Exception) {
            Log.w(TAG, "Failed to update BubbleDismissView layout: ${e.message}")
        }
    }

    private fun applyHeadStateToViews() {
        headView?.updateState(headState)
        dismissView?.updateState(
            bookCount = headState.count,
            isEInk = headState.isEInk,
            themeName = headState.themeName,
            surfaceColor = headState.surfaceColor,
            borderColor = headState.borderColor,
            cornerStyle = headState.cornerStyle,
        )
    }

    private fun detachOverlayViews() {
        headView?.let { view ->
            view.cleanup()
            if (headAttached) {
                try {
                    windowManager.removeViewImmediate(view)
                } catch (_: Exception) {
                    try {
                        windowManager.removeView(view)
                    } catch (_: Exception) {}
                }
            }
        }
        headView = null
        headAttached = false

        dismissView?.let { view ->
            view.cleanup()
            if (dismissAttached) {
                try {
                    windowManager.removeViewImmediate(view)
                } catch (_: Exception) {
                    try {
                        windowManager.removeView(view)
                    } catch (_: Exception) {}
                }
            }
        }
        dismissView = null
        dismissAttached = false
    }

    // --- Foreground notification (specialUse | mediaPlayback) ---

    private fun createNotificationChannelIfNeeded() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                NOTIFICATION_CHANNEL_ID,
                "Floating Reading Bubbles",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Active floating reading bubbles and background TTS controls"
                setShowBadge(false)
                enableLights(false)
                enableVibration(false)
            }
            notificationManager.createNotificationChannel(channel)
        }
    }

    private fun buildForegroundNotification(): Notification {
        val openPendingIntent = serviceActionPendingIntent(ACTION_NOTIFICATION_OPEN, 100)
        val toggleHeadPendingIntent = serviceActionPendingIntent(ACTION_TOGGLE_HEAD_VISIBILITY, 101)

        val title = if (ttsForegroundActive && ttsNotificationTitle.isNotBlank()) {
            ttsNotificationTitle
        } else {
            headState.title.ifBlank { getString(R.string.app_name) }
        }

        val booksText = if (headState.count > 1) {
            "${headState.count} books open"
        } else {
            "1 book open"
        }

        val contentText = when {
            ttsForegroundActive && ttsIsPlaying -> "Reading aloud \u2022 $booksText"
            ttsForegroundActive && !ttsIsPlaying -> "TTS paused \u2022 $booksText"
            isSuppressedForMainApp -> "Paused while Ferrous is open \u2022 $booksText"
            isHeadManuallyHidden -> "Bubble head hidden \u2022 $booksText"
            else -> "Tap to resume \u2022 $booksText"
        }

        val builder = NotificationCompat.Builder(this, NOTIFICATION_CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentTitle(title)
            .setContentText(contentText)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setCategory(
                if (ttsForegroundActive) NotificationCompat.CATEGORY_TRANSPORT
                else NotificationCompat.CATEGORY_SERVICE,
            )
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setContentIntent(openPendingIntent)

        if (ttsForegroundActive) {
            val toggleTtsIntent = serviceActionPendingIntent(ACTION_TTS_TOGGLE, 102)
            val stopTtsIntent = serviceActionPendingIntent(ACTION_TTS_STOP, 103)
            builder.addAction(
                0,
                if (ttsIsPlaying) "Pause" else "Play",
                toggleTtsIntent,
            )
            builder.addAction(
                0,
                "Stop",
                stopTtsIntent,
            )
        }

        if (!isSuppressedForMainApp) {
            builder.addAction(
                0,
                if (isHeadManuallyHidden) "Show head" else "Hide head",
                toggleHeadPendingIntent,
            )
        }

        return builder.build()
    }

    private fun serviceActionPendingIntent(action: String, requestCode: Int): PendingIntent {
        val intent = Intent(this, BubbleOverlayService::class.java).apply {
            this.action = action
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        return PendingIntent.getService(this, requestCode, intent, flags)
    }

    private fun promoteToForeground(): Boolean {
        val notification = buildForegroundNotification()
        return try {
            when {
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE -> {
                    val fgsType = if (ttsForegroundActive) {
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE or
                            ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                    } else {
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
                    }
                    startForeground(NOTIFICATION_ID, notification, fgsType)
                }
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q -> {
                    if (ttsForegroundActive) {
                        startForeground(
                            NOTIFICATION_ID,
                            notification,
                            ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK,
                        )
                    } else {
                        startForeground(NOTIFICATION_ID, notification)
                    }
                }
                else -> {
                    startForeground(NOTIFICATION_ID, notification)
                }
            }
            true
        } catch (e: Exception) {
            Log.e(TAG, "Unable to promote BubbleOverlayService to foreground: ${e.message}", e)
            false
        }
    }

    private fun refreshForegroundNotification() {
        try {
            notificationManager.notify(NOTIFICATION_ID, buildForegroundNotification())
        } catch (e: Exception) {
            Log.w(TAG, "Failed to refresh bubble notification: ${e.message}")
        }
    }

    private fun stopForegroundCompat() {
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Exception) {}
    }

    // --- Screen receiver & API 29+ Thermal status listener ---

    private fun registerScreenStateReceiver() {
        if (screenReceiverRegistered) return
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_USER_PRESENT)
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(screenStateReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("DEPRECATION")
                registerReceiver(screenStateReceiver, filter)
            }
            screenReceiverRegistered = true
        } catch (e: Exception) {
            Log.w(TAG, "Failed to register screen state receiver: ${e.message}")
        }
    }

    private fun unregisterScreenStateReceiver() {
        if (!screenReceiverRegistered) return
        try {
            unregisterReceiver(screenStateReceiver)
        } catch (_: Exception) {}
        screenReceiverRegistered = false
    }

    private fun registerThermalStatusListener() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return
        val powerManager = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
        try {
            val initialLevel = Api29ThermalHelper.getCurrentStatus(powerManager)
            FerrousApplication.from(this).bubbleChannel?.notifyThermalStatusChanged(initialLevel)
            thermalListenerObj = Api29ThermalHelper.register(powerManager) { status ->
                mainHandler.post {
                    FerrousApplication.from(this).bubbleChannel?.notifyThermalStatusChanged(status)
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to register thermal status listener: ${e.message}")
        }
    }

    private fun unregisterThermalStatusListener() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return
        val listener = thermalListenerObj ?: return
        thermalListenerObj = null
        val powerManager = getSystemService(Context.POWER_SERVICE) as? PowerManager
        if (powerManager != null) {
            try {
                Api29ThermalHelper.unregister(powerManager, listener)
            } catch (_: Exception) {}
        }
        try {
            FerrousApplication.from(this).bubbleChannel?.notifyThermalStatusChanged(0)
        } catch (_: Exception) {}
    }

    private fun getDimensionPixelSizeByName(name: String): Int {
        val resId = resources.getIdentifier(name, "dimen", "android")
        return if (resId > 0) resources.getDimensionPixelSize(resId) else 0
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private object Api29ThermalHelper {
        fun getCurrentStatus(powerManager: PowerManager): Int = powerManager.currentThermalStatus

        fun register(
            powerManager: PowerManager,
            onStatusChanged: (Int) -> Unit,
        ): PowerManager.OnThermalStatusChangedListener {
            val listener = PowerManager.OnThermalStatusChangedListener { status ->
                onStatusChanged(status)
            }
            powerManager.addThermalStatusListener(listener)
            return listener
        }

        fun unregister(powerManager: PowerManager, listener: Any) {
            powerManager.removeThermalStatusListener(
                listener as PowerManager.OnThermalStatusChangedListener,
            )
        }
    }

    @RequiresApi(Build.VERSION_CODES.R)
    private object Api30DisplayHelper {
        fun getDisplayBounds(windowManager: WindowManager): DisplayBounds {
            val metrics = windowManager.currentWindowMetrics
            val bounds = metrics.bounds
            val insets = metrics.windowInsets.getInsetsIgnoringVisibility(
                WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout(),
            )
            return DisplayBounds(
                screenWidth = bounds.width(),
                screenHeight = bounds.height(),
                topInset = insets.top,
                bottomInset = insets.bottom,
            )
        }
    }
}
