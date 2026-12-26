package com.thodstein.omniforge.scanner

import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class DocumentEdgeDetectorTest {
    private fun frame(
        width: Int,
        height: Int,
        background: Int,
        polygon: List<Pair<Int, Int>>? = null,
        foreground: Int = 230,
    ): ByteArray {
        val luma = ByteArray(width * height) { background.toByte() }
        if (polygon == null) return luma
        // Растеризация выпуклого четырёхугольника по барицентрическим полуплоскостям.
        val ordered = polygon
        for (y in 0 until height) {
            for (x in 0 until width) {
                var inside = true
                for (i in ordered.indices) {
                    val a = ordered[i]
                    val b = ordered[(i + 1) % ordered.size]
                    val cross =
                        (b.first - a.first) * (y - a.second) -
                            (b.second - a.second) * (x - a.first)
                    if (cross < 0) {
                        inside = false
                        break
                    }
                }
                if (inside) luma[y * width + x] = foreground.toByte()
            }
        }
        return luma
    }

    @Test
    fun detectsBrightPerspectiveQuadrilateralOnDarkBackground() {
        val width = 160
        val height = 120
        val bottomLeft = 26 to 94
        val bottomRight = 123 to 104
        val topRight = 131 to 28
        val topLeft = 33 to 20
        // Порядок по часовой стрелке (в экранных координатах y вниз).
        val polygon = listOf(topLeft, topRight, bottomRight, bottomLeft)
        val luma = frame(width, height, 25, polygon, foreground = 235)
        val quad = DocumentEdgeDetector.detect(luma, width, height)
        assertNotNull(quad)
        quad!!
        assertTrue(quad.isPlausible())
        assertTrue(quad.areaFraction() in 0.3f..0.75f)

        fun assertNear(
            actual: NormalizedPoint,
            expected: Pair<Int, Int>,
            tolerance: Float = 0.06f,
        ) {
            val ex = expected.first / (width - 1f)
            val ey = expected.second / (height - 1f)
            assertTrue(
                "Фактическая вершина ($actual) далека от ожидаемой ($ex,$ey)",
                abs(actual.x - ex) <= tolerance && abs(actual.y - ey) <= tolerance,
            )
        }
        assertNear(quad.topLeft, topLeft)
        assertNear(quad.topRight, topRight)
        assertNear(quad.bottomRight, bottomRight)
        assertNear(quad.bottomLeft, bottomLeft)
    }

    @Test
    fun detectsDarkDocumentOnBrightBackground() {
        val width = 160
        val height = 120
        val polygon = listOf(30 to 22, 128 to 24, 124 to 100, 28 to 98)
        val luma = frame(width, height, 240, polygon, foreground = 20)
        val quad = DocumentEdgeDetector.detect(luma, width, height)
        assertNotNull(quad)
        assertTrue(quad!!.areaFraction() > 0.35f)
    }

    @Test
    fun returnsNullForUniformOrTinyFrames() {
        assertNull(DocumentEdgeDetector.detect(ByteArray(160 * 120) { 40 }, 160, 120))
        assertNull(DocumentEdgeDetector.detect(ByteArray(160 * 120) { 220.toByte() }, 160, 120))
        // Маленький «документ» менее 6% площади кадра игнорируется.
        val tiny = listOf(70 to 50, 90 to 50, 90 to 70, 70 to 70)
        val luma = frame(160, 120, 20, tiny, foreground = 240)
        assertNull(DocumentEdgeDetector.detect(luma, 160, 120))
        assertNull(DocumentEdgeDetector.detect(ByteArray(10), 10, 10))
    }
}
