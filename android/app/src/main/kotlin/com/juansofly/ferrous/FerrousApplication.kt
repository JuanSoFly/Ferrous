package com.juansofly.ferrous

import android.app.Application
import android.content.Context
import android.os.Build
import android.util.Log
import com.juansofly.ferrous.bubble.BubbleChannel
import com.juansofly.ferrous.bubble.BubbleOverlayService
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

/**
 * Custom [Application] that owns Ferrous's single shared [FlutterEngine],
 * [FerrousEngineHost], and application-scoped [SafHandler].
 *
 * Hosting the engine at the Application level ensures [MainActivity] and
 * [BubbleCanvasActivity] share one Dart isolate and one Hive database instance,
 * and allows SAF file/cache operations to succeed even if [MainActivity] is
 * backgrounded or destroyed.
 */
class FerrousApplication : Application() {

    companion object {
        private const val TAG = "FerrousApplication"
        const val SHARED_ENGINE_ID = "ferrous_shared_engine"
        const val APP_INFO_CHANNEL = "com.juansofly.ferrous/app_info"

        init {
            try {
                System.loadLibrary("pdfium")
            } catch (e: UnsatisfiedLinkError) {
                Log.e(TAG, "Failed to load pdfium: ${e.message}")
            }
        }

        fun from(context: Context): FerrousApplication =
            context.applicationContext as FerrousApplication
    }

    lateinit var engineHost: FerrousEngineHost
        private set

    lateinit var safHandler: SafHandler
        private set

    /** The shared [FlutterEngine], created lazily on first UI/service access. */
    var flutterEngine: FlutterEngine? = null
        private set

    /** Bidirectional platform channel (`com.juansofly.ferrous/bubbles`). */
    var bubbleChannel: BubbleChannel? = null
        private set

    /**
     * Hook notified when [MainActivity.onUserLeaveHint] fires, wired to
     * [BubbleChannel] for the optional auto-minimize-on-Home setting.
     */
    var onUserLeaveHintListener: (() -> Unit)? = null

    override fun onCreate() {
        super.onCreate()
        engineHost = FerrousEngineHost(this)
        wireHostModeListener()
        safHandler = SafHandler(
            appContext = applicationContext,
            currentActivityProvider = { engineHost.currentActivity },
        )
    }

    /**
     * Returns the single shared [FlutterEngine], creating and starting its Dart
     * entrypoint lazily on first invocation.
     *
     * Must be called on the main thread.
     */
    fun ensureEngineInitialized(shellArgs: Array<String>? = null): FlutterEngine {
        flutterEngine?.let { return it }

        FlutterEngineCache.getInstance().get(SHARED_ENGINE_ID)?.let { cached ->
            flutterEngine = cached
            if (bubbleChannel == null) {
                registerApplicationChannels(cached)
            } else {
                wireHostModeListener()
            }
            return cached
        }

        val loader = FlutterInjector.instance().flutterLoader()
        if (!loader.initialized()) {
            loader.startInitialization(applicationContext)
            loader.ensureInitializationComplete(applicationContext, shellArgs)
        }

        val engine = if (shellArgs != null && shellArgs.isNotEmpty()) {
            FlutterEngine(applicationContext, shellArgs)
        } else {
            FlutterEngine(applicationContext)
        }

        registerApplicationChannels(engine)

        if (!engine.dartExecutor.isExecutingDart) {
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint.createDefault(),
            )
        }

        FlutterEngineCache.getInstance().put(SHARED_ENGINE_ID, engine)
        flutterEngine = engine

        // Clean up orphaned/expired SAF temp cache entries asynchronously on startup.
        safHandler.cleanupSafCacheAsync()

        return engine
    }

    private fun registerApplicationChannels(engine: FlutterEngine) {
        val messenger = engine.dartExecutor.binaryMessenger

        MethodChannel(messenger, SafHandler.CHANNEL).setMethodCallHandler { call, result ->
            safHandler.handleMethodCall(call, result)
        }

        MethodChannel(messenger, APP_INFO_CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "getSupportedAbis") {
                result.success(Build.SUPPORTED_ABIS.toList())
            } else {
                result.notImplemented()
            }
        }

        val channel = BubbleChannel(this, messenger)
        bubbleChannel = channel
        onUserLeaveHintListener = {
            channel.notifyUserLeaveHint()
        }
        wireHostModeListener()
    }

    private fun wireHostModeListener() {
        engineHost.onHostModeChanged = { mode ->
            BubbleOverlayService.instance?.onHostModeChanged(mode)
            bubbleChannel?.notifyHostModeChanged(mode)
        }
    }

    /**
     * Forwards [MainActivity.onUserLeaveHint] to any registered listener (Phase 3+ BubbleChannel).
     */
    fun notifyMainActivityUserLeaveHint() {
        if (safHandler.isPickerInFlight) return
        onUserLeaveHintListener?.invoke()
    }
}
