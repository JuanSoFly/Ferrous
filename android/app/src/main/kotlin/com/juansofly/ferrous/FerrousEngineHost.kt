package com.juansofly.ferrous

import android.app.Activity
import android.content.ComponentCallbacks2
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.View
import io.flutter.plugin.platform.PlatformPlugin
import java.lang.ref.WeakReference

/**
 * Deterministic controller for attaching and detaching Ferrous's single shared
 * [io.flutter.embedding.engine.FlutterEngine] between [MainActivity] and
 * [BubbleCanvasActivity].
 *
 * Guarantees:
 * - Only one Activity owns [io.flutter.embedding.engine.plugins.activity.ActivityControlSurface],
 *   [PlatformPlugin], and the active [io.flutter.embedding.android.FlutterView] at a time.
 * - Switching between [MainActivity] and [BubbleCanvasActivity] hands off cleanly without
 *   black screens or spurious [appIsPaused] transitions.
 * - When neither Activity is visible, detaches the active [FlutterView], notifies
 *   [appIsPaused], and trims renderer memory so collapsed/backgrounded frames drop to 0 fps.
 */
class FerrousEngineHost(private val app: FerrousApplication) {

    enum class HostMode {
        NONE,
        MAIN,
        BUBBLE,
    }

    companion object {
        private const val TAG = "FerrousEngineHost"
    }

    private var activeHostRef: WeakReference<SharedEngineHostActivity>? = null
    private var attachedViewHostRef: WeakReference<SharedEngineHostActivity>? = null
    private var mainActivityRef: WeakReference<MainActivity>? = null
    private var bubbleCanvasActivityRef: WeakReference<BubbleCanvasActivity>? = null
    private var lastFrameworkHandlesBack: Boolean = false
    private var lastAttachedHostMode: HostMode = HostMode.NONE
    private var lastReportedHostMode: HostMode = HostMode.NONE
    private val mainHandler = Handler(Looper.getMainLooper())

    /** Optional observer invoked when the visible Flutter host changes. */
    var onHostModeChanged: ((HostMode) -> Unit)? = null

    /** Currently attached foreground/active Activity, if alive. */
    val currentActivity: Activity?
        get() = activeHostRef?.get()?.takeUnless { it.isFinishing || it.isDestroyed }

    /** Currently attached [SharedEngineHostActivity], if alive. */
    val activeHost: SharedEngineHostActivity?
        get() = activeHostRef?.get()?.takeUnless { it.isFinishing || it.isDestroyed }

    /** Current visible host mode. */
    val currentHostMode: HostMode
        get() = lastReportedHostMode

    fun isCurrentHost(host: SharedEngineHostActivity): Boolean = activeHostRef?.get() === host

    fun isViewAttached(host: SharedEngineHostActivity): Boolean =
        attachedViewHostRef?.get() === host && host.flutterView.isAttachedToFlutterEngine

    fun registerMainActivity(activity: MainActivity) {
        mainActivityRef = WeakReference(activity)
    }

    fun unregisterMainActivity(activity: MainActivity) {
        if (mainActivityRef?.get() === activity) {
            mainActivityRef = null
        }
    }

    fun registerBubbleCanvasActivity(activity: BubbleCanvasActivity) {
        bubbleCanvasActivityRef = WeakReference(activity)
    }

    fun unregisterBubbleCanvasActivity(activity: BubbleCanvasActivity) {
        if (bubbleCanvasActivityRef?.get() === activity) {
            bubbleCanvasActivityRef = null
        }
    }

    fun finishBubbleCanvasIfRunning() {
        val bubbleActivity = bubbleCanvasActivityRef?.get() ?: return
        if (!bubbleActivity.isFinishing && !bubbleActivity.isDestroyed) {
            bubbleActivity.finishAndRemoveTask()
        }
    }

    fun finishMainActivityIfBackgrounded() {
        val mainActivity = mainActivityRef?.get() ?: return
        if (mainActivity.isFinishing || mainActivity.isDestroyed) return
        if (currentHostMode != HostMode.MAIN) {
            mainActivity.finishAndRemoveTask()
        }
    }

    fun finishMainActivity() {
        val mainActivity = mainActivityRef?.get() ?: return
        if (!mainActivity.isFinishing && !mainActivity.isDestroyed) {
            mainActivity.finishAndRemoveTask()
        }
    }

    fun recordFrameworkHandlesBack(handlesBack: Boolean) {
        lastFrameworkHandlesBack = handlesBack
    }

    /**
     * Attaches [host] to the shared [io.flutter.embedding.engine.FlutterEngine].
     * Cleanly detaches any previously attached host first without pausing the engine.
     */
    fun attach(host: SharedEngineHostActivity) {
        if (host.isFinishing || host.isDestroyed) return

        val engine = app.ensureEngineInitialized()
        if (host.hostMode == HostMode.MAIN) {
            finishBubbleCanvasIfRunning()
        }
        val previousHost = activeHostRef?.get()

        if (previousHost != null && previousHost !== host) {
            Log.d(TAG, "Handing off FlutterEngine from ${previousHost.hostMode} to ${host.hostMode}")
            detachActivityOwnership(previousHost, isChangingConfigurations = false)
        }

        if (activeHostRef?.get() !== host) {
            activeHostRef = WeakReference(host)
            engine.activityControlSurface.attachToActivity(host, host.lifecycle)
            host.platformPlugin?.destroy()
            host.platformPlugin = PlatformPlugin(host, engine.platformChannel, host)
            host.applyFrameworkHandlesBack(lastFrameworkHandlesBack)
        }

        val previousViewHost = attachedViewHostRef?.get()
        if (previousViewHost != null && previousViewHost !== host) {
            detachFlutterViewOnly(previousViewHost)
        }

        if (attachedViewHostRef?.get() !== host || !host.flutterView.isAttachedToFlutterEngine) {
            // Returning from BubbleCanvasActivity's FlutterTextureView to MainActivity's
            // FlutterSurfaceView requires a fresh SurfaceHolder to prevent stale rebind blackouts.
            // Skip on a brand-new MainActivity whose onCreate() just allocated a fresh FlutterView.
            if (host.hostMode == HostMode.MAIN &&
                lastAttachedHostMode == HostMode.BUBBLE &&
                host.hasAttachedToEngineOnce
            ) {
                Log.d(TAG, "Recreating MainActivity FlutterView after BUBBLE -> MAIN handoff")
                host.recreateFlutterView()
            }
            host.flutterView.visibility = View.VISIBLE
            host.flutterView.attachToFlutterEngine(engine)
            host.hasAttachedToEngineOnce = true
            attachedViewHostRef = WeakReference(host)
            lastAttachedHostMode = host.hostMode
        }

        val previousMode = lastReportedHostMode
        emitHostModeIfChanged(host.hostMode)

        // When BubbleCanvasActivity launches over foregrounded MainActivity (Resume /
        // Open in Bubble), move MainActivity's task to back AFTER BubbleCanvasActivity
        // owns the engine so the translucent scrim reveals the underlying app and
        // collapsing keeps the head visible. Skip if MainActivity was already backgrounded.
        if (previousHost is MainActivity &&
            previousMode == HostMode.MAIN &&
            host.hostMode == HostMode.BUBBLE
        ) {
            val mainRef = WeakReference(previousHost)
            mainHandler.post {
                val main = mainRef.get() ?: return@post
                if (currentHostMode == HostMode.BUBBLE &&
                    !main.isFinishing &&
                    !main.isDestroyed
                ) {
                    Log.d(TAG, "Moving MainActivity to back after BUBBLE handoff")
                    main.moveTaskToBack(true)
                }
            }
        }
    }

    fun onHostResumed(host: SharedEngineHostActivity) {
        if (!isCurrentHost(host) || !isViewAttached(host)) {
            attach(host)
        }
        val engine = app.flutterEngine ?: return
        engine.renderer.restoreSurfaceProducers()
        engine.lifecycleChannel.appIsResumed()
        app.safHandler.clearPickerInFlightIfIdle(host)
        app.backupHandler.clearPickerInFlightIfIdle(host)
        emitHostModeIfChanged(host.hostMode)
    }

    fun onHostPostResumed(host: SharedEngineHostActivity) {
        if (isCurrentHost(host)) {
            host.platformPlugin?.updateSystemUiOverlays()
        }
    }

    fun onHostWindowFocusChanged(host: SharedEngineHostActivity, hasFocus: Boolean) {
        if (!isCurrentHost(host)) return
        val engine = app.flutterEngine ?: return
        if (hasFocus) {
            engine.lifecycleChannel.aWindowIsFocused()
        } else {
            engine.lifecycleChannel.noWindowsAreFocused()
        }
    }

    fun onHostPaused(host: SharedEngineHostActivity) {
        app.safHandler.onHostActivityPaused(host)
        app.backupHandler.onHostActivityPaused(host)
        if (!isCurrentHost(host)) return
        app.flutterEngine?.lifecycleChannel?.appIsInactive()
    }

    /**
     * Stops rendering when [host] goes into the background and no other
     * [SharedEngineHostActivity] has taken ownership.
     *
     * Keeps [ActivityControlSurface] bound to [host] until [onHostDestroyed] or
     * a handoff to another host so `onActivityResult` callbacks (SAF, file_picker)
     * deliver cleanly before `onStart()`.
     */
    fun onHostStopped(host: SharedEngineHostActivity) {
        if (!isCurrentHost(host)) {
            // Another host already took ownership; ensure this backgrounded view stays detached.
            detachFlutterViewOnly(host)
            return
        }

        val engine = app.flutterEngine
        engine?.lifecycleChannel?.appIsPaused()
        if (host.hostMode == HostMode.BUBBLE) {
            // Keep detaching translucent BubbleCanvasActivity's TextureView on stop.
            // MainActivity keeps its FlutterSurfaceView attached across ordinary
            // backgrounding to prevent SurfaceView teardown/rebind black screens.
            detachFlutterViewOnly(host)
        }
        engine?.renderer?.onTrimMemory(ComponentCallbacks2.TRIM_MEMORY_BACKGROUND)
        emitHostModeIfChanged(HostMode.NONE)
    }

    fun onHostDestroyed(host: SharedEngineHostActivity) {
        app.safHandler.onHostActivityDestroyed(host, host.isChangingConfigurations)
        app.backupHandler.onHostActivityDestroyed(host, host.isChangingConfigurations)
        detachFlutterViewOnly(host)
        if (isCurrentHost(host)) {
            detachActivityOwnership(host, isChangingConfigurations = host.isChangingConfigurations)
            emitHostModeIfChanged(HostMode.NONE)
        } else {
            host.platformPlugin?.destroy()
            host.platformPlugin = null
        }
    }

    private fun emitHostModeIfChanged(mode: HostMode) {
        if (mode == lastReportedHostMode) return
        lastReportedHostMode = mode
        Log.d(TAG, "HostMode -> $mode")
        onHostModeChanged?.invoke(mode)
    }

    /**
     * Invoked when Flutter's [io.flutter.embedding.android.ExclusiveAppComponent]
     * requests detachment of [host].
     */
    fun onExternalDetachRequested(host: SharedEngineHostActivity) {
        val wasCurrent = isCurrentHost(host)
        detachFlutterViewOnly(host)
        host.platformPlugin?.destroy()
        host.platformPlugin = null
        if (activeHostRef?.get() === host) {
            activeHostRef = null
        }
        if (wasCurrent) {
            emitHostModeIfChanged(HostMode.NONE)
        }
    }

    private fun detachFlutterViewOnly(host: SharedEngineHostActivity) {
        if (host.isFlutterViewInitialized()) {
            if (host.flutterView.isAttachedToFlutterEngine) {
                host.flutterView.detachFromFlutterEngine()
            }
            host.flutterView.visibility = View.GONE
        }
        if (attachedViewHostRef?.get() === host) {
            attachedViewHostRef = null
        }
    }

    private fun detachActivityOwnership(
        host: SharedEngineHostActivity,
        isChangingConfigurations: Boolean,
    ) {
        detachFlutterViewOnly(host)

        host.platformPlugin?.destroy()
        host.platformPlugin = null

        val engine = app.flutterEngine
        if (engine != null && activeHostRef?.get() === host) {
            if (isChangingConfigurations) {
                engine.activityControlSurface.detachFromActivityForConfigChanges()
            } else {
                engine.activityControlSurface.detachFromActivity()
            }
        }

        if (activeHostRef?.get() === host) {
            activeHostRef = null
        }
    }
}
