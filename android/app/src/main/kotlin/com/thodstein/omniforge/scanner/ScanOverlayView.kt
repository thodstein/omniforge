package com.thodstein.omniforge.scanner

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.view.View
import kotlin.math.min

/**
 * Оверлей поверх предпросмотра камеры: подсветка найденного четырёхугольника
 * документа, затемнение фона и уголки-подсказки, пока границы не найдены.
 */
class ScanOverlayView(
    context: Context,
) : View(context) {
    private var quad: DocumentQuad? = null
    private var rotationDegrees: Int = 0
    private var frameWidth: Int = 4
    private var frameHeight: Int = 3

    private val density = resources.displayMetrics.density
    private val scrimPaint =
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(102, 0, 0, 0)
            style = Paint.Style.FILL
        }
    private val borderPaint =
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.rgb(76, 210, 132)
            style = Paint.Style.STROKE
            strokeWidth = 3f * density
            strokeJoin = Paint.Join.ROUND
            strokeCap = Paint.Cap.ROUND
        }
    private val cornerFillPaint =
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            style = Paint.Style.FILL
        }
    private val cornerStrokePaint =
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.rgb(76, 210, 132)
            style = Paint.Style.STROKE
            strokeWidth = 2.5f * density
        }
    private val guidePaint =
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(210, 255, 255, 255)
            style = Paint.Style.STROKE
            strokeWidth = 3f * density
            strokeCap = Paint.Cap.ROUND
            pathEffect = DashPathEffect(floatArrayOf(14f * density, 10f * density), 0f)
        }
    private val guideFillPaint =
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(40, 255, 255, 255)
            style = Paint.Style.FILL
        }

    fun setDetection(
        quad: DocumentQuad?,
        rotationDegrees: Int,
        frameWidth: Int,
        frameHeight: Int,
    ) {
        this.quad = quad
        this.rotationDegrees = ((rotationDegrees % 360) + 360) % 360
        if (frameWidth > 0 && frameHeight > 0) {
            this.frameWidth = frameWidth
            this.frameHeight = frameHeight
        }
        invalidate()
    }

    fun clearDetection() {
        this.quad = null
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val viewW = width.toFloat()
        val viewH = height.toFloat()
        if (viewW <= 0f || viewH <= 0f) return
        val content = contentRect(viewW, viewH)
        val currentQuad = quad
        if (currentQuad == null) {
            drawGuide(canvas, content)
            return
        }
        val pts =
            currentQuad.points().map { point ->
                val upright = rotate(point.x, point.y, rotationDegrees)
                android.graphics.PointF(
                    content.left + upright.first * content.width(),
                    content.top + upright.second * content.height(),
                )
            }
        val polygon =
            Path().apply {
                moveTo(pts[0].x, pts[0].y)
                lineTo(pts[1].x, pts[1].y)
                lineTo(pts[2].x, pts[2].y)
                lineTo(pts[3].x, pts[3].y)
                close()
            }
        val scrim =
            Path().apply {
                fillType = Path.FillType.EVEN_ODD
                addRect(content, Path.Direction.CW)
                addPath(polygon, 0f, 0f)
            }
        canvas.drawPath(scrim, scrimPaint)
        canvas.drawPath(polygon, borderPaint)
        val handleRadius = 5.5f * density
        for (point in pts) {
            canvas.drawCircle(point.x, point.y, handleRadius, cornerFillPaint)
            canvas.drawCircle(point.x, point.y, handleRadius, cornerStrokePaint)
        }
    }

    private fun drawGuide(
        canvas: Canvas,
        content: RectF,
    ) {
        val inset = min(content.width(), content.height()) * 0.08f
        val left = content.left + inset
        val top = content.top + inset
        val right = content.right - inset
        val bottom = content.bottom - inset
        val corner = min(right - left, bottom - top) * 0.12f
        val guide =
            Path().apply {
                moveTo(left, top + corner)
                lineTo(left, top)
                lineTo(left + corner, top)
                moveTo(right - corner, top)
                lineTo(right, top)
                lineTo(right, top + corner)
                moveTo(right, bottom - corner)
                lineTo(right, bottom)
                lineTo(right - corner, bottom)
                moveTo(left + corner, bottom)
                lineTo(left, bottom)
                lineTo(left, bottom - corner)
                close()
            }
        canvas.drawRect(RectF(left, top, right, bottom), guideFillPaint)
        canvas.drawPath(guide, guidePaint)
    }

    private fun contentRect(
        viewW: Float,
        viewH: Float,
    ): RectF {
        val rotated = rotationDegrees == 90 || rotationDegrees == 270
        val uprightW = (if (rotated) frameHeight else frameWidth).toFloat().coerceAtLeast(1f)
        val uprightH = (if (rotated) frameWidth else frameHeight).toFloat().coerceAtLeast(1f)
        val scale = min(viewW / uprightW, viewH / uprightH)
        val contentW = uprightW * scale
        val contentH = uprightH * scale
        val left = (viewW - contentW) / 2f
        val top = (viewH - contentH) / 2f
        return RectF(left, top, left + contentW, top + contentH)
    }

    private fun rotate(
        x: Float,
        y: Float,
        degrees: Int,
    ): Pair<Float, Float> =
        when (degrees) {
            90 -> (1f - y) to x
            180 -> (1f - x) to (1f - y)
            270 -> y to (1f - x)
            else -> x to y
        }
}
