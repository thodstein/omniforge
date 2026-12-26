package com.thodstein.omniforge.scanner

import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.max

/** Точка в нормализованных координатах кадра (0..1). */
data class NormalizedPoint(
    val x: Float,
    val y: Float,
)

/** Четырёхугольник документа в нормализованных координатах (по часовой стрелке от левого верхнего). */
data class DocumentQuad(
    val topLeft: NormalizedPoint,
    val topRight: NormalizedPoint,
    val bottomRight: NormalizedPoint,
    val bottomLeft: NormalizedPoint,
) {
    fun points(): List<NormalizedPoint> = listOf(topLeft, topRight, bottomRight, bottomLeft)

    fun areaFraction(): Float {
        val pts = points()
        var sum = 0f
        for (i in pts.indices) {
            val a = pts[i]
            val b = pts[(i + 1) % pts.size]
            sum += a.x * b.y - b.x * a.y
        }
        return abs(sum) / 2f
    }

    fun isPlausible(): Boolean {
        val area = areaFraction()
        if (area < 0.08f || area > 0.98f) return false
        val pts = points()
        var sign = 0
        for (i in pts.indices) {
            val a = pts[i]
            val b = pts[(i + 1) % pts.size]
            val c = pts[(i + 2) % pts.size]
            val cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
            if (abs(cross) < 1e-6f) return false
            val currentSign = if (cross > 0f) 1 else -1
            if (sign == 0) {
                sign = currentSign
            } else if (sign != currentSign) {
                return false
            }
        }
        for (i in pts.indices) {
            val a = pts[i]
            val b = pts[(i + 1) % pts.size]
            val dx = a.x - b.x
            val dy = a.y - b.y
            if (dx * dx + dy * dy < 0.0009f) return false
        }
        return true
    }

    fun isStableComparedTo(
        other: DocumentQuad?,
        tolerance: Float,
    ): Boolean {
        if (other == null) return false
        val a = points()
        val b = other.points()
        for (i in a.indices) {
            val dx = a[i].x - b[i].x
            val dy = a[i].y - b[i].y
            if (dx * dx + dy * dy > tolerance * tolerance) return false
        }
        return true
    }

    /** Координаты углов для Matrix.setPolyToPoly в пикселях кадра. */
    fun toPixelArray(
        width: Int,
        height: Int,
    ): FloatArray {
        val pts = points()
        val result = FloatArray(8)
        for (i in pts.indices) {
            result[i * 2] = pts[i].x * (width - 1)
            result[i * 2 + 1] = pts[i].y * (height - 1)
        }
        return result
    }
}

/**
 * Детектор границ документа на кадре камеры: порог Оцу + связная компонента +
 * выпуклая оболочка границы с упрощением до четырёхугольника.
 * Работает по яркостному каналу (Y) в реальном времени на уменьшенном кадре.
 */
object DocumentEdgeDetector {
    private data class Candidate(
        val quad: DocumentQuad,
        val score: Float,
    )

    private data class Component(
        val label: Int,
        val area: Int,
        val borderTouches: Int,
    )

    fun detect(
        luma: ByteArray,
        width: Int,
        height: Int,
    ): DocumentQuad? {
        if (width < 16 || height < 16 || luma.size < width * height) return null
        val threshold = otsuThreshold(luma, width, height)
        val bright = detectMask(luma, width, height, threshold, bright = true)
        val dark = detectMask(luma, width, height, threshold, bright = false)
        val best =
            when {
                bright != null && dark != null -> if (bright.score >= dark.score) bright else dark
                bright != null -> bright
                dark != null -> dark
                else -> null
            }
        return best?.quad?.takeIf { it.isPlausible() }
    }

    private fun detectMask(
        luma: ByteArray,
        width: Int,
        height: Int,
        threshold: Int,
        bright: Boolean,
    ): Candidate? {
        val total = width * height
        val labels = IntArray(total)
        val queue = IntArray(total)
        var nextLabel = 0
        var best: Component? = null
        var bestScore = Float.NEGATIVE_INFINITY
        for (start in 0 until total) {
            if (labels[start] != 0) continue
            val startValue = luma[start].toInt() and 0xFF
            if (!matches(startValue, threshold, bright)) continue
            nextLabel++
            val label = nextLabel
            var head = 0
            var tail = 0
            queue[tail++] = start
            labels[start] = label
            var area = 0
            var touchLeft = false
            var touchRight = false
            var touchTop = false
            var touchBottom = false
            while (head < tail) {
                val index = queue[head++]
                area++
                val x = index % width
                val y = index / width
                if (x == 0) touchLeft = true
                if (x == width - 1) touchRight = true
                if (y == 0) touchTop = true
                if (y == height - 1) touchBottom = true
                if (x > 0) {
                    val n = index - 1
                    if (labels[n] == 0 && matches(luma[n].toInt() and 0xFF, threshold, bright)) {
                        labels[n] = label
                        queue[tail++] = n
                    }
                }
                if (x < width - 1) {
                    val n = index + 1
                    if (labels[n] == 0 && matches(luma[n].toInt() and 0xFF, threshold, bright)) {
                        labels[n] = label
                        queue[tail++] = n
                    }
                }
                if (y > 0) {
                    val n = index - width
                    if (labels[n] == 0 && matches(luma[n].toInt() and 0xFF, threshold, bright)) {
                        labels[n] = label
                        queue[tail++] = n
                    }
                }
                if (y < height - 1) {
                    val n = index + width
                    if (labels[n] == 0 && matches(luma[n].toInt() and 0xFF, threshold, bright)) {
                        labels[n] = label
                        queue[tail++] = n
                    }
                }
            }
            val fraction = area.toFloat() / total
            if (fraction < 0.06f || fraction > 0.985f) continue
            val touches =
                (if (touchLeft) 1 else 0) +
                    (if (touchRight) 1 else 0) +
                    (if (touchTop) 1 else 0) +
                    (if (touchBottom) 1 else 0)
            // Компонент, касающийся всех краёв кадра, скорее фон, чем документ.
            val score = fraction * (1f - touches * 0.12f)
            if (score > bestScore) {
                bestScore = score
                best = Component(label, area, touches)
            }
        }
        val chosen = best ?: return null
        val boundary = ArrayList<Pair<Int, Int>>()
        for (y in 0 until height) {
            for (x in 0 until width) {
                if (labels[y * width + x] != chosen.label) continue
                val edge =
                    x == 0 ||
                        y == 0 ||
                        x == width - 1 ||
                        y == height - 1 ||
                        labels[y * width + x - 1] != chosen.label ||
                        labels[y * width + x + 1] != chosen.label ||
                        labels[(y - 1) * width + x] != chosen.label ||
                        labels[(y + 1) * width + x] != chosen.label
                if (edge) boundary.add(x to y)
            }
        }
        if (boundary.size < 4) return null
        val hull = convexHull(boundary)
        if (hull.size < 4) return null
        val vertices = hull.toMutableList()
        while (vertices.size > 4) {
            var removeIndex = 0
            var minArea = Double.MAX_VALUE
            for (i in vertices.indices) {
                val prev = vertices[(i - 1 + vertices.size) % vertices.size]
                val current = vertices[i]
                val next = vertices[(i + 1) % vertices.size]
                val area =
                    abs(
                        (current.first - prev.first) * (next.second - current.second) -
                            (current.second - prev.second) * (next.first - current.first),
                    ).toDouble()
                if (area < minArea) {
                    minArea = area
                    removeIndex = i
                }
            }
            vertices.removeAt(removeIndex)
        }
        val normalized =
            vertices.map { (x, y) ->
                NormalizedPoint(x / (width - 1).toFloat(), y / (height - 1).toFloat())
            }
        val centerX = normalized.sumOf { it.x.toDouble() } / 4.0
        val centerY = normalized.sumOf { it.y.toDouble() } / 4.0
        // В экранных координатах (y вниз) возрастание atan2 даёт обход по часовой стрелке.
        val clockwise =
            normalized.sortedBy { point ->
                atan2((point.y - centerY).toDouble(), (point.x - centerX).toDouble())
            }
        val topLeftIndex =
            clockwise.indices.minByOrNull { i ->
                clockwise[i].x + clockwise[i].y
            } ?: 0
        val ordered =
            List(4) { offset -> clockwise[(topLeftIndex + offset) % 4] }
        val quad =
            DocumentQuad(
                topLeft = ordered[0],
                topRight = ordered[1],
                bottomRight = ordered[2],
                bottomLeft = ordered[3],
            )
        if (!quad.isPlausible()) return null
        // Подтверждаем границу градиентом Собеля (контуры документа).
        if (sobelSupport(luma, width, height, quad) < 28f) return null
        return Candidate(quad, bestScore)
    }

    /**
     * Средняя градиентная поддержка вдоль сторон четырёхугольника по карте
     * градиентов Собеля (|Gx| + |Gy|); отсекает ложные «документы» без границ.
     */
    private fun sobelSupport(
        luma: ByteArray,
        width: Int,
        height: Int,
        quad: DocumentQuad,
    ): Float {
        if (width < 3 || height < 3) return 0f
        val gradient = IntArray(width * height)
        for (y in 1 until height - 1) {
            val row = y * width
            for (x in 1 until width - 1) {
                val tl = luma[row - width + x - 1].toInt() and 0xFF
                val tc = luma[row - width + x].toInt() and 0xFF
                val tr = luma[row - width + x + 1].toInt() and 0xFF
                val ml = luma[row + x - 1].toInt() and 0xFF
                val mr = luma[row + x + 1].toInt() and 0xFF
                val bl = luma[row + width + x - 1].toInt() and 0xFF
                val bc = luma[row + width + x].toInt() and 0xFF
                val br = luma[row + width + x + 1].toInt() and 0xFF
                val gx = -tl - 2 * ml - bl + tr + 2 * mr + br
                val gy = -tl - 2 * tc - tr + bl + 2 * bc + br
                gradient[row + x] = abs(gx) + abs(gy)
            }
        }
        val points =
            quad.points().map { point ->
                (point.x * (width - 1)).toInt().coerceIn(1, width - 2) to
                    (point.y * (height - 1)).toInt().coerceIn(1, height - 2)
            }
        var total = 0f
        var samples = 0
        for (i in points.indices) {
            val a = points[i]
            val b = points[(i + 1) % points.size]
            val dx = b.first - a.first
            val dy = b.second - a.second
            val steps = max(4, max(abs(dx), abs(dy)))
            for (s in 0..steps) {
                val x = (a.first + dx * s / steps).coerceIn(1, width - 2)
                val y = (a.second + dy * s / steps).coerceIn(1, height - 2)
                var best = 0
                for (ny in y - 1..y + 1) {
                    for (nx in x - 1..x + 1) {
                        val value = gradient[ny * width + nx]
                        if (value > best) best = value
                    }
                }
                total += best
                samples++
            }
        }
        return if (samples == 0) 0f else total / samples
    }

    private fun matches(
        value: Int,
        threshold: Int,
        bright: Boolean,
    ): Boolean = if (bright) value > threshold else value <= threshold

    private fun otsuThreshold(
        luma: ByteArray,
        width: Int,
        height: Int,
    ): Int {
        val histogram = IntArray(256)
        val total = width * height
        for (i in 0 until total) histogram[luma[i].toInt() and 0xFF]++
        var sum = 0.0
        for (i in 0..255) sum += i.toDouble() * histogram[i]
        var sumB = 0.0
        var wB = 0
        var bestVariance = 0.0
        var threshold = 128
        for (t in 0..255) {
            wB += histogram[t]
            if (wB == 0) continue
            val wF = total - wB
            if (wF == 0) break
            sumB += t.toDouble() * histogram[t]
            val mB = sumB / wB
            val mF = (sum - sumB) / wF
            val between = wB.toDouble() * wF * (mB - mF) * (mB - mF)
            if (between > bestVariance) {
                bestVariance = between
                threshold = t
            }
        }
        return threshold
    }

    private fun convexHull(points: List<Pair<Int, Int>>): List<Pair<Int, Int>> {
        if (points.size <= 3) return points
        val unique =
            points
                .distinct()
                .sortedWith(compareBy<Pair<Int, Int>> { it.first }.thenBy { it.second })
        if (unique.size <= 3) return unique

        fun cross(
            o: Pair<Int, Int>,
            a: Pair<Int, Int>,
            b: Pair<Int, Int>,
        ): Long =
            (a.first - o.first).toLong() * (b.second - o.second) -
                (a.second - o.second).toLong() * (b.first - o.first)
        val lower = ArrayList<Pair<Int, Int>>()
        for (p in unique) {
            while (lower.size >= 2 && cross(lower[lower.size - 2], lower[lower.size - 1], p) <= 0) {
                lower.removeAt(lower.size - 1)
            }
            lower.add(p)
        }
        val upper = ArrayList<Pair<Int, Int>>()
        for (i in unique.indices.reversed()) {
            val p = unique[i]
            while (upper.size >= 2 && cross(upper[upper.size - 2], upper[upper.size - 1], p) <= 0) {
                upper.removeAt(upper.size - 1)
            }
            upper.add(p)
        }
        lower.removeAt(lower.size - 1)
        upper.removeAt(upper.size - 1)
        return lower + upper
    }
}
