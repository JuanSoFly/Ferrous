package com.juansofly.ferrous.bubble

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.PointF
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Choreographer
import android.view.Gravity
import android.view.MotionEvent
import android.view.VelocityTracker
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowManager
import android.view.animation.DecelerateInterpolator
import androidx.core.view.ViewCompat
import androidx.dynamicanimation.animation.FloatValueHolder
import androidx.dynamicanimation.animation.SpringAnimation
import androidx.dynamicanimation.animation.SpringForce
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Immutable display state for the native collapsed floating bubble head.
 */
data class BubbleHeadState(
    val activeBookId: String = "",
    val title: String = "Ferrous",
    val coverPath: String? = null,
    val count: Int = 1,
    val isTtsPlaying: Boolean = false,
    val isEInk: Boolean = false,
    val accentColor: Int = DEFAULT_ACCENT_COLOR,
    val autoTuckEnabled: Boolean = true,
    val themeName: String? = null,
    val surfaceColor: Int? = null,
    val borderColor: Int? = null,
    val cornerStyle: String? = null,
) {
    companion object {
        const val DEFAULT_ACCENT_COLOR: Int = 0xFFE0623A.toInt()
    }

    val isSharpCorners: Boolean
        get() = cornerStyle == "sharp" || themeName == "console" || isEInk
}

/**
 * Current screen geometry and safe system-bar insets used for edge snapping,
 * clamping, and orientation-safe repositioning.
 */
data class DisplayBounds(
    val screenWidth: Int,
    val screenHeight: Int,
    val topInset: Int,
    val bottomInset: Int,
)

/**
 * Native Kotlin 58dp circular floating reading bubble head rendered inside a
 * lightweight [WindowManager] overlay with zero Flutter GPU frames while
 * collapsed.
 *
 * Features:
 * - Cover image decoded off the main thread with [BitmapFactory.Options.inSampleSize]
 *   and center-cropped to 58dp, with deterministic title-hash gradient monogram
 *   fallback matching Flutter's `BookCover`.
 * - Top-right count badge (when `count > 1`) and bottom-right static TTS
 *   speaker badge (zero continuous animation).
 * - Choreographer-synced drag updates and [SpringAnimation] left/right edge
 *   snapping with fling awareness.
 * - Normalized `0..1` vertical anchor + snapped edge for portrait/landscape
 *   orientation safety.
 * - [ViewCompat.setSystemGestureExclusionRects] so Android 10+ edge-back
 *   gestures do not collide with the snapped bubble head.
 * - 5-second idle edge-tuck (25% into snapped edge at 0.78 opacity), restoring
 *   immediately on touch.
 * - Instant, non-animated E-Ink Carta mode with monochrome cover tinting and
 *   carbon ink borders.
 */
class BubbleHeadView(
    context: Context,
    private val windowManager: WindowManager,
    private val listener: Listener,
) : View(context) {

    enum class Edge {
        LEFT,
        RIGHT,
    }

    interface Listener {
        fun onTapped(headCenterScreenX: Float, headCenterScreenY: Float)
        fun onDragStarted()
        /**
         * Called on drag move with the bubble head's center in screen coordinates.
         * Return a non-null [PointF] to magnetically attract the head toward the
         * dismiss target center, or `null` when outside the magnetic zone.
         */
        fun onDragMoved(headCenterScreenX: Float, headCenterScreenY: Float): PointF?
        fun onDragEnded(droppedOnDismiss: Boolean)
        fun getDisplayBounds(): DisplayBounds
    }

    companion object {
        private const val TAG = "BubbleHeadView"

        private const val HEAD_DIAMETER_DP = 58f
        private const val BADGE_OVERFLOW_DP = 8f
        private const val EDGE_MARGIN_DP = 4f
        private const val VERTICAL_MARGIN_DP = 12f

        private const val IDLE_TUCK_DELAY_MS = 5_000L
        private const val TUCK_FRACTION = 0.25f
        private const val TUCK_ALPHA = 0.78f
        private const val TUCK_ANIM_DURATION_MS = 220L

        private const val SPRING_DAMPING = 0.74f
        private const val SPRING_STIFFNESS = 420f
        private const val MAX_SPRING_VELOCITY = 4500f

        private const val COLOR_EINK_PAPER = 0xFFEAE6DF.toInt()
        private const val COLOR_EINK_PLACEHOLDER = 0xFFE0DCD3.toInt()
        private const val COLOR_EINK_INK = 0xFF1A1A18.toInt()

        // Matches BookCover._presetGradients in lib/features/library/widgets/book_cover.dart
        private val PRESET_GRADIENTS = arrayOf(
            intArrayOf(0xFFE0623A.toInt(), 0xFF8C1D18.toInt()), // Rust/Dark Red
            intArrayOf(0xFF2B5C8F.toInt(), 0xFF132F50.toInt()), // Blue/Navy
            intArrayOf(0xFF6B4A8F.toInt(), 0xFF381A5C.toInt()), // Purple/Indigo
            intArrayOf(0xFF3B8253.toInt(), 0xFF144D2B.toInt()), // Green/Emerald
            intArrayOf(0xFFD68A3E.toInt(), 0xFF8F4D0E.toInt()), // Amber/Warm Orange
            intArrayOf(0xFFD14D72.toInt(), 0xFF70132B.toInt()), // Crimson/Wine
        )

        // Matches EInkTokens.coverFilter in lib/core/constants/e_ink_tokens.dart
        private val EINK_COLOR_FILTER = ColorMatrixColorFilter(
            ColorMatrix(
                floatArrayOf(
                    0.2525f, 0.8493f, 0.0857f, 0f, -30.3f,
                    0.2525f, 0.8493f, 0.0857f, 0f, -30.3f,
                    0.2525f, 0.8493f, 0.0857f, 0f, -30.3f,
                    0f, 0f, 0f, 1f, 0f,
                ),
            ),
        )
    }

    private val density = resources.displayMetrics.density
    private val headDiameterPx = HEAD_DIAMETER_DP * density
    private val headRadiusPx = headDiameterPx / 2f
    private val badgeOverflowPx = BADGE_OVERFLOW_DP * density
    private val edgeMarginPx = EDGE_MARGIN_DP * density
    private val verticalMarginPx = VERTICAL_MARGIN_DP * density
    val viewSizePx: Int = (headDiameterPx + badgeOverflowPx * 2f).roundToInt()

    private val touchSlop = ViewConfiguration.get(context).scaledTouchSlop.toFloat()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val decodeScope = CoroutineScope(Dispatchers.Main + SupervisorJob())
    private val choreographer = Choreographer.getInstance()

    private var state: BubbleHeadState = BubbleHeadState()
    private var loadedCoverPath: String? = null
    private var coverBitmap: Bitmap? = null
    private var loadGeneration: Int = 0

    private var windowLayoutParams: WindowManager.LayoutParams? = null
    private var snappedEdge: Edge = Edge.RIGHT
    private var normalizedY: Float = 0.28f
    private var isTucked: Boolean = false
    private var isDragging: Boolean = false
    private var isOverDismiss: Boolean = false

    // Drag tracking state
    private var downRawX: Float = 0f
    private var downRawY: Float = 0f
    private var startWindowX: Int = 0
    private var startWindowY: Int = 0
    private var velocityTracker: VelocityTracker? = null

    // Choreographer-coalesced WindowManager layout update state
    private var pendingLayoutX: Int = 0
    private var pendingLayoutY: Int = 0
    private var layoutUpdateScheduled: Boolean = false
    private val frameCallback = Choreographer.FrameCallback {
        layoutUpdateScheduled = false
        applyWindowPosition(pendingLayoutX, pendingLayoutY)
    }

    // Spring & tuck animators
    private var springX: SpringAnimation? = null
    private var springY: SpringAnimation? = null
    private var tuckAnimator: ValueAnimator? = null
    private val idleTuckRunnable = Runnable { performIdleEdgeTuck() }

    // Reusable drawing primitives (zero allocations in onDraw)
    private val clipPath = Path()
    private val coverRect = RectF()
    private val ringRect = RectF()
    private val coverBitmapPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val shadowPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
        color = 0x38000000
    }
    private val fallbackBgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }
    private val monogramPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        textAlign = Paint.Align.CENTER
        textSize = 20f * density
    }
    private val ringPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
    }
    private val badgeFillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }
    private val badgeStrokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 1.5f * density
    }
    private val badgeTextPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        textAlign = Paint.Align.CENTER
        textSize = 10.5f * density
    }
    private val speakerBodyPath = Path()
    private val speakerPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }
    private val speakerWavePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 1.4f * density
        strokeCap = Paint.Cap.ROUND
    }
    private val speakerWaveRect = RectF()
    private val badgePillRect = RectF()
    private val exclusionRects = listOf(Rect())

    private var cachedGradientIndex: Int = -1
    private var cachedGradientShader: LinearGradient? = null

    init {
        isClickable = true
        isFocusable = false
        contentDescription = "Ferrous floating reading bubble"
    }

    fun createWindowLayoutParams(bounds: DisplayBounds): WindowManager.LayoutParams {
        val windowType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }

        val initialX = computeEdgeX(snappedEdge, bounds, tucked = false)
        val initialY = computeYFromNormalized(normalizedY, bounds)

        val params = WindowManager.LayoutParams(
            viewSizePx,
            viewSizePx,
            windowType,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = initialX
            y = initialY
        }

        windowLayoutParams = params
        pendingLayoutX = initialX
        pendingLayoutY = initialY
        return params
    }

    fun updateState(newState: BubbleHeadState) {
        val previous = state
        state = newState

        if (newState.coverPath != loadedCoverPath) {
            loadCoverBitmapAsync(newState.coverPath)
        }

        if (previous.isEInk != newState.isEInk) {
            coverBitmapPaint.colorFilter = if (newState.isEInk) EINK_COLOR_FILTER else null
            // Reset gradient cache when toggling E-Ink
            cachedGradientIndex = -1
        }

        if (previous.autoTuckEnabled != newState.autoTuckEnabled) {
            if (!newState.autoTuckEnabled) {
                cancelIdleTuckTimer()
                restoreFromTuck(immediate = true)
            } else if (visibility == VISIBLE && !isDragging) {
                scheduleIdleTuckTimer()
            }
        }

        contentDescription = if (newState.count > 1) {
            "${newState.title}, ${newState.count} books open"
        } else {
            newState.title
        }

        invalidate()
    }

    fun scheduleIdleTuckTimer() {
        mainHandler.removeCallbacks(idleTuckRunnable)
        if (!state.autoTuckEnabled || isDragging || visibility != VISIBLE || !isAttachedToWindow) {
            return
        }
        mainHandler.postDelayed(idleTuckRunnable, IDLE_TUCK_DELAY_MS)
    }

    fun cancelIdleTuckTimer() {
        mainHandler.removeCallbacks(idleTuckRunnable)
        tuckAnimator?.cancel()
        tuckAnimator = null
    }

    fun cancelAllAnimations() {
        cancelIdleTuckTimer()
        cancelSprings()
        if (layoutUpdateScheduled) {
            choreographer.removeFrameCallback(frameCallback)
            layoutUpdateScheduled = false
        }
    }

    /**
     * Immediately restores the bubble head to 100% opacity and untucked edge position.
     */
    fun restoreFromTuck(immediate: Boolean = true) {
        tuckAnimator?.cancel()
        tuckAnimator = null
        if (!isTucked && alpha >= 0.99f) return

        isTucked = false
        val bounds = listener.getDisplayBounds()
        val targetX = computeEdgeX(snappedEdge, bounds, tucked = false)
        val lp = windowLayoutParams

        if (immediate || state.isEInk || lp == null) {
            alpha = 1f
            if (lp != null) {
                applyWindowPosition(targetX, lp.y)
            }
            return
        }

        val startX = lp.x
        val startAlpha = alpha
        tuckAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 140L
            interpolator = DecelerateInterpolator()
            addUpdateListener { anim ->
                val t = anim.animatedValue as Float
                alpha = startAlpha + (1f - startAlpha) * t
                val nextX = (startX + (targetX - startX) * t).roundToInt()
                applyWindowPosition(nextX, lp.y)
            }
            start()
        }
    }

    /**
     * Recomputes the window coordinates from `(snappedEdge, normalizedY)` after
     * an orientation, foldable, or display bounds change.
     */
    fun repositionForDisplayBounds(bounds: DisplayBounds) {
        if (windowLayoutParams == null || !isAttachedToWindow) return
        cancelSprings()
        tuckAnimator?.cancel()
        tuckAnimator = null

        val targetX = computeEdgeX(snappedEdge, bounds, tucked = isTucked && state.autoTuckEnabled)
        val targetY = computeYFromNormalized(normalizedY, bounds)
        applyWindowPosition(targetX, targetY)

        if (!isTucked && visibility == VISIBLE && !isDragging) {
            scheduleIdleTuckTimer()
        }
    }

    fun getHeadCenterOnScreen(): PointF {
        val lp = windowLayoutParams
        val x = lp?.x ?: 0
        val y = lp?.y ?: 0
        return PointF(x + viewSizePx / 2f, y + viewSizePx / 2f)
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        super.onLayout(changed, left, top, right, bottom)
        // Exclude the bubble head's bounds from Android 10+ edge-back gesture navigation.
        if (width > 0 && height > 0) {
            exclusionRects[0].set(0, 0, width, height)
            ViewCompat.setSystemGestureExclusionRects(this, exclusionRects)
        }
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        val lp = windowLayoutParams ?: return false

        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                cancelAllAnimations()
                restoreFromTuck(immediate = true)

                downRawX = event.rawX
                downRawY = event.rawY
                startWindowX = lp.x
                startWindowY = lp.y
                isDragging = false
                isOverDismiss = false

                velocityTracker?.recycle()
                velocityTracker = VelocityTracker.obtain().apply {
                    addMovement(event)
                }
                return true
            }

            MotionEvent.ACTION_MOVE -> {
                velocityTracker?.addMovement(event)
                val dx = event.rawX - downRawX
                val dy = event.rawY - downRawY

                if (!isDragging && hypot(dx.toDouble(), dy.toDouble()) >= touchSlop) {
                    isDragging = true
                    listener.onDragStarted()
                }

                if (isDragging) {
                    val rawX = (startWindowX + dx).roundToInt()
                    val rawY = (startWindowY + dy).roundToInt()
                    val centerX = rawX + viewSizePx / 2f
                    val centerY = rawY + viewSizePx / 2f

                    val magneticTarget = listener.onDragMoved(centerX, centerY)
                    isOverDismiss = magneticTarget != null

                    if (magneticTarget != null) {
                        val magX = (magneticTarget.x - viewSizePx / 2f).roundToInt()
                        val magY = (magneticTarget.y - viewSizePx / 2f).roundToInt()
                        // Pull smoothly toward the magnetic dismiss circle center
                        val pulledX = (rawX + (magX - rawX) * 0.65f).roundToInt()
                        val pulledY = (rawY + (magY - rawY) * 0.65f).roundToInt()
                        scheduleChoreographerPosition(pulledX, pulledY)
                    } else {
                        scheduleChoreographerPosition(rawX, rawY)
                    }
                }
                return true
            }

            MotionEvent.ACTION_UP -> {
                velocityTracker?.addMovement(event)
                velocityTracker?.computeCurrentVelocity(1000)
                val vx = velocityTracker?.xVelocity ?: 0f
                val vy = velocityTracker?.yVelocity ?: 0f
                velocityTracker?.recycle()
                velocityTracker = null

                if (!isDragging) {
                    performClick()
                    val center = getHeadCenterOnScreen()
                    listener.onTapped(center.x, center.y)
                    return true
                }

                isDragging = false
                val droppedOnDismiss = isOverDismiss
                isOverDismiss = false
                listener.onDragEnded(droppedOnDismiss)

                if (!droppedOnDismiss) {
                    snapToNearestEdge(vx, vy)
                }
                return true
            }

            MotionEvent.ACTION_CANCEL -> {
                velocityTracker?.recycle()
                velocityTracker = null

                if (isDragging) {
                    isDragging = false
                    isOverDismiss = false
                    listener.onDragEnded(droppedOnDismiss = false)
                    snapToNearestEdge(0f, 0f)
                } else {
                    scheduleIdleTuckTimer()
                }
                return true
            }
        }
        return super.onTouchEvent(event)
    }

    override fun performClick(): Boolean {
        super.performClick()
        return true
    }

    private fun scheduleChoreographerPosition(x: Int, y: Int) {
        pendingLayoutX = x
        pendingLayoutY = y
        if (!layoutUpdateScheduled) {
            layoutUpdateScheduled = true
            choreographer.postFrameCallback(frameCallback)
        }
    }

    private fun applyWindowPosition(x: Int, y: Int) {
        val lp = windowLayoutParams ?: return
        if (lp.x == x && lp.y == y) return
        lp.x = x
        lp.y = y
        if (isAttachedToWindow) {
            try {
                windowManager.updateViewLayout(this, lp)
            } catch (e: IllegalArgumentException) {
                Log.w(TAG, "Window detached before updateViewLayout: ${e.message}")
            }
        }
    }

    private fun snapToNearestEdge(velocityX: Float, velocityY: Float) {
        val lp = windowLayoutParams ?: return
        val bounds = listener.getDisplayBounds()
        val currentCenterX = lp.x + viewSizePx / 2f
        val projectedCenterX = currentCenterX + velocityX * 0.14f

        snappedEdge = if (projectedCenterX < bounds.screenWidth / 2f) Edge.LEFT else Edge.RIGHT

        val targetX = computeEdgeX(snappedEdge, bounds, tucked = false)
        val projectedY = (lp.y + velocityY * 0.08f).roundToInt()
        val targetY = clampWindowY(projectedY, bounds)
        normalizedY = computeNormalizedY(targetY, bounds)

        if (state.isEInk) {
            applyWindowPosition(targetX, targetY)
            scheduleIdleTuckTimer()
            return
        }

        cancelSprings()

        var xSettled = false
        var ySettled = false
        val onMaybeAllSettled = {
            if (xSettled && ySettled && !isDragging && visibility == VISIBLE) {
                scheduleIdleTuckTimer()
            }
        }

        val startX = lp.x.toFloat()
        val startY = lp.y.toFloat()

        val clampedVx = velocityX.coerceIn(-MAX_SPRING_VELOCITY, MAX_SPRING_VELOCITY)
        val clampedVy = velocityY.coerceIn(-MAX_SPRING_VELOCITY, MAX_SPRING_VELOCITY)

        if (abs(startX - targetX) < 1f) {
            applyWindowPosition(targetX, lp.y)
            xSettled = true
        } else {
            val holderX = FloatValueHolder(startX)
            springX = SpringAnimation(holderX).apply {
                spring = SpringForce(targetX.toFloat()).apply {
                    dampingRatio = SPRING_DAMPING
                    stiffness = SPRING_STIFFNESS
                }
                setStartVelocity(clampedVx)
                addUpdateListener { _, value, _ ->
                    applyWindowPosition(value.roundToInt(), lp.y)
                }
                addEndListener { _, canceled, _, _ ->
                    if (!canceled) {
                        applyWindowPosition(targetX, lp.y)
                        xSettled = true
                        onMaybeAllSettled()
                    }
                }
                start()
            }
        }

        if (abs(startY - targetY) < 1f) {
            applyWindowPosition(lp.x, targetY)
            ySettled = true
        } else {
            val holderY = FloatValueHolder(startY)
            springY = SpringAnimation(holderY).apply {
                spring = SpringForce(targetY.toFloat()).apply {
                    dampingRatio = SpringForce.DAMPING_RATIO_NO_BOUNCY
                    stiffness = SPRING_STIFFNESS
                }
                setStartVelocity(clampedVy * 0.45f)
                addUpdateListener { _, value, _ ->
                    applyWindowPosition(lp.x, value.roundToInt())
                }
                addEndListener { _, canceled, _, _ ->
                    if (!canceled) {
                        applyWindowPosition(lp.x, targetY)
                        ySettled = true
                        onMaybeAllSettled()
                    }
                }
                start()
            }
        }

        onMaybeAllSettled()
    }

    private fun performIdleEdgeTuck() {
        if (!state.autoTuckEnabled || isDragging || visibility != VISIBLE || !isAttachedToWindow) {
            return
        }
        val lp = windowLayoutParams ?: return
        val bounds = listener.getDisplayBounds()
        val tuckedX = computeEdgeX(snappedEdge, bounds, tucked = true)
        isTucked = true

        if (state.isEInk) {
            alpha = TUCK_ALPHA
            applyWindowPosition(tuckedX, lp.y)
            return
        }

        tuckAnimator?.cancel()
        val startX = lp.x
        val startAlpha = alpha
        tuckAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = TUCK_ANIM_DURATION_MS
            interpolator = DecelerateInterpolator()
            addUpdateListener { anim ->
                val t = anim.animatedValue as Float
                alpha = startAlpha + (TUCK_ALPHA - startAlpha) * t
                val nextX = (startX + (tuckedX - startX) * t).roundToInt()
                applyWindowPosition(nextX, lp.y)
            }
            start()
        }
    }

    private fun cancelSprings() {
        springX?.cancel()
        springX = null
        springY?.cancel()
        springY = null
    }

    private fun computeEdgeX(edge: Edge, bounds: DisplayBounds, tucked: Boolean): Int {
        return when (edge) {
            Edge.LEFT -> {
                if (tucked) {
                    (-(headDiameterPx * TUCK_FRACTION) - badgeOverflowPx).roundToInt()
                } else {
                    (edgeMarginPx - badgeOverflowPx).roundToInt()
                }
            }
            Edge.RIGHT -> {
                if (tucked) {
                    (bounds.screenWidth + headDiameterPx * TUCK_FRACTION - badgeOverflowPx - headDiameterPx).roundToInt()
                } else {
                    (bounds.screenWidth - edgeMarginPx - badgeOverflowPx - headDiameterPx).roundToInt()
                }
            }
        }
    }

    private fun getMinWindowY(bounds: DisplayBounds): Int {
        return (bounds.topInset + verticalMarginPx - badgeOverflowPx).roundToInt()
    }

    private fun getMaxWindowY(bounds: DisplayBounds): Int {
        val minY = getMinWindowY(bounds)
        val maxY = (bounds.screenHeight - bounds.bottomInset - verticalMarginPx - headDiameterPx - badgeOverflowPx).roundToInt()
        return maxY.coerceAtLeast(minY)
    }

    private fun clampWindowY(rawY: Int, bounds: DisplayBounds): Int {
        return rawY.coerceIn(getMinWindowY(bounds), getMaxWindowY(bounds))
    }

    private fun computeNormalizedY(windowY: Int, bounds: DisplayBounds): Float {
        val minY = getMinWindowY(bounds)
        val maxY = getMaxWindowY(bounds)
        val span = (maxY - minY).coerceAtLeast(1)
        return ((windowY - minY).toFloat() / span.toFloat()).coerceIn(0f, 1f)
    }

    private fun computeYFromNormalized(ratio: Float, bounds: DisplayBounds): Int {
        val minY = getMinWindowY(bounds)
        val maxY = getMaxWindowY(bounds)
        val span = (maxY - minY).coerceAtLeast(0)
        return (minY + span * ratio.coerceIn(0f, 1f)).roundToInt()
    }

    private fun loadCoverBitmapAsync(coverPath: String?) {
        loadedCoverPath = coverPath
        val generation = ++loadGeneration

        if (coverPath.isNullOrBlank()) {
            replaceCoverBitmap(null)
            return
        }

        val targetPx = headDiameterPx.roundToInt().coerceAtLeast(64)
        decodeScope.launch {
            val decoded = withContext(Dispatchers.IO) {
                decodeSampledSquareCover(coverPath, targetPx)
            }
            if (generation == loadGeneration) {
                replaceCoverBitmap(decoded)
            } else {
                decoded?.recycle()
            }
        }
    }

    private fun replaceCoverBitmap(newBitmap: Bitmap?) {
        val previous = coverBitmap
        coverBitmap = newBitmap
        if (previous != null && previous !== newBitmap && !previous.isRecycled) {
            previous.recycle()
        }
        invalidate()
    }

    private fun decodeSampledSquareCover(path: String, targetSizePx: Int): Bitmap? {
        return try {
            val file = File(path)
            if (!file.exists() || !file.isFile) return null

            val boundsOpts = BitmapFactory.Options().apply {
                inJustDecodeBounds = true
            }
            BitmapFactory.decodeFile(path, boundsOpts)
            val srcW = boundsOpts.outWidth
            val srcH = boundsOpts.outHeight
            if (srcW <= 0 || srcH <= 0) return null

            var inSampleSize = 1
            val halfW = srcW / 2
            val halfH = srcH / 2
            while ((halfW / inSampleSize) >= targetSizePx && (halfH / inSampleSize) >= targetSizePx) {
                inSampleSize *= 2
            }

            val decodeOpts = BitmapFactory.Options().apply {
                this.inSampleSize = inSampleSize
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            val raw = BitmapFactory.decodeFile(path, decodeOpts) ?: return null

            val cropSize = min(raw.width, raw.height)
            val cropX = (raw.width - cropSize) / 2
            val cropY = (raw.height - cropSize) / 2

            val squared = Bitmap.createBitmap(raw, cropX, cropY, cropSize, cropSize)
            if (squared !== raw) {
                raw.recycle()
            }

            if (squared.width == targetSizePx && squared.height == targetSizePx) {
                squared
            } else {
                val scaled = Bitmap.createScaledBitmap(squared, targetSizePx, targetSizePx, true)
                if (scaled !== squared) {
                    squared.recycle()
                }
                scaled
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to decode cover bitmap at $path: ${e.message}")
            null
        }
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val cx = width / 2f
        val cy = height / 2f
        val sharpSquare = state.cornerStyle == "sharp" || state.themeName == "console"
        val sharpRadius = 4f * density

        coverRect.set(
            cx - headRadiusPx,
            cy - headRadiusPx,
            cx + headRadiusPx,
            cy + headRadiusPx,
        )

        // Subtle elevation shadow (omitted in E-Ink & Console CRT for crisp flat contrast)
        if (!state.isEInk && state.themeName != "console") {
            if (sharpSquare) {
                ringRect.set(
                    coverRect.left,
                    coverRect.top + 2.5f * density,
                    coverRect.right,
                    coverRect.bottom + 2.5f * density,
                )
                canvas.drawRoundRect(ringRect, sharpRadius, sharpRadius, shadowPaint)
            } else {
                canvas.drawCircle(cx, cy + 2.5f * density, headRadiusPx + 1f * density, shadowPaint)
            }
        }

        // Clipped circular or sharp-square book cover / monogram
        clipPath.reset()
        if (sharpSquare) {
            clipPath.addRoundRect(coverRect, sharpRadius, sharpRadius, Path.Direction.CW)
        } else {
            clipPath.addCircle(cx, cy, headRadiusPx, Path.Direction.CW)
        }

        val saveCount = canvas.save()
        canvas.clipPath(clipPath)

        val bmp = coverBitmap
        if (bmp != null && !bmp.isRecycled) {
            canvas.drawBitmap(bmp, null, coverRect, coverBitmapPaint)
        } else {
            drawMonogramFallback(canvas, cx, cy)
        }
        canvas.restoreToCount(saveCount)

        // Outer ring themed per AppAmbianceTheme tokens
        if (state.isEInk) {
            ringPaint.color = COLOR_EINK_INK
            ringPaint.strokeWidth = 1.5f * density
        } else if (state.themeName == "console") {
            ringPaint.color = state.accentColor
            ringPaint.strokeWidth = 1.75f * density
        } else if (state.themeName == "oledMidnight") {
            ringPaint.color = state.accentColor
            ringPaint.strokeWidth = 1.5f * density
        } else if (state.borderColor != null) {
            ringPaint.color = state.borderColor!!
            ringPaint.strokeWidth = 2f * density
        } else {
            ringPaint.color = 0xE6FFFFFF.toInt()
            ringPaint.strokeWidth = 2f * density
        }

        val inset = ringPaint.strokeWidth / 2f
        if (sharpSquare) {
            ringRect.set(
                coverRect.left + inset,
                coverRect.top + inset,
                coverRect.right - inset,
                coverRect.bottom - inset,
            )
            canvas.drawRoundRect(ringRect, sharpRadius, sharpRadius, ringPaint)
        } else {
            canvas.drawCircle(cx, cy, headRadiusPx - inset, ringPaint)
        }

        // Top-right count badge (only when > 1 book open)
        if (state.count > 1) {
            drawCountBadge(canvas, cx, cy)
        }

        // Bottom-right static TTS badge (only when TTS is playing)
        if (state.isTtsPlaying) {
            drawTtsBadge(canvas, cx, cy)
        }
    }

    private fun drawMonogramFallback(canvas: Canvas, cx: Float, cy: Float) {
        if (state.isEInk) {
            fallbackBgPaint.shader = null
            fallbackBgPaint.color = COLOR_EINK_PLACEHOLDER
            canvas.drawRect(coverRect, fallbackBgPaint)
            monogramPaint.color = COLOR_EINK_INK
        } else if (state.themeName == "console" || state.themeName == "oledMidnight") {
            fallbackBgPaint.shader = null
            fallbackBgPaint.color = Color.BLACK
            canvas.drawRect(coverRect, fallbackBgPaint)
            monogramPaint.color = state.accentColor
        } else if (state.themeName == "nord" && state.surfaceColor != null) {
            fallbackBgPaint.shader = null
            fallbackBgPaint.color = state.surfaceColor!!
            canvas.drawRect(coverRect, fallbackBgPaint)
            monogramPaint.color = state.accentColor
        } else {
            val idx = if (state.title.isEmpty()) {
                0
            } else {
                Math.floorMod(state.title.hashCode(), PRESET_GRADIENTS.size)
            }
            if (cachedGradientIndex != idx || cachedGradientShader == null) {
                cachedGradientIndex = idx
                val colors = PRESET_GRADIENTS[idx]
                cachedGradientShader = LinearGradient(
                    coverRect.left,
                    coverRect.top,
                    coverRect.right,
                    coverRect.bottom,
                    colors[0],
                    colors[1],
                    Shader.TileMode.CLAMP,
                )
            }
            fallbackBgPaint.shader = cachedGradientShader
            canvas.drawRect(coverRect, fallbackBgPaint)
            monogramPaint.color = Color.WHITE
        }

        val monogram = extractMonogram(state.title)
        val fm = monogramPaint.fontMetrics
        val baseline = cy - (fm.ascent + fm.descent) / 2f
        canvas.drawText(monogram, cx, baseline, monogramPaint)
    }

    private fun drawCountBadge(canvas: Canvas, headCx: Float, headCy: Float) {
        val text = if (state.count > 99) "99+" else state.count.toString()
        val badgeRadius = 10f * density
        val badgeCx = headCx + headRadiusPx * 0.72f
        val badgeCy = headCy - headRadiusPx * 0.72f

        val textWidth = badgeTextPaint.measureText(text)
        val halfWidth = (textWidth / 2f + 4.5f * density).coerceAtLeast(badgeRadius)

        badgePillRect.set(
            badgeCx - halfWidth,
            badgeCy - badgeRadius,
            badgeCx + halfWidth,
            badgeCy + badgeRadius,
        )

        if (state.isEInk) {
            badgeFillPaint.color = COLOR_EINK_INK
            badgeStrokePaint.color = COLOR_EINK_PAPER
            badgeTextPaint.color = COLOR_EINK_PAPER
        } else {
            badgeFillPaint.color = state.accentColor
            badgeStrokePaint.color = Color.WHITE
            badgeTextPaint.color = Color.WHITE
        }

        canvas.drawRoundRect(badgePillRect, badgeRadius, badgeRadius, badgeFillPaint)
        canvas.drawRoundRect(badgePillRect, badgeRadius, badgeRadius, badgeStrokePaint)

        val fm = badgeTextPaint.fontMetrics
        val baseline = badgeCy - (fm.ascent + fm.descent) / 2f
        canvas.drawText(text, badgeCx, baseline, badgeTextPaint)
    }

    private fun drawTtsBadge(canvas: Canvas, headCx: Float, headCy: Float) {
        val badgeRadius = 10f * density
        val badgeCx = headCx + headRadiusPx * 0.72f
        val badgeCy = headCy + headRadiusPx * 0.72f

        if (state.isEInk) {
            badgeFillPaint.color = COLOR_EINK_PAPER
            badgeStrokePaint.color = COLOR_EINK_INK
            speakerPaint.color = COLOR_EINK_INK
            speakerWavePaint.color = COLOR_EINK_INK
        } else {
            badgeFillPaint.color = 0xFF1A1D24.toInt()
            badgeStrokePaint.color = Color.WHITE
            speakerPaint.color = Color.WHITE
            speakerWavePaint.color = Color.WHITE
        }

        canvas.drawCircle(badgeCx, badgeCy, badgeRadius, badgeFillPaint)
        canvas.drawCircle(badgeCx, badgeCy, badgeRadius - badgeStrokePaint.strokeWidth / 2f, badgeStrokePaint)

        // Static compact speaker icon (zero per-frame animation)
        val s = 4.2f * density
        speakerBodyPath.reset()
        speakerBodyPath.moveTo(badgeCx - s * 1.05f, badgeCy - s * 0.42f)
        speakerBodyPath.lineTo(badgeCx - s * 0.42f, badgeCy - s * 0.42f)
        speakerBodyPath.lineTo(badgeCx + s * 0.15f, badgeCy - s * 0.92f)
        speakerBodyPath.lineTo(badgeCx + s * 0.15f, badgeCy + s * 0.92f)
        speakerBodyPath.lineTo(badgeCx - s * 0.42f, badgeCy + s * 0.42f)
        speakerBodyPath.lineTo(badgeCx - s * 1.05f, badgeCy + s * 0.42f)
        speakerBodyPath.close()
        canvas.drawPath(speakerBodyPath, speakerPaint)

        speakerWaveRect.set(
            badgeCx - s * 0.15f,
            badgeCy - s * 0.65f,
            badgeCx + s * 0.95f,
            badgeCy + s * 0.65f,
        )
        canvas.drawArc(speakerWaveRect, -45f, 90f, false, speakerWavePaint)
    }

    private fun extractMonogram(title: String): String {
        val words = title.trim()
            .split(Regex("\\s+"))
            .map { word -> word.filter { it.isLetterOrDigit() } }
            .filter { it.isNotEmpty() }

        return when {
            words.isEmpty() -> "F"
            words.size == 1 -> words[0].first().uppercaseChar().toString()
            else -> "${words[0].first().uppercaseChar()}${words[1].first().uppercaseChar()}"
        }
    }

    fun cleanup() {
        cancelAllAnimations()
        velocityTracker?.recycle()
        velocityTracker = null
        decodeScope.cancel()
        val bmp = coverBitmap
        coverBitmap = null
        if (bmp != null && !bmp.isRecycled) {
            bmp.recycle()
        }
    }
}
