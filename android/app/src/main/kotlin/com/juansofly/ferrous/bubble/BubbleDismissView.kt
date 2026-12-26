package com.juansofly.ferrous.bubble

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.PointF
import android.graphics.RectF
import android.graphics.Typeface
import android.os.Build
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.View
import android.view.WindowManager
import android.view.animation.DecelerateInterpolator
import android.view.animation.OvershootInterpolator

/**
 * Native bottom magnetic `X` dismiss target displayed only while the user drags
 * the collapsed floating bubble head.
 *
 * Clearly labels `"Close all (N)"` when more than one book is open in the
 * collapsed bubble stack so users distinguish dismissing the entire stack from
 * removing a single book inside the expanded bubble strip.
 */
class BubbleDismissView(context: Context) : View(context) {

    companion object {
        private const val CIRCLE_DIAMETER_DP = 56f
        private const val HOVER_SCALE = 1.18f
        private const val MAGNETIC_RADIUS_DP = 68f
        private const val BOTTOM_MARGIN_DP = 28f
        private const val LABEL_TOP_GAP_DP = 10f
        private const val CONTAINER_HEIGHT_DP = 136f

        private const val COLOR_NORMAL_BG = 0xD91A1D24.toInt()
        private const val COLOR_HOVER_BG = 0xFFE03E3E.toInt()
        private const val COLOR_NORMAL_RING = 0x66FFFFFF
        private const val COLOR_LABEL_BG = 0xCC1A1D24.toInt()

        // Kindle Carta 1300 E-Ink Paper palette (matches EInkTokens)
        private const val COLOR_EINK_PAPER = 0xFFEAE6DF.toInt()
        private const val COLOR_EINK_INK = 0xFF1A1A18.toInt()
    }

    private val density = resources.displayMetrics.density
    private val circleRadiusPx = (CIRCLE_DIAMETER_DP * density) / 2f
    private val bottomMarginPx = BOTTOM_MARGIN_DP * density
    private val labelTopGapPx = LABEL_TOP_GAP_DP * density
    private val containerHeightPx = (CONTAINER_HEIGHT_DP * density).toInt()
    val magneticRadiusPx: Float = MAGNETIC_RADIUS_DP * density

    private var bookCount: Int = 1
    private var isEInk: Boolean = false
    private var themeName: String? = null
    private var themeSurfaceColor: Int? = null
    private var themeBorderColor: Int? = null
    private var cornerStyle: String? = null
    private var isHovered: Boolean = false
    private var currentCircleScale: Float = 1f
    private var scaleAnimator: ValueAnimator? = null
    private var visibilityAnimator: ValueAnimator? = null
    private val targetRect = RectF()

    private val circleFillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }
    private val circleStrokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 1.5f * density
    }
    private val crossPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 2.4f * density
        strokeCap = Paint.Cap.ROUND
    }
    private val labelBgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }
    private val labelStrokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 1.25f * density
    }
    private val labelTextPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        textSize = 12.5f * density
        typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        textAlign = Paint.Align.CENTER
    }
    private val labelPillRect = RectF()
    private val locationOnScreen = IntArray(2)

    init {
        visibility = GONE
        alpha = 0f
        isClickable = false
        isFocusable = false
    }

    fun createWindowLayoutParams(bottomInsetPx: Int): WindowManager.LayoutParams {
        val windowType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }

        return WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            containerHeightPx + bottomInsetPx,
            windowType,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
            x = 0
            y = 0
        }
    }

    fun updateState(
        bookCount: Int,
        isEInk: Boolean,
        themeName: String? = null,
        surfaceColor: Int? = null,
        borderColor: Int? = null,
        cornerStyle: String? = null,
    ) {
        val normalizedCount = bookCount.coerceAtLeast(1)
        if (this.bookCount != normalizedCount ||
            this.isEInk != isEInk ||
            this.themeName != themeName ||
            this.themeSurfaceColor != surfaceColor ||
            this.themeBorderColor != borderColor ||
            this.cornerStyle != cornerStyle
        ) {
            this.bookCount = normalizedCount
            this.isEInk = isEInk
            this.themeName = themeName
            this.themeSurfaceColor = surfaceColor
            this.themeBorderColor = borderColor
            this.cornerStyle = cornerStyle
            invalidate()
        }
    }

    fun show() {
        visibilityAnimator?.cancel()
        if (visibility == VISIBLE && alpha >= 0.99f) return

        visibility = VISIBLE
        if (isEInk) {
            alpha = 1f
            translationY = 0f
            invalidate()
            return
        }

        val startAlpha = alpha
        val startTranslation = if (startAlpha <= 0.01f) 24f * density else translationY
        translationY = startTranslation

        visibilityAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 160L
            interpolator = DecelerateInterpolator()
            addUpdateListener { anim ->
                val t = anim.animatedValue as Float
                alpha = startAlpha + (1f - startAlpha) * t
                translationY = startTranslation * (1f - t)
            }
            start()
        }
    }

    fun hide(immediate: Boolean = false) {
        visibilityAnimator?.cancel()
        setHovered(false, triggerHaptic = false)

        if (visibility != VISIBLE) return

        if (immediate || isEInk) {
            alpha = 0f
            translationY = 0f
            visibility = GONE
            return
        }

        val startAlpha = alpha
        val targetTranslation = 24f * density
        visibilityAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 130L
            interpolator = DecelerateInterpolator()
            addUpdateListener { anim ->
                val t = anim.animatedValue as Float
                alpha = startAlpha * (1f - t)
                translationY = targetTranslation * t
            }
            addListener(object : AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: Animator) {
                    if (alpha <= 0.02f) {
                        visibility = GONE
                        translationY = 0f
                    }
                }
            })
            start()
        }
    }

    fun setHovered(hovered: Boolean, triggerHaptic: Boolean = true) {
        if (this.isHovered == hovered) return
        this.isHovered = hovered

        if (hovered && triggerHaptic) {
            val feedback = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                HapticFeedbackConstants.CONFIRM
            } else {
                HapticFeedbackConstants.VIRTUAL_KEY
            }
            performHapticFeedback(feedback, HapticFeedbackConstants.FLAG_IGNORE_GLOBAL_SETTING)
        }

        val targetScale = if (hovered) HOVER_SCALE else 1f
        scaleAnimator?.cancel()

        if (isEInk) {
            currentCircleScale = targetScale
            invalidate()
            return
        }

        scaleAnimator = ValueAnimator.ofFloat(currentCircleScale, targetScale).apply {
            duration = 150L
            interpolator = if (hovered) OvershootInterpolator(1.6f) else DecelerateInterpolator()
            addUpdateListener { anim ->
                currentCircleScale = anim.animatedValue as Float
                invalidate()
            }
            start()
        }
    }

    /**
     * Returns the center of the circular `X` target in absolute screen pixels.
     */
    fun getTargetCenterInScreen(screenWidth: Int, screenHeight: Int, bottomInsetPx: Int): PointF {
        if (isAttachedToWindow && width > 0 && height > 0) {
            getLocationOnScreen(locationOnScreen)
            val cx = locationOnScreen[0] + width / 2f
            val cy = locationOnScreen[1] + getCircleCenterY()
            return PointF(cx, cy)
        }
        val cx = screenWidth / 2f
        val cy = screenHeight - bottomInsetPx - bottomMarginPx - 30f * density - circleRadiusPx
        return PointF(cx, cy)
    }

    private fun getCircleCenterY(): Float {
        // Reserve space below the circle for the label pill and bottom padding.
        return (height - bottomMarginPx - 30f * density - circleRadiusPx)
            .coerceAtLeast(circleRadiusPx * HOVER_SCALE + 8f * density)
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if (width <= 0 || height <= 0) return

        val cx = width / 2f
        val cy = getCircleCenterY()
        val radius = circleRadiusPx * currentCircleScale
        val isConsole = themeName == "console"
        val isSharp = isEInk || isConsole || cornerStyle == "sharp"
        val customSurface = themeSurfaceColor
        val customBorder = themeBorderColor

        if (isEInk) {
            circleFillPaint.color = if (isHovered) COLOR_EINK_INK else COLOR_EINK_PAPER
            circleStrokePaint.color = COLOR_EINK_INK
            crossPaint.color = if (isHovered) COLOR_EINK_PAPER else COLOR_EINK_INK
        } else if (isConsole) {
            circleFillPaint.color = if (isHovered) COLOR_HOVER_BG else Color.BLACK
            circleStrokePaint.color = if (isHovered) Color.WHITE else (customBorder ?: 0xFF00FF41.toInt())
            crossPaint.color = if (isHovered) Color.WHITE else 0xFF00FF41.toInt()
        } else {
            val baseBg = customSurface?.let { (it and 0x00FFFFFF) or 0xE6000000.toInt() }
                ?: COLOR_NORMAL_BG
            val isLightSurface = customSurface != null &&
                (Color.red(customSurface) * 299 + Color.green(customSurface) * 587 + Color.blue(customSurface) * 114) / 1000 > 150
            circleFillPaint.color = if (isHovered) COLOR_HOVER_BG else baseBg
            circleStrokePaint.color = if (isHovered) Color.WHITE else (customBorder ?: COLOR_NORMAL_RING)
            crossPaint.color = if (isHovered) Color.WHITE else (if (isLightSurface) 0xFF1A1A18.toInt() else Color.WHITE)
        }

        // Draw circular or sharp-square X target
        if (isConsole) {
            val corner = 4f * density
            targetRect.set(cx - radius, cy - radius, cx + radius, cy + radius)
            canvas.drawRoundRect(targetRect, corner, corner, circleFillPaint)
            val strokeInset = circleStrokePaint.strokeWidth / 2f
            targetRect.inset(strokeInset, strokeInset)
            canvas.drawRoundRect(targetRect, corner, corner, circleStrokePaint)
        } else {
            canvas.drawCircle(cx, cy, radius, circleFillPaint)
            canvas.drawCircle(cx, cy, radius - circleStrokePaint.strokeWidth / 2f, circleStrokePaint)
        }

        val arm = 9.5f * density * currentCircleScale
        canvas.drawLine(cx - arm, cy - arm, cx + arm, cy + arm, crossPaint)
        canvas.drawLine(cx + arm, cy - arm, cx - arm, cy + arm, crossPaint)

        // Draw label pill ("Close" or "Close all (N)")
        val label = if (bookCount > 1) "Close all ($bookCount)" else "Close"
        val textWidth = labelTextPaint.measureText(label)
        val fm = labelTextPaint.fontMetrics
        val textHeight = fm.descent - fm.ascent
        val pillPadH = 12f * density
        val pillPadV = 4.5f * density
        val pillTop = cy + circleRadiusPx * HOVER_SCALE + labelTopGapPx
        val pillBottom = pillTop + textHeight + pillPadV * 2f
        val pillHalfW = textWidth / 2f + pillPadH
        val pillCorner = if (isSharp) 2f * density else (pillBottom - pillTop) / 2f

        labelPillRect.set(cx - pillHalfW, pillTop, cx + pillHalfW, pillBottom)

        if (isEInk) {
            labelBgPaint.color = if (isHovered) COLOR_EINK_INK else COLOR_EINK_PAPER
            labelStrokePaint.color = COLOR_EINK_INK
            labelTextPaint.color = if (isHovered) COLOR_EINK_PAPER else COLOR_EINK_INK
            canvas.drawRoundRect(labelPillRect, pillCorner, pillCorner, labelBgPaint)
            canvas.drawRoundRect(labelPillRect, pillCorner, pillCorner, labelStrokePaint)
        } else {
            labelBgPaint.color = if (isHovered) COLOR_HOVER_BG else circleFillPaint.color
            labelStrokePaint.color = circleStrokePaint.color
            labelTextPaint.color = crossPaint.color
            canvas.drawRoundRect(labelPillRect, pillCorner, pillCorner, labelBgPaint)
            if (isConsole || customBorder != null) {
                canvas.drawRoundRect(labelPillRect, pillCorner, pillCorner, labelStrokePaint)
            }
        }

        val textBaseline = labelPillRect.centerY() - (fm.ascent + fm.descent) / 2f
        canvas.drawText(label, cx, textBaseline, labelTextPaint)
    }

    fun cleanup() {
        scaleAnimator?.cancel()
        scaleAnimator = null
        visibilityAnimator?.cancel()
        visibilityAnimator = null
    }
}
