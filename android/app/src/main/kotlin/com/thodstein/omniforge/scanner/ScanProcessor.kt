package com.thodstein.omniforge.scanner

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Rect
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Фильтры улучшения сканов: оригинал, Magic Color, ч/б высокая контрастность. */
enum class ScanFilter(
    val wireName: String,
) {
    ORIGINAL("original"),
    MAGIC("magic"),
    BW("bw"),
    ;

    companion object {
        fun fromWire(value: String?): ScanFilter = entries.firstOrNull { it.wireName == value } ?: ORIGINAL
    }
}

/**
 * Геометрическая и цветовая обработка кадров сканера: перспективная коррекция
 * (Matrix.setPolyToPoly), выравнивание полей, разделение разворота книги и фильтры.
 */
object ScanProcessor {
    private const val MAX_PAGE_SIDE = 2200

    fun checkCancel(cancel: AtomicBoolean?) {
        if (cancel?.get() == true) throw InterruptedException("Операция отменена")
    }

    /**
     * Выпрямляет четырёхугольник [quadPixels] (8 координат: TL, TR, BR, BL в пикселях
     * исходного ориентированного [source]) в прямоугольник. Всегда возвращает новый
     * растр (или копию, если четырёхугольник не задан); [source] остаётся за вызывающим.
     */
    fun rectify(
        source: Bitmap,
        quadPixels: FloatArray?,
        cancel: AtomicBoolean?,
    ): Bitmap {
        if (quadPixels == null || quadPixels.size != 8) {
            val scale = min(1.0, MAX_PAGE_SIDE.toDouble() / max(source.width, source.height))
            val w = max(1, (source.width * scale).roundToInt())
            val h = max(1, (source.height * scale).roundToInt())
            return scaleBitmap(source, w, h, cancel)
        }
        val topWidth =
            hypot(
                quadPixels[2] - quadPixels[0],
                quadPixels[3] - quadPixels[1],
            )
        val bottomWidth =
            hypot(
                quadPixels[6] - quadPixels[4],
                quadPixels[7] - quadPixels[5],
            )
        val leftHeight =
            hypot(
                quadPixels[4] - quadPixels[0],
                quadPixels[5] - quadPixels[1],
            )
        val rightHeight =
            hypot(
                quadPixels[2] - quadPixels[6],
                quadPixels[3] - quadPixels[7],
            )
        var outW = max(topWidth, bottomWidth).roundToInt().coerceAtLeast(16)
        var outH = max(leftHeight, rightHeight).roundToInt().coerceAtLeast(16)
        val longest = max(outW, outH)
        if (longest > MAX_PAGE_SIDE) {
            val scale = MAX_PAGE_SIDE.toDouble() / longest
            outW = max(16, (outW * scale).roundToInt())
            outH = max(16, (outH * scale).roundToInt())
        }
        val out = Bitmap.createBitmap(outW, outH, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        canvas.drawColor(Color.WHITE)
        val dst =
            floatArrayOf(
                0f,
                0f,
                (outW - 1).toFloat(),
                0f,
                (outW - 1).toFloat(),
                (outH - 1).toFloat(),
                0f,
                (outH - 1).toFloat(),
            )
        // setPolyToPoly(src=quad, dst=rect) — рисуем source через матрицу quad->rect.
        val transform = Matrix()
        if (!transform.setPolyToPoly(quadPixels, 0, dst, 0, 4)) {
            out.recycle()
            throw IllegalArgumentException("Не удалось построить перспективное преобразование")
        }
        checkCancel(cancel)
        canvas.drawBitmap(
            source,
            transform,
            Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG),
        )
        return out
    }

    /**
     * Делит разворот книги на две страницы по центральной направляющей с выравниванием
     * полей каждой части. Возвращает две новых битмапа; [page] остаётся за вызывающим.
     */
    fun splitBookSpread(page: Bitmap): Pair<Bitmap, Bitmap> {
        val halfWidth = page.width / 2
        val left = Bitmap.createBitmap(page, 0, 0, halfWidth, page.height)
        val right = Bitmap.createBitmap(page, halfWidth, 0, page.width - halfWidth, page.height)
        return left to right
    }

    /**
     * Обрезка однотонных полей вокруг содержимого (выравнивание полей скана):
     * фон определяется по цвету углов, обрезается до 35% с каждой стороны.
     */
    fun trimBorders(
        bitmap: Bitmap,
        cancel: AtomicBoolean?,
    ): Bitmap {
        val w = bitmap.width
        val h = bitmap.height
        if (w < 32 || h < 32) return bitmap
        val corners = IntArray(4)
        corners[0] = bitmap.getPixel(1, 1)
        corners[1] = bitmap.getPixel(w - 2, 1)
        corners[2] = bitmap.getPixel(1, h - 2)
        corners[3] = bitmap.getPixel(w - 2, h - 2)
        val bgR = corners.sumOf { (it shr 16) and 0xFF } / 4
        val bgG = corners.sumOf { (it shr 8) and 0xFF } / 4
        val bgB = corners.sumOf { it and 0xFF } / 4

        fun isBackground(pixel: Int): Boolean {
            val r = (pixel shr 16) and 0xFF
            val g = (pixel shr 8) and 0xFF
            val b = pixel and 0xFF
            return abs(r - bgR) + abs(g - bgG) + abs(b - bgB) <= 64
        }

        val rowBuffer = IntArray(w)

        fun rowHasContent(y: Int): Boolean {
            bitmap.getPixels(rowBuffer, 0, w, 0, y, w, 1)
            var count = 0
            for (x in 0 until w step 2) {
                if (!isBackground(rowBuffer[x])) {
                    count++
                    if (count >= 2) return true
                }
            }
            return false
        }

        fun colHasContent(x: Int): Boolean {
            var count = 0
            for (y in 0 until h step 2) {
                if (!isBackground(bitmap.getPixel(x, y))) {
                    count++
                    if (count >= 2) return true
                }
            }
            return false
        }

        val maxTrimX = (w * 0.35f).roundToInt()
        val maxTrimY = (h * 0.35f).roundToInt()
        var top = 0
        while (top < maxTrimY) {
            checkCancel(cancel)
            if (rowHasContent(top)) break
            top++
        }
        if (top == maxTrimY) top = 0
        var bottom = h - 1
        while (bottom > h - 1 - maxTrimY) {
            checkCancel(cancel)
            if (rowHasContent(bottom)) break
            bottom--
        }
        if (bottom == h - 1 - maxTrimY) bottom = h - 1
        var left = 0
        while (left < maxTrimX) {
            checkCancel(cancel)
            if (colHasContent(left)) break
            left++
        }
        if (left == maxTrimX) left = 0
        var right = w - 1
        while (right > w - 1 - maxTrimX) {
            checkCancel(cancel)
            if (colHasContent(right)) break
            right--
        }
        if (right == w - 1 - maxTrimX) right = w - 1
        if (right - left < 16 || bottom - top < 16) return bitmap
        if (left == 0 && top == 0 && right == w - 1 && bottom == h - 1) return bitmap
        val pad = 6
        val cropLeft = (left - pad).coerceAtLeast(0)
        val cropTop = (top - pad).coerceAtLeast(0)
        val cropRight = (right + pad).coerceAtMost(w - 1)
        val cropBottom = (bottom + pad).coerceAtMost(h - 1)
        return Bitmap.createBitmap(
            bitmap,
            cropLeft,
            cropTop,
            cropRight - cropLeft + 1,
            cropBottom - cropTop + 1,
        )
    }

    /** Применяет фильтр; для ORIGINAL возвращает тот же битмап без копирования. */
    fun applyFilter(
        source: Bitmap,
        filter: ScanFilter,
        cancel: AtomicBoolean?,
    ): Bitmap =
        when (filter) {
            ScanFilter.ORIGINAL -> source
            ScanFilter.MAGIC -> magicColor(source, cancel)
            ScanFilter.BW -> blackWhite(source, cancel)
        }

    private fun magicColor(
        source: Bitmap,
        cancel: AtomicBoolean?,
    ): Bitmap {
        val w = source.width
        val h = source.height
        val histR = IntArray(256)
        val histG = IntArray(256)
        val histB = IntArray(256)
        val row = IntArray(w)
        for (y in 0 until h) {
            checkCancel(cancel)
            source.getPixels(row, 0, w, 0, y, w, 1)
            for (px in row) {
                histR[(px shr 16) and 0xFF]++
                histG[(px shr 8) and 0xFF]++
                histB[px and 0xFF]++
            }
        }
        val total = w * h
        val lutR = buildStretchLut(histR, total)
        val lutG = buildStretchLut(histG, total)
        val lutB = buildStretchLut(histB, total)
        val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val outRow = IntArray(w)
        for (y in 0 until h) {
            checkCancel(cancel)
            source.getPixels(row, 0, w, 0, y, w, 1)
            for (x in 0 until w) {
                val px = row[x]
                val a = (px ushr 24) and 0xFF
                val r = lutR[(px shr 16) and 0xFF]
                val g = lutG[(px shr 8) and 0xFF]
                val b = lutB[px and 0xFF]
                // Лёгкое повышение насыщенности для устранения серой желтизны.
                val gray = (77 * r + 150 * g + 29 * b) shr 8
                val r2 = (gray + (r - gray) * 118 / 100).coerceIn(0, 255)
                val g2 = (gray + (g - gray) * 118 / 100).coerceIn(0, 255)
                val b2 = (gray + (b - gray) * 118 / 100).coerceIn(0, 255)
                outRow[x] = (a shl 24) or (r2 shl 16) or (g2 shl 8) or b2
            }
            out.setPixels(outRow, 0, w, 0, y, w, 1)
        }
        return out
    }

    private fun buildStretchLut(
        histogram: IntArray,
        total: Int,
    ): IntArray {
        val lowClip = max(1, (total * 0.01).roundToInt())
        val highClip = max(1, (total * 0.01).roundToInt())
        var lo = 0
        var accumulated = 0
        while (lo < 255 && accumulated + histogram[lo] < lowClip) {
            accumulated += histogram[lo]
            lo++
        }
        var hi = 255
        accumulated = 0
        while (hi > 0 && accumulated + histogram[hi] < highClip) {
            accumulated += histogram[hi]
            hi--
        }
        if (hi - lo < 16) {
            lo = 0
            hi = 255
        }
        val span = (hi - lo).coerceAtLeast(1).toFloat()
        val lut = IntArray(256)
        for (v in 0..255) {
            val stretched = ((v - lo) * 255f / span).coerceIn(0f, 255f)
            // Контрастная S-образная кривая: тени глубже, светлее фон.
            val normalized = stretched / 255f
            val contrasted = ((normalized - 0.5f) * 1.12f + 0.5f).coerceIn(0f, 1f)
            lut[v] = (contrasted * 255f).roundToInt()
        }
        return lut
    }

    private fun blackWhite(
        source: Bitmap,
        cancel: AtomicBoolean?,
    ): Bitmap {
        val w = source.width
        val h = source.height
        val luma = ByteArray(w * h)
        val row = IntArray(w)
        for (y in 0 until h) {
            checkCancel(cancel)
            source.getPixels(row, 0, w, 0, y, w, 1)
            val base = y * w
            for (x in 0 until w) {
                val px = row[x]
                val r = (px shr 16) and 0xFF
                val g = (px shr 8) and 0xFF
                val b = px and 0xFF
                luma[base + x] = ((77 * r + 150 * g + 29 * b) shr 8).toByte()
            }
        }
        val radius = max(7, min(60, min(w, h) / 30))
        val window = radius * 2 + 1
        val horizontal = IntArray(w * h)
        for (y in 0 until h) {
            checkCancel(cancel)
            val base = y * w
            var rowSum = 0
            for (x in -radius..radius) {
                rowSum += luma[base + x.coerceIn(0, w - 1)].toInt() and 0xFF
            }
            for (x in 0 until w) {
                horizontal[base + x] = rowSum
                val outX = (x - radius).coerceIn(0, w - 1)
                val inX = (x + radius + 1).coerceIn(0, w - 1)
                rowSum += (luma[base + inX].toInt() and 0xFF) - (luma[base + outX].toInt() and 0xFF)
            }
        }
        val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val colSums = IntArray(w)
        for (dy in -radius..radius) {
            val sourceRow = dy.coerceIn(0, h - 1) * w
            for (x in 0 until w) colSums[x] += horizontal[sourceRow + x]
        }
        val outRow = IntArray(w)
        val area = (window * window).toFloat()
        for (y in 0 until h) {
            checkCancel(cancel)
            val base = y * w
            for (x in 0 until w) {
                val mean = colSums[x] / area
                val value = luma[base + x].toInt() and 0xFF
                outRow[x] =
                    if (value < mean - 26f) {
                        Color.BLACK
                    } else {
                        Color.WHITE
                    }
            }
            out.setPixels(outRow, 0, w, 0, y, w, 1)
            val removeRow = (y - radius).coerceIn(0, h - 1)
            val addRow = (y + radius + 1).coerceIn(0, h - 1)
            val removeOffset = removeRow * w
            val addOffset = addRow * w
            for (x in 0 until w) {
                colSums[x] += horizontal[addOffset + x] - horizontal[removeOffset + x]
            }
        }
        return out
    }

    fun scaleBitmap(
        source: Bitmap,
        width: Int,
        height: Int,
        cancel: AtomicBoolean?,
    ): Bitmap {
        checkCancel(cancel)
        val out = Bitmap.createBitmap(max(1, width), max(1, height), Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        canvas.drawColor(Color.WHITE)
        canvas.drawBitmap(
            source,
            null,
            Rect(0, 0, out.width, out.height),
            Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG),
        )
        return out
    }

    fun rotatePointClockwise(
        x: Float,
        y: Float,
        degrees: Int,
    ): Pair<Float, Float> =
        when (((degrees % 360) + 360) % 360) {
            90 -> (1f - y) to x
            180 -> (1f - x) to (1f - y)
            270 -> y to (1f - x)
            else -> x to y
        }

    /** Преобразует нормализованный четырёхугольник из кадра датчика в экранные пиксели битмапа. */
    fun quadToBitmapPixels(
        quad: DocumentQuad,
        rotationDegrees: Int,
        width: Int,
        height: Int,
    ): FloatArray {
        val pts = quad.points()
        val result = FloatArray(8)
        for (i in pts.indices) {
            val (ux, uy) = rotatePointClockwise(pts[i].x, pts[i].y, rotationDegrees)
            result[i * 2] = ux * (width - 1)
            result[i * 2 + 1] = uy * (height - 1)
        }
        return result
    }
}
