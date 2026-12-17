package com.juansofly.ferrous

import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.view.View
import android.view.WindowManager

/**
 * Translucent floating Activity hosting the expanded Messenger-style bubble
 * strip and reading canvas over any third-party Android app.
 *
 * Uses a dedicated taskAffinity (`com.juansofly.ferrous.bubble`), `singleTask`,
 * `excludeFromRecents="true"`, and `windowSoftInputMode="adjustResize"` so it
 * floats independently without bringing [MainActivity] forward.
 *
 * Shares Ferrous's single [io.flutter.embedding.engine.FlutterEngine] via
 * [SharedEngineHostActivity] + [FerrousEngineHost].
 */
class BubbleCanvasActivity : SharedEngineHostActivity() {

    companion object {
        /**
         * Invoked when [BubbleCanvasActivity] renders its first Flutter frame.
         * Phase 3 `BubbleOverlayService` listens here to hide the native collapsed
         * head AFTER the first frame draws (Android 15+ BAL-safe and zero flicker).
         */
        @Volatile
        var onFirstFrameDisplayedCallback: (() -> Unit)? = null

        /**
         * Invoked when [BubbleCanvasActivity] finishes (e.g., via Back or collapse)
         * so Phase 3 `BubbleOverlayService` can restore or stop the collapsed head.
         */
        @Volatile
        var onBubbleCanvasFinishedCallback: (() -> Unit)? = null

        fun createLaunchIntent(context: Context): Intent {
            return Intent(context, BubbleCanvasActivity::class.java).apply {
                addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_NO_ANIMATION or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP,
                )
            }
        }
    }

    override val hostMode: FerrousEngineHost.HostMode = FerrousEngineHost.HostMode.BUBBLE

    override val isTransparentHost: Boolean = true

    override val switchLaunchThemeFromMetaData: Boolean = false

    private var dispatchedFirstFrameForResume: Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        engineHost.registerBubbleCanvasActivity(this)
        suppressActivityTransition(isOpening = true)
    }

    override fun onConfigureWindow() {
        val w = window
        w.addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.VANILLA_ICE_CREAM) {
            @Suppress("DEPRECATION")
            w.statusBarColor = Color.TRANSPARENT
        }
        @Suppress("DEPRECATION")
        w.decorView.systemUiVisibility =
            View.SYSTEM_UI_FLAG_LAYOUT_STABLE or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
        @Suppress("DEPRECATION")
        w.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
    }

    override fun onResume() {
        dispatchedFirstFrameForResume = false
        super.onResume()
        if (isFlutterViewInitialized() && flutterView.hasRenderedFirstFrame()) {
            notifyFirstFrameDisplayedOnce()
        }
    }

    override fun onFlutterUiFirstFrameDisplayed() {
        notifyFirstFrameDisplayedOnce()
    }

    override fun finish() {
        super.finish()
        suppressActivityTransition(isOpening = false)
    }

    override fun finishAndRemoveTask() {
        super.finishAndRemoveTask()
        suppressActivityTransition(isOpening = false)
    }

    override fun onDestroy() {
        val finishing = isFinishing
        engineHost.unregisterBubbleCanvasActivity(this)
        super.onDestroy()
        if (finishing) {
            onBubbleCanvasFinishedCallback?.invoke()
        }
    }

    private fun notifyFirstFrameDisplayedOnce() {
        if (dispatchedFirstFrameForResume) return
        dispatchedFirstFrameForResume = true
        onFirstFrameDisplayedCallback?.invoke()
    }

    private fun suppressActivityTransition(isOpening: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val type = if (isOpening) {
                OVERRIDE_TRANSITION_OPEN
            } else {
                OVERRIDE_TRANSITION_CLOSE
            }
            overrideActivityTransition(type, 0, 0)
        } else {
            @Suppress("DEPRECATION")
            overridePendingTransition(0, 0)
        }
    }
}
