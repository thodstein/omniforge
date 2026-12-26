package com.thodstein.omniforge.pdf

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Прямоугольник в координатах PDF (начало — левый нижний угол, единицы — пункты). */
data class PdfBox(
    val left: Double,
    val bottom: Double,
    val right: Double,
    val top: Double,
) {
    val width: Double get() = right - left
    val height: Double get() = top - bottom
    val isValid: Boolean get() = width > 0.0 && height > 0.0

    fun normalized(): PdfBox =
        PdfBox(
            left = min(left, right),
            bottom = min(bottom, top),
            right = max(left, right),
            top = max(bottom, top),
        )
}

/** Точка в координатах PDF. */
data class PdfPoint(
    val x: Double,
    val y: Double,
)

/** Точка в координатах отображаемой страницы (начало — левый верхний угол, y направлена вниз). */
data class DisplayPoint(
    val x: Double,
    val y: Double,
)

/** Прямоугольник в координатах отображаемой страницы (top <= bottom). */
data class DisplayRect(
    val left: Double,
    val top: Double,
    val right: Double,
    val bottom: Double,
) {
    val width: Double get() = right - left
    val height: Double get() = bottom - top
}

/** Нормализованный прямоугольник 0..1 в координатах отображаемой страницы. */
data class NormalizedRect(
    val left: Double,
    val top: Double,
    val right: Double,
    val bottom: Double,
) {
    val width: Double get() = right - left
    val height: Double get() = bottom - top
}

/** Размеры страницы или растра в пунктах/пикселях. */
data class PageSize(
    val width: Double,
    val height: Double,
)

/** Матрица аффинного преобразования содержимого страницы (a b c d e f). */
data class PdfTransform(
    val a: Double,
    val b: Double,
    val c: Double,
    val d: Double,
    val e: Double,
    val f: Double,
) {
    val values: List<Double> get() = listOf(a, b, c, d, e, f)
}

/** Подбор масштаба и смещения оверлея/подложки на странице (пункты). */
data class OverlayFit(
    val scale: Double,
    val translateX: Double,
    val translateY: Double,
)

/** Отрезок в координатах PDF (для фоновых линий пустых страниц). */
data class PdfSegment(
    val x0: Double,
    val y0: Double,
    val x1: Double,
    val y1: Double,
)

/**
 * Чистая геометрия PDF: перевод координат между PDF user space и отображаемой
 * страницей (CropBox, поворот 0/90/180/270), обрезка, нормализация, автообрезка.
 *
 * Математика совпадает с Windows-движком (`windows_pdf_engine.dart`):
 * поворот считается по часовой стрелке, как задаёт атрибут `/Rotate`.
 */
object PdfGeometryMath {
    const val DEFAULT_A4_WIDTH = 595.28
    const val DEFAULT_A4_HEIGHT = 841.89
    const val MAX_RENDER_DIMENSION = 8000

    fun normalizeRotation(degrees: Int): Int = ((degrees % 360) + 360) % 360

    fun validateRotation(degrees: Int): Int {
        val normalized = normalizeRotation(degrees)
        require(normalized % 90 == 0) { "Поворот страницы должен быть кратен 90°" }
        return normalized
    }

    fun clamp01(value: Double): Double = if (!value.isFinite()) 0.0 else value.coerceIn(0.0, 1.0)

    /** Эффективный прямоугольник страницы: пересечение CropBox и MediaBox. */
    fun effectiveBox(
        mediaBox: PdfBox,
        cropBox: PdfBox?,
    ): PdfBox {
        val media = mediaBox.normalized()
        require(media.isValid) { "Некорректные границы MediaBox страницы PDF" }
        if (cropBox == null) return media
        val crop = cropBox.normalized()
        val left = max(min(crop.left, crop.right), min(media.left, media.right))
        val bottom = max(min(crop.bottom, crop.top), min(media.bottom, media.top))
        val right = min(max(crop.left, crop.right), max(media.left, media.right))
        val top = min(max(crop.bottom, crop.top), max(media.bottom, media.top))
        val clipped = PdfBox(left, bottom, right, top)
        return if (clipped.isValid) clipped else media
    }

    /** Отображаемые размеры страницы (с учётом поворота 90/270). */
    fun displaySize(
        box: PdfBox,
        rotation: Int,
    ): PageSize {
        val normalized = box.normalized()
        val rot = normalizeRotation(rotation)
        val swap = rot == 90 || rot == 270
        return if (swap) {
            PageSize(normalized.height, normalized.width)
        } else {
            PageSize(normalized.width, normalized.height)
        }
    }

    /** Точка PDF → точка отображаемой страницы (сверху слева, y вниз). */
    fun pdfPointToDisplay(
        point: PdfPoint,
        box: PdfBox,
        rotation: Int,
    ): DisplayPoint {
        val normalized = box.normalized()
        val rot = normalizeRotation(rotation)
        val width = normalized.width
        val height = normalized.height
        if (width <= 0.0 || height <= 0.0) return DisplayPoint(0.0, 0.0)
        val u = (point.x - normalized.left) / width
        val v = (point.y - normalized.bottom) / height
        val dx: Double
        val dy: Double
        when (rot) {
            0 -> {
                dx = u
                dy = 1.0 - v
            }
            90 -> {
                dx = v
                dy = u
            }
            180 -> {
                dx = 1.0 - u
                dy = v
            }
            270 -> {
                dx = 1.0 - v
                dy = 1.0 - u
            }
            else -> throw IllegalArgumentException("Неподдерживаемый угол поворота страницы: $rotation")
        }
        val size = displaySize(normalized, rot)
        return DisplayPoint(dx * size.width, dy * size.height)
    }

    /** Точка отображаемой страницы → точка PDF (обратное к [pdfPointToDisplay]). */
    fun displayPointToPdf(
        point: DisplayPoint,
        box: PdfBox,
        rotation: Int,
    ): PdfPoint {
        val normalized = box.normalized()
        val rot = normalizeRotation(rotation)
        val size = displaySize(normalized, rot)
        if (size.width <= 0.0 || size.height <= 0.0) {
            return PdfPoint(normalized.left, normalized.bottom)
        }
        val dx = point.x / size.width
        val dy = point.y / size.height
        val u: Double
        val v: Double
        when (rot) {
            0 -> {
                u = dx
                v = 1.0 - dy
            }
            90 -> {
                u = dy
                v = dx
            }
            180 -> {
                u = 1.0 - dx
                v = dy
            }
            270 -> {
                u = 1.0 - dy
                v = 1.0 - dx
            }
            else -> throw IllegalArgumentException("Неподдерживаемый угол поворота страницы: $rotation")
        }
        return PdfPoint(
            normalized.left + u * normalized.width,
            normalized.bottom + v * normalized.height,
        )
    }

    /** Прямоугольник PDF (left, bottom, right, top) → прямоугольник отображаемой страницы. */
    fun pdfRectToDisplayRect(
        left: Double,
        bottom: Double,
        right: Double,
        top: Double,
        box: PdfBox,
        rotation: Int,
    ): DisplayRect {
        val l = min(left, right)
        val r = max(left, right)
        val b = min(bottom, top)
        val t = max(bottom, top)
        val corners =
            listOf(
                pdfPointToDisplay(PdfPoint(l, b), box, rotation),
                pdfPointToDisplay(PdfPoint(l, t), box, rotation),
                pdfPointToDisplay(PdfPoint(r, b), box, rotation),
                pdfPointToDisplay(PdfPoint(r, t), box, rotation),
            )
        val minX = corners.minOf { it.x }
        val maxX = corners.maxOf { it.x }
        val minY = corners.minOf { it.y }
        val maxY = corners.maxOf { it.y }
        return DisplayRect(minX, minY, maxX, maxY)
    }

    /**
     * Нормализованный прямоугольник отображаемой страницы → прямоугольник PDF
     * (в координатах эффективного бокса, с отсечением по его границам).
     */
    fun displayNormalizedRectToPdfBox(
        rect: NormalizedRect,
        box: PdfBox,
        rotation: Int,
    ): PdfBox {
        val normalized = box.normalized()
        require(normalized.isValid) { "Некорректные границы страницы PDF" }
        val rot = normalizeRotation(rotation)
        val left = min(rect.left, rect.right)
        val right = max(rect.left, rect.right)
        val top = min(rect.top, rect.bottom)
        val bottom = max(rect.top, rect.bottom)
        var minX = Double.MAX_VALUE
        var minY = Double.MAX_VALUE
        var maxX = -Double.MAX_VALUE
        var maxY = -Double.MAX_VALUE
        for (dx in listOf(left, right)) {
            for (dy in listOf(top, bottom)) {
                val u: Double
                val v: Double
                when (rot) {
                    0 -> {
                        u = dx
                        v = 1.0 - dy
                    }
                    90 -> {
                        u = dy
                        v = dx
                    }
                    180 -> {
                        u = 1.0 - dx
                        v = dy
                    }
                    270 -> {
                        u = 1.0 - dy
                        v = 1.0 - dx
                    }
                    else -> throw IllegalArgumentException("Неподдерживаемый угол поворота страницы: $rotation")
                }
                val x = normalized.left + u * normalized.width
                val y = normalized.bottom + v * normalized.height
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        return PdfBox(
            left = minX.coerceIn(normalized.left, normalized.right),
            bottom = minY.coerceIn(normalized.bottom, normalized.top),
            right = maxX.coerceIn(normalized.left, normalized.right),
            top = maxY.coerceIn(normalized.bottom, normalized.top),
        )
    }

    /** Поворот нормализованного прямоугольника по часовой стрелке на 90/180/270°. */
    fun rotateNormalizedRect(
        rect: NormalizedRect,
        clockwiseDegrees: Int,
    ): NormalizedRect {
        val rot = validateRotation(clockwiseDegrees)
        if (rot == 0) return rect
        val xs = mutableListOf<Double>()
        val ys = mutableListOf<Double>()
        for (x in listOf(rect.left, rect.right)) {
            for (y in listOf(rect.top, rect.bottom)) {
                when (rot) {
                    90 -> {
                        xs.add(1.0 - y)
                        ys.add(x)
                    }
                    180 -> {
                        xs.add(1.0 - x)
                        ys.add(1.0 - y)
                    }
                    270 -> {
                        xs.add(y)
                        ys.add(1.0 - x)
                    }
                }
            }
        }
        return NormalizedRect(
            left = clamp01(xs.min()),
            top = clamp01(ys.min()),
            right = clamp01(xs.max()),
            bottom = clamp01(ys.max()),
        )
    }

    /** Пересечение двух прямоугольников PDF; пустое пересечение — ошибка аргументов. */
    fun intersectBoxes(
        first: PdfBox,
        second: PdfBox,
    ): PdfBox {
        val a = first.normalized()
        val b = second.normalized()
        val left = max(a.left, b.left)
        val bottom = max(a.bottom, b.bottom)
        val right = min(a.right, b.right)
        val top = min(a.top, b.top)
        require(right > left && top > bottom) {
            "Область обрезки/редакции выходит за пределы страницы"
        }
        return PdfBox(left, bottom, right, top)
    }

    /** Пересечение нормализованных прямоугольников; пустое пересечение — ошибка аргументов. */
    fun intersectNormalized(
        first: NormalizedRect,
        second: NormalizedRect,
    ): NormalizedRect {
        val left = max(first.left, second.left)
        val top = max(first.top, second.top)
        val right = min(first.right, second.right)
        val bottom = min(first.bottom, second.bottom)
        require(right > left && bottom > top) {
            "Область обрезки/редакции выходит за пределы страницы"
        }
        return NormalizedRect(left, top, right, bottom)
    }

    /** Поля обрезки в пунктах (от краёв отображаемой страницы) → нормализованный прямоугольник. */
    fun marginsToNormalized(
        left: Double,
        top: Double,
        right: Double,
        bottom: Double,
        pageWidth: Double,
        pageHeight: Double,
    ): NormalizedRect {
        require(left >= 0.0 && top >= 0.0 && right >= 0.0 && bottom >= 0.0) {
            "Поля обрезки не могут быть отрицательными"
        }
        require(pageWidth > 0.0 && pageHeight > 0.0) { "Некорректный размер страницы PDF" }
        return NormalizedRect(
            left = clamp01(left / pageWidth),
            top = clamp01(top / pageHeight),
            right = clamp01(1.0 - right / pageWidth),
            bottom = clamp01(1.0 - bottom / pageHeight),
        )
    }

    /**
     * Матрица вписывания содержимого эффективного бокса [box] (с учётом поворота
     * [rotation]) в целевой формат [targetWidth] × [targetHeight] с центрированием.
     * Повторяет `wrapPage` Windows-движка.
     */
    fun wrapTransform(
        box: PdfBox,
        rotation: Int,
        targetWidth: Double,
        targetHeight: Double,
    ): PdfTransform {
        val normalized = box.normalized()
        require(normalized.isValid) { "Некорректный размер области страницы PDF" }
        require(targetWidth > 0.0 && targetHeight > 0.0) { "Некорректный целевой формат нормализации" }
        val rot = normalizeRotation(rotation)
        val x0 = normalized.left
        val y0 = normalized.bottom
        val x1 = normalized.right
        val y1 = normalized.top
        val width = normalized.width
        val height = normalized.height
        val swap = rot == 90 || rot == 270
        val displayWidth = if (swap) height else width
        val displayHeight = if (swap) width else height
        val scale = min(targetWidth / displayWidth, targetHeight / displayHeight)
        val tx = (targetWidth - displayWidth * scale) / 2.0
        val ty = (targetHeight - displayHeight * scale) / 2.0
        return when (rot) {
            0 ->
                PdfTransform(
                    a = scale,
                    b = 0.0,
                    c = 0.0,
                    d = scale,
                    e = tx - scale * x0,
                    f = targetHeight - ty - scale * y1,
                )
            90 ->
                PdfTransform(
                    a = 0.0,
                    b = -scale,
                    c = scale,
                    d = 0.0,
                    e = tx - scale * y0,
                    f = targetHeight - ty + scale * x0,
                )
            180 ->
                PdfTransform(
                    a = -scale,
                    b = 0.0,
                    c = 0.0,
                    d = -scale,
                    e = tx + scale * x1,
                    f = targetHeight - ty + scale * y0,
                )
            270 ->
                PdfTransform(
                    a = 0.0,
                    b = scale,
                    c = -scale,
                    d = 0.0,
                    e = tx + scale * y1,
                    f = targetHeight - ty - scale * x1,
                )
            else -> throw IllegalArgumentException("Неподдерживаемый угол поворота страницы: $rotation")
        }
    }

    /** Масштаб и центрирование оверлея на странице (вписать с сохранением пропорций). */
    fun overlayFit(
        baseWidth: Double,
        baseHeight: Double,
        overlayWidth: Double,
        overlayHeight: Double,
    ): OverlayFit {
        if (baseWidth <= 0.0 || baseHeight <= 0.0 || overlayWidth <= 0.0 || overlayHeight <= 0.0) {
            return OverlayFit(1.0, 0.0, 0.0)
        }
        val scale = min(baseWidth / overlayWidth, baseHeight / overlayHeight)
        val tx = (baseWidth - overlayWidth * scale) / 2.0
        val ty = (baseHeight - overlayHeight * scale) / 2.0
        return OverlayFit(scale, tx, ty)
    }

    /** Размер растра для рендера страницы в [dpi] с ограничением длинной стороны. */
    fun scaledRenderSize(
        widthPt: Double,
        heightPt: Double,
        dpi: Int,
        maxDimension: Int = MAX_RENDER_DIMENSION,
    ): PageSize {
        require(widthPt > 0.0 && heightPt > 0.0) { "Некорректные размеры страницы PDF" }
        require(dpi > 0) { "DPI рендера должен быть положительным" }
        val scale = renderScale(widthPt, heightPt, dpi, maxDimension)
        val width = max(1, (widthPt * scale).roundToInt())
        val height = max(1, (heightPt * scale).roundToInt())
        return PageSize(width.toDouble(), height.toDouble())
    }

    /** Масштаб рендера (1.0 = 72 DPI) с ограничением длинной стороны [maxDimension] пикселей. */
    fun renderScale(
        widthPt: Double,
        heightPt: Double,
        dpi: Int,
        maxDimension: Int = MAX_RENDER_DIMENSION,
    ): Double {
        require(widthPt > 0.0 && heightPt > 0.0) { "Некорректные размеры страницы PDF" }
        require(dpi > 0) { "DPI рендера должен быть положительным" }
        val baseScale = dpi / 72.0
        val longest = max(widthPt, heightPt) * baseScale
        return if (longest > maxDimension) baseScale * (maxDimension / longest) else baseScale
    }

    /**
     * Автообрезка белых полей по ARGB-пикселям рендера 72 DPI: ограничивающий
     * прямоугольник пикселей, отличных от среднего цвета углов, с отступом
     * [paddingPx] пикселей. Возвращает доли 0..1 отображаемой страницы.
     */
    fun autoTrimBoundingBox(
        pixels: IntArray,
        width: Int,
        height: Int,
        paddingPx: Double = 6.0,
        threshold: Int = 42,
    ): NormalizedRect {
        val full = NormalizedRect(0.0, 0.0, 1.0, 1.0)
        if (width < 4 || height < 4) return full
        require(pixels.size >= width * height) {
            "Недостаточно пикселей для автообрезки: ${pixels.size} < ${width * height}"
        }
        val topLeft = pixels[0]
        val topRight = pixels[width - 1]
        val bottomLeft = pixels[(height - 1) * width]
        val bottomRight = pixels[(height - 1) * width + width - 1]
        val corners = listOf(topLeft, topRight, bottomLeft, bottomRight)
        val bgR = corners.sumOf { ((it shr 16) and 0xFF).toDouble() } / 4.0
        val bgG = corners.sumOf { ((it shr 8) and 0xFF).toDouble() } / 4.0
        val bgB = corners.sumOf { (it and 0xFF).toDouble() } / 4.0
        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        for (y in 0 until height) {
            val rowOffset = y * width
            for (x in 0 until width) {
                val pixel = pixels[rowOffset + x]
                val r = ((pixel shr 16) and 0xFF).toDouble()
                val g = ((pixel shr 8) and 0xFF).toDouble()
                val b = (pixel and 0xFF).toDouble()
                val diff = abs(r - bgR) + abs(g - bgG) + abs(b - bgB)
                if (diff > threshold) {
                    if (x < minX) minX = x
                    if (x > maxX) maxX = x
                    if (y < minY) minY = y
                    if (y > maxY) maxY = y
                }
            }
        }
        if (maxX < minX || maxY < minY) return full
        val x0 = max(0.0, minX - paddingPx) / width
        val y0 = max(0.0, minY - paddingPx) / height
        val x1 = min(width.toDouble(), maxX + 1 + paddingPx) / width
        val y1 = min(height.toDouble(), maxY + 1 + paddingPx) / height
        if (x1 - x0 < 0.02 || y1 - y0 < 0.02) return full
        return NormalizedRect(x0, y0, x1, y1)
    }

    /**
     * Отрезок в координатах отображаемой страницы → отрезок в координатах PDF
     * (используется для фоновых линий пустых страниц с учётом поворота).
     */
    fun displayLineToPdf(
        x0: Double,
        y0: Double,
        x1: Double,
        y1: Double,
        box: PdfBox,
        rotation: Int,
    ): PdfSegment {
        val start = displayPointToPdf(DisplayPoint(x0, y0), box, rotation)
        val end = displayPointToPdf(DisplayPoint(x1, y1), box, rotation)
        return PdfSegment(start.x, start.y, end.x, end.y)
    }
}
