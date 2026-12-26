package com.thodstein.omniforge.ocr

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/** Точка в пикселях изображения (0-based, начало координат — левый верхний угол). */
data class OcrPoint(
    val x: Double,
    val y: Double,
)

/** Четырёхугольник строки: [tl, tr, br, bl] (по часовой стрелке, начиная с левого верхнего угла). */
data class OcrQuad(
    val points: List<OcrPoint>,
) {
    init {
        require(points.size == 4) { "Четырёхугольник должен содержать ровно 4 точки" }
    }

    val minX: Double get() = points.minOf { it.x }
    val maxX: Double get() = points.maxOf { it.x }
    val minY: Double get() = points.minOf { it.y }
    val maxY: Double get() = points.maxOf { it.y }
    val width: Double get() = maxX - minX
    val height: Double get() = maxY - minY
    val centerX: Double get() = (minX + maxX) / 2.0
    val centerY: Double get() = (minY + maxY) / 2.0
    val area: Double get() = polygonArea(points)
}

/** Связная компонента бинарной маски текста (8-связность). */
data class MaskComponent(
    val minX: Int,
    val minY: Int,
    val maxX: Int,
    val maxY: Int,
    val area: Int,
    val probabilitySum: Double,
    /**
     * Крайние слева/справа пиксели каждой строки компоненты. Их выпуклая оболочка совпадает
     * с оболочкой всех пикселей компоненты, но точек на порядок меньше.
     */
    val extremePoints: List<OcrPoint>,
) {
    val score: Double get() = if (area > 0) probabilitySum / area else 0.0
}

/** Найденный детектором бокс строки (координаты карты вероятностей) и его детекторный score. */
data class DetBox(
    val quad: OcrQuad,
    val score: Double,
)

/**
 * Минимальный повёрнутый прямоугольник.
 * [axisX], [axisY] — единичный вектор оси ширины; высота откладывается по нормали (-axisY, axisX).
 */
data class MinAreaRect(
    val centerX: Double,
    val centerY: Double,
    val axisX: Double,
    val axisY: Double,
    val width: Double,
    val height: Double,
) {
    val area: Double get() = width * height
    val perimeter: Double get() = 2.0 * (width + height)
    val minSide: Double get() = min(width, height)
    val maxSide: Double get() = max(width, height)

    /** Четыре угла без канонической сортировки (против часовой/по часовой в зависимости от оси). */
    fun rawCorners(): List<OcrPoint> {
        val vx = -axisY
        val vy = axisX
        val hw = width / 2.0
        val hh = height / 2.0
        return listOf(
            OcrPoint(centerX - axisX * hw - vx * hh, centerY - axisY * hw - vy * hh),
            OcrPoint(centerX + axisX * hw - vx * hh, centerY + axisY * hw - vy * hh),
            OcrPoint(centerX + axisX * hw + vx * hh, centerY + axisY * hw + vy * hh),
            OcrPoint(centerX - axisX * hw + vx * hh, centerY - axisY * hw + vy * hh),
        )
    }
}

/** Площадь многоугольника по формуле шнурования (абсолютное значение). */
internal fun polygonArea(points: List<OcrPoint>): Double {
    if (points.size < 3) return 0.0
    var sum = 0.0
    var previous = points.last()
    for (point in points) {
        sum += previous.x * point.y - point.x * previous.y
        previous = point
    }
    return abs(sum) / 2.0
}

/**
 * Чистая геометрия OCR (без OpenCV и Android Graphics): связные компоненты,
 * выпуклая оболочка, минимальный повёрнутый прямоугольник, unclip (расширение бокса
 * как в DBNet/PaddleOCR), сортировка углов и боксов в порядке чтения.
 */
object OcrGeometry {
    /**
     * Ищет 8-связные компоненты единиц в [mask] (маска изменяется: посещённые пиксели
     * сбрасываются в false, чтобы не выделять отдельный массив посещений).
     * [probabilities] — карта вероятностей детектора (для score компоненты).
     */
    fun connectedComponents(
        mask: BooleanArray,
        width: Int,
        height: Int,
        probabilities: FloatArray? = null,
        minArea: Int = 1,
    ): List<MaskComponent> {
        require(width > 0 && height > 0) { "Размеры маски должны быть положительными" }
        val total = width * height
        require(mask.size >= total) { "Размер маски меньше width*height" }
        if (probabilities != null) {
            require(probabilities.size >= total) { "Размер карты вероятностей меньше width*height" }
        }
        val queue = IntArray(total)
        val rowMin = IntArray(height) { Int.MAX_VALUE }
        val rowMax = IntArray(height) { Int.MIN_VALUE }
        val components = ArrayList<MaskComponent>()
        for (start in 0 until total) {
            if (!mask[start]) continue
            var head = 0
            var tail = 0
            queue[tail++] = start
            mask[start] = false
            var minX = width
            var maxX = -1
            var minY = height
            var maxY = -1
            var area = 0
            var probabilitySum = 0.0
            val touchedRows = ArrayList<Int>()
            while (head < tail) {
                val index = queue[head++]
                val x = index % width
                val y = index / width
                area++
                if (probabilities != null) probabilitySum += probabilities[index].toDouble()
                if (x < minX) minX = x
                if (x > maxX) maxX = x
                if (y < minY) minY = y
                if (y > maxY) maxY = y
                if (rowMin[y] == Int.MAX_VALUE) {
                    rowMin[y] = x
                    rowMax[y] = x
                    touchedRows.add(y)
                } else {
                    if (x < rowMin[y]) rowMin[y] = x
                    if (x > rowMax[y]) rowMax[y] = x
                }
                val yStart = max(0, y - 1)
                val yEnd = min(height - 1, y + 1)
                val xStart = max(0, x - 1)
                val xEnd = min(width - 1, x + 1)
                for (ny in yStart..yEnd) {
                    val base = ny * width
                    for (nx in xStart..xEnd) {
                        val neighbour = base + nx
                        if (mask[neighbour]) {
                            mask[neighbour] = false
                            queue[tail++] = neighbour
                        }
                    }
                }
            }
            if (area >= minArea) {
                touchedRows.sort()
                val extremes = ArrayList<OcrPoint>(touchedRows.size * 2)
                for (y in touchedRows) {
                    val left = rowMin[y]
                    val right = rowMax[y]
                    extremes.add(OcrPoint(left.toDouble(), y.toDouble()))
                    if (right != left) extremes.add(OcrPoint(right.toDouble(), y.toDouble()))
                    rowMin[y] = Int.MAX_VALUE
                    rowMax[y] = Int.MIN_VALUE
                }
                components.add(
                    MaskComponent(
                        minX = minX,
                        minY = minY,
                        maxX = maxX,
                        maxY = maxY,
                        area = area,
                        probabilitySum = probabilitySum,
                        extremePoints = extremes,
                    ),
                )
            } else {
                for (y in touchedRows) {
                    rowMin[y] = Int.MAX_VALUE
                    rowMax[y] = Int.MIN_VALUE
                }
            }
        }
        return components
    }

    /** Выпуклая оболочка (монотонная цепь Эндрю), без коллинеарных промежуточных точек. */
    fun convexHull(points: List<OcrPoint>): List<OcrPoint> {
        if (points.size <= 1) return points.toList()
        val sorted = points.sortedWith(compareBy<OcrPoint> { it.x }.thenBy { it.y })
        val unique = ArrayList<OcrPoint>(sorted.size)
        for (point in sorted) {
            val last = unique.lastOrNull()
            if (last == null || abs(last.x - point.x) > 1e-9 || abs(last.y - point.y) > 1e-9) {
                unique.add(point)
            }
        }
        if (unique.size <= 2) return unique
        val lower = ArrayList<OcrPoint>(unique.size)
        for (point in unique) {
            while (lower.size >= 2 && cross(lower[lower.size - 2], lower[lower.size - 1], point) <= 0.0) {
                lower.removeAt(lower.size - 1)
            }
            lower.add(point)
        }
        val upper = ArrayList<OcrPoint>(unique.size)
        for (i in unique.indices.reversed()) {
            val point = unique[i]
            while (upper.size >= 2 && cross(upper[upper.size - 2], upper[upper.size - 1], point) <= 0.0) {
                upper.removeAt(upper.size - 1)
            }
            upper.add(point)
        }
        lower.removeAt(lower.size - 1)
        upper.removeAt(upper.size - 1)
        lower.addAll(upper)
        return lower
    }

    /** Минимальный по площади повёрнутый прямоугольник вокруг точек (null для пустого списка). */
    fun minAreaRect(points: List<OcrPoint>): MinAreaRect? {
        val hull = convexHull(points)
        if (hull.isEmpty()) return null
        if (hull.size == 1) {
            return MinAreaRect(hull[0].x, hull[0].y, 1.0, 0.0, 0.0, 0.0)
        }
        var best: MinAreaRect? = null
        for (i in hull.indices) {
            val a = hull[i]
            val b = hull[(i + 1) % hull.size]
            val dx = b.x - a.x
            val dy = b.y - a.y
            val length = sqrt(dx * dx + dy * dy)
            if (length < 1e-12) continue
            val ux = dx / length
            val uy = dy / length
            val vx = -uy
            val vy = ux
            var minU = Double.POSITIVE_INFINITY
            var maxU = Double.NEGATIVE_INFINITY
            var minV = Double.POSITIVE_INFINITY
            var maxV = Double.NEGATIVE_INFINITY
            for (point in hull) {
                val rx = point.x - a.x
                val ry = point.y - a.y
                val u = rx * ux + ry * uy
                val v = rx * vx + ry * vy
                if (u < minU) minU = u
                if (u > maxU) maxU = u
                if (v < minV) minV = v
                if (v > maxV) maxV = v
            }
            val rectWidth = maxU - minU
            val rectHeight = maxV - minV
            val centerU = (minU + maxU) / 2.0
            val centerV = (minV + maxV) / 2.0
            val rect =
                MinAreaRect(
                    centerX = a.x + ux * centerU + vx * centerV,
                    centerY = a.y + uy * centerU + vy * centerV,
                    axisX = ux,
                    axisY = uy,
                    width = rectWidth,
                    height = rectHeight,
                )
            val currentBest = best
            if (currentBest == null || rect.area < currentBest.area - 1e-9) {
                best = rect
            }
        }
        return best
    }

    /**
     * Расширение прямоугольника как в PaddleOCR DBPostProcess.unclip:
     * distance = area * unclipRatio / perimeter, затем увеличение каждой стороны на distance
     * (итоговая ширина/высота + 2 * distance).
     */
    fun unclipRect(
        rect: MinAreaRect,
        unclipRatio: Double,
    ): MinAreaRect {
        val perimeter = rect.perimeter
        if (perimeter <= 0.0 || !unclipRatio.isFinite() || unclipRatio <= 0.0) return rect
        val distance = rect.area * unclipRatio / perimeter
        return rect.copy(
            width = rect.width + 2.0 * distance,
            height = rect.height + 2.0 * distance,
        )
    }

    /** Канонический порядок углов [tl, tr, br, bl] (как в PaddleOCR order_points_clockwise). */
    fun orderCorners(points: List<OcrPoint>): List<OcrPoint> {
        require(points.size == 4) { "Для сортировки нужно ровно 4 точки" }
        val tl = points.minByOrNull { it.x + it.y } ?: points[0]
        val br = points.maxByOrNull { it.x + it.y } ?: points[2]
        val tr = points.maxByOrNull { it.x - it.y } ?: points[1]
        val bl = points.minByOrNull { it.x - it.y } ?: points[3]
        return listOf(tl, tr, br, bl)
    }

    /** Преобразование прямоугольника в упорядоченный четырёхугольник. */
    fun rectToOrderedQuad(rect: MinAreaRect): OcrQuad = OcrQuad(orderCorners(rect.rawCorners()))

    /**
     * Постобработка карты вероятностей DBNet (pure Kotlin):
     * бинаризация prob > boxThresh → связные компоненты → фильтр площади/score →
     * выпуклая оболочка → минимальный повёрнутый прямоугольник → фильтр сторон →
     * unclip → упорядоченный четырёхугольник.
     */
    fun extractDetections(
        probabilities: FloatArray,
        width: Int,
        height: Int,
        boxThresh: Double = OcrPreprocessMath.DEFAULT_BOX_THRESH,
        boxScoreThresh: Double = OcrPreprocessMath.DEFAULT_BOX_SCORE_THRESH,
        unclipRatio: Double = OcrPreprocessMath.DEFAULT_UNCLIP_RATIO,
        minArea: Int = OcrPreprocessMath.MIN_COMPONENT_AREA,
        minSide: Double = OcrPreprocessMath.MIN_RECT_SIDE,
        maxAreaFraction: Double = 0.90,
        maxCandidates: Int = OcrPreprocessMath.MAX_DETECTIONS,
    ): List<DetBox> {
        require(width > 0 && height > 0) { "Размеры карты вероятностей должны быть положительными" }
        val total = width * height
        require(probabilities.size >= total) { "Карта вероятностей меньше width*height" }
        val mask = BooleanArray(total)
        for (i in 0 until total) {
            mask[i] = probabilities[i].toDouble() > boxThresh
        }
        val components = connectedComponents(mask, width, height, probabilities, minArea)
        val mapArea = width.toDouble() * height.toDouble()
        val result = ArrayList<DetBox>()
        for (component in components) {
            if (result.size >= maxCandidates) break
            if (component.score < boxScoreThresh) continue
            val rect = minAreaRect(component.extremePoints) ?: continue
            if (rect.minSide < minSide) continue
            if (rect.area > mapArea * maxAreaFraction) continue
            val expanded = unclipRect(rect, unclipRatio)
            result.add(DetBox(quad = rectToOrderedQuad(expanded), score = component.score))
        }
        return result
    }

    /**
     * Масштабирует углы четырёхугольника и (опционально) ограничивает координаты
     * прямоугольником [0, clampWidth] × [0, clampHeight].
     */
    fun transformQuad(
        quad: OcrQuad,
        scaleX: Double,
        scaleY: Double,
        offsetX: Double = 0.0,
        offsetY: Double = 0.0,
        clampWidth: Double? = null,
        clampHeight: Double? = null,
    ): OcrQuad =
        OcrQuad(
            quad.points.map { point ->
                var x = point.x * scaleX + offsetX
                var y = point.y * scaleY + offsetY
                if (clampWidth != null) x = x.coerceIn(0.0, clampWidth)
                if (clampHeight != null) y = y.coerceIn(0.0, clampHeight)
                OcrPoint(x, y)
            },
        )

    /** Евклидово расстояние между точками. */
    fun distance(
        a: OcrPoint,
        b: OcrPoint,
    ): Double {
        val dx = a.x - b.x
        val dy = a.y - b.y
        return sqrt(dx * dx + dy * dy)
    }

    /**
     * Сортировка боксов в порядке чтения: сверху вниз (строки с допуском по высоте),
     * внутри строки — слева направо.
     */
    fun <T> sortByReadingOrder(
        items: List<T>,
        quadOf: (T) -> OcrQuad,
    ): List<T> {
        if (items.size <= 1) return items.toList()
        val decorated =
            items.map { item ->
                val quad = quadOf(item)
                RowItem(item, top = quad.minY, left = quad.minX, height = quad.height)
            }
        val byTop = decorated.sortedWith(compareBy<RowItem<T>> { it.top }.thenBy { it.left })
        val lines = ArrayList<MutableList<RowItem<T>>>()
        val lineTops = ArrayList<Double>()
        val lineHeights = ArrayList<Double>()
        for (rowItem in byTop) {
            var placed = false
            for (lineIndex in lines.indices.reversed()) {
                val anchorTop = lineTops[lineIndex]
                val anchorHeight = lineHeights[lineIndex]
                val tolerance = max(6.0, 0.45 * min(anchorHeight, rowItem.height))
                if (abs(rowItem.top - anchorTop) <= tolerance) {
                    lines[lineIndex].add(rowItem)
                    placed = true
                    break
                }
                // Строки упорядочены по возрастанию top: если разрыв больше допуска,
                // более ранние строки уже не подойдут.
                if (rowItem.top - anchorTop > tolerance) break
            }
            if (!placed) {
                lines.add(arrayListOf(rowItem))
                lineTops.add(rowItem.top)
                lineHeights.add(rowItem.height)
            }
        }
        val result = ArrayList<T>(items.size)
        val lineOrder = lines.indices.sortedBy { lineTops[it] }
        for (lineIndex in lineOrder) {
            val line = lines[lineIndex]
            line.sortWith(compareBy<RowItem<T>> { it.left }.thenBy { it.top })
            for (rowItem in line) result.add(rowItem.item)
        }
        return result
    }

    private data class RowItem<T>(
        val item: T,
        val top: Double,
        val left: Double,
        val height: Double,
    )

    private fun cross(
        origin: OcrPoint,
        a: OcrPoint,
        b: OcrPoint,
    ): Double = (a.x - origin.x) * (b.y - origin.y) - (a.y - origin.y) * (b.x - origin.x)
}
