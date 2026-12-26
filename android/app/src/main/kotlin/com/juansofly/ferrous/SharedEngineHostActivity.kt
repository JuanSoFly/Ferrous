package com.juansofly.ferrous

import android.app.Activity
import android.content.ComponentCallbacks2
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.os.Build
import android.os.Bundle
import android.util.Log
import android.view.View
import android.view.WindowManager
import android.window.BackEvent
import android.window.OnBackAnimationCallback
import android.window.OnBackInvokedCallback
import android.window.OnBackInvokedDispatcher
import androidx.annotation.RequiresApi
import androidx.core.view.WindowCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import io.flutter.embedding.android.ExclusiveAppComponent
import io.flutter.embedding.android.FlutterSurfaceView
import io.flutter.embedding.android.FlutterTextureView
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterShellArgs
import io.flutter.embedding.engine.renderer.FlutterUiDisplayListener
import io.flutter.plugin.platform.PlatformPlugin

/**
 * Base Activity for both [MainActivity] and [BubbleCanvasActivity] that attaches
 * and detaches Ferrous's single shared [FlutterEngine] deterministically via
 * [FerrousEngineHost].
 *
 * Unlike stock [io.flutter.embedding.android.FlutterActivity], which detaches
 * permanently when another Activity claims a cached engine, this base class
 * cleanly reattaches its [FlutterView], [PlatformPlugin], and
 * [io.flutter.embedding.engine.plugins.activity.ActivityControlSurface] on every
 * [onStart]/[onResume] transition.
 */
abstract class SharedEngineHostActivity :
    Activity(),
    LifecycleOwner,
    ExclusiveAppComponent<Activity>,
    PlatformPlugin.PlatformPluginDelegate {

    companion object {
        private const val TAG = "SharedEngineHostAct"
        private const val NORMAL_THEME_META_DATA_KEY = "io.flutter.embedding.android.NormalTheme"
        private const val ON_BACK_CALLBACK_ENABLED_KEY = "enableOnBackInvokedCallbackState"
    }

    abstract val hostMode: FerrousEngineHost.HostMode

    /** True for translucent floating overlays ([BubbleCanvasActivity]) that render via TextureView. */
    protected open val isTransparentHost: Boolean = false

    /** True for [MainActivity] so LaunchTheme swaps to NormalTheme before inflation. */
    protected open val switchLaunchThemeFromMetaData: Boolean = false

    protected val ferrousApp: FerrousApplication
        get() = FerrousApplication.from(this)

    protected val engineHost: FerrousEngineHost
        get() = ferrousApp.engineHost

    protected val flutterEngine: FlutterEngine?
        get() = ferrousApp.flutterEngine

    private val lifecycleRegistry = LifecycleRegistry(this)

    override val lifecycle: Lifecycle
        get() = lifecycleRegistry

    internal lateinit var flutterView: FlutterView
        private set

    internal var hasAttachedToEngineOnce: Boolean = false

    internal var platformPlugin: PlatformPlugin? = null

    private var hasRegisteredBackCallback: Boolean = false

    private var pendingSavedInstanceState: Bundle? = null

    private val onBackInvokedCallback: Any? = createOnBackInvokedCallback()

    private val flutterUiDisplayListener = object : FlutterUiDisplayListener {
        override fun onFlutterUiDisplayed() {
            onFlutterUiFirstFrameDisplayed()
        }

        override fun onFlutterUiNoLongerDisplayed() {
            onFlutterUiNoLongerDisplayedInternal()
        }
    }

    internal fun isFlutterViewInitialized(): Boolean = ::flutterView.isInitialized

    protected open fun onFlutterUiFirstFrameDisplayed() {}

    protected open fun onFlutterUiNoLongerDisplayedInternal() {}

    protected open fun onConfigureWindow() {
        val w = window
        w.addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.VANILLA_ICE_CREAM) {
            @Suppress("DEPRECATION")
            w.statusBarColor = 0x40000000
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                @Suppress("DEPRECATION")
                w.navigationBarColor = Color.TRANSPARENT
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            WindowCompat.setDecorFitsSystemWindows(w, false)
        } else {
            @Suppress("DEPRECATION")
            w.decorView.systemUiVisibility =
                View.SYSTEM_UI_FLAG_LAYOUT_STABLE or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        if (switchLaunchThemeFromMetaData) {
            switchLaunchThemeForNormalTheme()
        }
        super.onCreate(savedInstanceState)

        // Ensure the single shared FlutterEngine is booted lazily with any CLI shell args.
        val shellArgs = FlutterShellArgs.fromIntent(intent).toArray()
        ferrousApp.ensureEngineInitialized(shellArgs)

        pendingSavedInstanceState = savedInstanceState
        if (savedInstanceState != null) {
            val enableBack = savedInstanceState.getBoolean(ON_BACK_CALLBACK_ENABLED_KEY, false)
            applyFrameworkHandlesBack(enableBack)
        }

        if (isTransparentHost) {
            window.setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
        }

        flutterView = createFlutterView()
        flutterView.id = View.generateViewId()
        flutterView.addOnFirstFrameRenderedListener(flutterUiDisplayListener)
        setContentView(flutterView)

        onConfigureWindow()

        lifecycleRegistry.handleLifecycleEvent(Lifecycle.Event.ON_CREATE)
    }

    /**
     * Replaces the current [FlutterView] with a newly allocated instance so a
     * `BubbleCanvasActivity` (TextureView) -> `MainActivity` (SurfaceView) handoff
     * receives a fresh `SurfaceHolder` before attaching to the shared engine.
     */
    internal fun recreateFlutterView() {
        if (::flutterView.isInitialized) {
            if (flutterView.isAttachedToFlutterEngine) {
                flutterView.detachFromFlutterEngine()
            }
            flutterView.removeOnFirstFrameRenderedListener(flutterUiDisplayListener)
        }
        flutterView = createFlutterView()
        flutterView.id = View.generateViewId()
        flutterView.addOnFirstFrameRenderedListener(flutterUiDisplayListener)
        setContentView(flutterView)
    }

    private fun createFlutterView(): FlutterView {
        return if (isTransparentHost) {
            // TextureView composes translucent Flutter content cleanly over underlying apps
            // without SurfaceView z-order artifacts during adjustResize or drags.
            val textureView = FlutterTextureView(this)
            FlutterView(this, textureView)
        } else {
            // Note: If a specific OEM Vulkan/Impeller driver still blanks FlutterSurfaceView
            // during immersiveSticky transitions, switching this branch to FlutterTextureView
            // is the isolated 2-line fallback.
            val surfaceView = FlutterSurfaceView(this, false)
            FlutterView(this, surfaceView)
        }
    }

    private fun switchLaunchThemeForNormalTheme() {
        try {
            val activityInfo = packageManager.getActivityInfo(
                componentName,
                PackageManager.GET_META_DATA,
            )
            val normalThemeResId = activityInfo.metaData?.getInt(NORMAL_THEME_META_DATA_KEY, -1) ?: -1
            if (normalThemeResId != -1) {
                setTheme(normalThemeResId)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Unable to switch launch theme to NormalTheme: ${e.message}")
        }
    }

    override fun onStart() {
        super.onStart()
        lifecycleRegistry.handleLifecycleEvent(Lifecycle.Event.ON_START)
        engineHost.attach(this)
        pendingSavedInstanceState?.let { state ->
            if (engineHost.isCurrentHost(this)) {
                flutterEngine?.activityControlSurface?.onRestoreInstanceState(state)
            }
            pendingSavedInstanceState = null
        }
    }

    override fun onResume() {
        super.onResume()
        lifecycleRegistry.handleLifecycleEvent(Lifecycle.Event.ON_RESUME)
        engineHost.onHostResumed(this)
    }

    override fun onPostResume() {
        super.onPostResume()
        engineHost.onHostPostResumed(this)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        engineHost.onHostWindowFocusChanged(this, hasFocus)
    }

    override fun onPause() {
        super.onPause()
        engineHost.onHostPaused(this)
        lifecycleRegistry.handleLifecycleEvent(Lifecycle.Event.ON_PAUSE)
    }

    override fun onStop() {
        super.onStop()
        lifecycleRegistry.handleLifecycleEvent(Lifecycle.Event.ON_STOP)
        engineHost.onHostStopped(this)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(ON_BACK_CALLBACK_ENABLED_KEY, hasRegisteredBackCallback)
        if (engineHost.isCurrentHost(this)) {
            flutterEngine?.activityControlSurface?.onSaveInstanceState(outState)
        }
    }

    override fun onDestroy() {
        unregisterOnBackInvokedCallbackIfNeeded()
        if (::flutterView.isInitialized) {
            flutterView.removeOnFirstFrameRenderedListener(flutterUiDisplayListener)
        }
        lifecycleRegistry.handleLifecycleEvent(Lifecycle.Event.ON_DESTROY)
        engineHost.onHostDestroyed(this)
        super.onDestroy()
    }

    @Deprecated("Deprecated in Android API 33, retained for API 24-32 and fallback dispatch")
    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        ferrousApp.safHandler.handleActivityResult(requestCode, resultCode, data)
        ferrousApp.backupHandler.handleActivityResult(requestCode, resultCode, data)
        if (engineHost.isCurrentHost(this)) {
            flutterEngine?.activityControlSurface?.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        ferrousApp.annotationReminderChannel?.handleRequestPermissionsResult(
            requestCode,
            permissions,
            grantResults,
        )
        if (engineHost.isCurrentHost(this)) {
            flutterEngine?.activityControlSurface?.onRequestPermissionsResult(
                requestCode,
                permissions,
                grantResults,
            )
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (engineHost.isCurrentHost(this)) {
            flutterEngine?.activityControlSurface?.onNewIntent(intent)
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (engineHost.isCurrentHost(this)) {
            flutterEngine?.activityControlSurface?.onUserLeaveHint()
        }
    }

    @Deprecated("Deprecated in Android API 33, retained for API 24-32 back navigation")
    @Suppress("DEPRECATION")
    override fun onBackPressed() {
        val engine = flutterEngine
        if (engine != null && engineHost.isCurrentHost(this)) {
            engine.navigationChannel.popRoute()
        } else {
            super.onBackPressed()
        }
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        val engine = flutterEngine ?: return
        if (!engineHost.isCurrentHost(this)) return
        engine.renderer.onTrimMemory(level)
        if (level == ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) {
            engine.systemChannel.sendMemoryPressureWarning()
        }
    }

    // --- ExclusiveAppComponent<Activity> ---

    override fun detachFromFlutterEngine() {
        engineHost.onExternalDetachRequested(this)
    }

    override fun getAppComponent(): Activity = this

    // --- PlatformPlugin.PlatformPluginDelegate ---

    override fun popSystemNavigator(): Boolean = false

    override fun setFrameworkHandlesBack(frameworkHandlesBack: Boolean) {
        engineHost.recordFrameworkHandlesBack(frameworkHandlesBack)
        applyFrameworkHandlesBack(frameworkHandlesBack)
    }

    internal fun applyFrameworkHandlesBack(frameworkHandlesBack: Boolean) {
        if (frameworkHandlesBack && !hasRegisteredBackCallback) {
            registerOnBackInvokedCallbackIfNeeded()
        } else if (!frameworkHandlesBack && hasRegisteredBackCallback) {
            unregisterOnBackInvokedCallbackIfNeeded()
        }
    }

    private fun createOnBackInvokedCallback(): Any? {
        return when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE ->
                Api34BackCallbackHelper.create(this)
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU ->
                Api33BackCallbackHelper.create(this)
            else -> null
        }
    }

    private fun registerOnBackInvokedCallbackIfNeeded() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val callback = onBackInvokedCallback ?: return
            Api33BackCallbackHelper.register(this, callback)
            hasRegisteredBackCallback = true
        }
    }

    private fun unregisterOnBackInvokedCallbackIfNeeded() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && hasRegisteredBackCallback) {
            val callback = onBackInvokedCallback ?: return
            Api33BackCallbackHelper.unregister(this, callback)
            hasRegisteredBackCallback = false
        }
    }

    @RequiresApi(Build.VERSION_CODES.TIRAMISU)
    private object Api33BackCallbackHelper {
        fun create(activity: SharedEngineHostActivity): OnBackInvokedCallback {
            return OnBackInvokedCallback {
                @Suppress("DEPRECATION")
                activity.onBackPressed()
            }
        }

        fun register(activity: Activity, callback: Any) {
            activity.onBackInvokedDispatcher.registerOnBackInvokedCallback(
                OnBackInvokedDispatcher.PRIORITY_DEFAULT,
                callback as OnBackInvokedCallback,
            )
        }

        fun unregister(activity: Activity, callback: Any) {
            activity.onBackInvokedDispatcher.unregisterOnBackInvokedCallback(
                callback as OnBackInvokedCallback,
            )
        }
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private object Api34BackCallbackHelper {
        fun create(activity: SharedEngineHostActivity): OnBackAnimationCallback {
            return object : OnBackAnimationCallback {
                override fun onBackStarted(backEvent: BackEvent) {
                    if (activity.engineHost.isCurrentHost(activity)) {
                        activity.flutterEngine?.backGestureChannel?.startBackGesture(backEvent)
                    }
                }

                override fun onBackProgressed(backEvent: BackEvent) {
                    if (activity.engineHost.isCurrentHost(activity)) {
                        activity.flutterEngine?.backGestureChannel?.updateBackGestureProgress(backEvent)
                    }
                }

                override fun onBackInvoked() {
                    if (activity.engineHost.isCurrentHost(activity)) {
                        activity.flutterEngine?.backGestureChannel?.commitBackGesture()
                    }
                }

                override fun onBackCancelled() {
                    if (activity.engineHost.isCurrentHost(activity)) {
                        activity.flutterEngine?.backGestureChannel?.cancelBackGesture()
                    }
                }
            }
        }
    }
}
