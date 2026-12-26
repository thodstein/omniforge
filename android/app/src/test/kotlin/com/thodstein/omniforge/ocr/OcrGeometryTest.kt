package com.thodstein.omniforge.ocr

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class OcrGeometryTest {
    private fun assertNear(
        message: String,
        expected: Double,
        actual: Double,
        tolerance: Double = 1e-6,
    ) {
        assertTrue("$message: ожидалось $expected, получено $actual", abs(expected - actual) <= tolerance)
    }

    private fun rectQuad(
        x: Double,
        y: Double,
        width: Double,
        height: Double,
    ): OcrQuad =
        OcrQuad(
            listOf(
                OcrPoint(x, y),
                OcrPoint(x + width, y),
                OcrPoint(x + width, y + height),
                OcrPoint(x, y + height),
            ),
        )

    @Test
    fun connectedComponentsFindsEightConnectedRegionsAndScores() {
        val width = 10
        val height = 10
        val mask = BooleanArray(width * height)
        val probabilities = FloatArray(width * height) { 0.8f }
        // Компонента A: квадрат 2×2 (area 4), один пиксель 0.4 → среднее 0.7.
        for (y in 1..2) {
            for (x in 1..2) mask[y * width + x] = true
        }
        probabilities[1 * width + 1] = 0.4f
        // Компонента B: диагональ (5,5)-(6,6) — 8-связность, area 2, среднее 0.6.
        mask[5 * width + 5] = true
        mask[6 * width + 6] = true
        probabilities[5 * width + 5] = 0.6f
        probabilities[6 * width + 6] = 0.6f
        // Компонента C: одиночный пиксель (8,8) — отсекается minArea=2.
        mask[8 * width + 8] = true

        val components = OcrGeometry.connectedComponents(mask, width, height, probabilities, minArea = 2)
        assertEquals(2, components.size)

        val first = components[0]
        assertEquals(1, first.minX)
        assertEquals(1, first.minY)
        assertEquals(2, first.maxX)
        assertEquals(2, first.maxY)
        assertEquals(4, first.area)
        assertEquals(0.7, first.score, 1e-6)
        assertEquals(4, first.extremePoints.size)

        val second = components[1]
        assertEquals(5, second.minX)
        assertEquals(5, second.minY)
        assertEquals(6, second.maxX)
        assertEquals(6, second.maxY)
        assertEquals(2, second.area)
        assertEquals(0.6, second.score, 1e-6)
        // Маска изменена: посещённые пиксели сброшены.
        assertFalse(mask[1 * width + 1])
        assertFalse(mask[5 * width + 5])
    }

    @Test
    fun connectedComponentsScoresWithoutProbabilitiesAsZero() {
        val mask = BooleanArray(9)
        mask[4] = true
        val components = OcrGeometry.connectedComponents(mask, 3, 3, probabilities = null, minArea = 1)
        assertEquals(1, components.size)
        assertEquals(1, components[0].area)
        assertEquals(0.0, components[0].score, 0.0)
    }

    @Test
    fun connectedComponentsRejectsInvalidSize() {
        assertThrowsIllegalArgument { OcrGeometry.connectedComponents(BooleanArray(4), 0, 2) }
        assertThrowsIllegalArgument { OcrGeometry.connectedComponents(BooleanArray(3), 2, 2) }
        assertThrowsIllegalArgument {
            OcrGeometry.connectedComponents(BooleanArray(4), 2, 2, FloatArray(3), 1)
        }
    }

    @Test
    fun convexHullDropsInteriorAndCollinearPoints() {
        val points =
            listOf(
                OcrPoint(0.0, 0.0),
                OcrPoint(10.0, 0.0),
                OcrPoint(10.0, 10.0),
                OcrPoint(0.0, 10.0),
                OcrPoint(5.0, 5.0),
                OcrPoint(5.0, 0.0),
                OcrPoint(10.0, 5.0),
            )
        val hull = OcrGeometry.convexHull(points)
        assertEquals(4, hull.size)
        val expected =
            setOf(
                OcrPoint(0.0, 0.0),
                OcrPoint(10.0, 0.0),
                OcrPoint(10.0, 10.0),
                OcrPoint(0.0, 10.0),
            )
        assertEquals(expected, hull.toSet())
    }

    @Test
    fun convexHullCollinearReturnsEndpoints() {
        val hull = OcrGeometry.convexHull(listOf(OcrPoint(5.0, 5.0), OcrPoint(0.0, 0.0), OcrPoint(2.0, 2.0)))
        assertEquals(listOf(OcrPoint(0.0, 0.0), OcrPoint(5.0, 5.0)), hull)
        assertEquals(emptyList<OcrPoint>(), OcrGeometry.convexHull(emptyList()))
        assertEquals(listOf(OcrPoint(1.0, 2.0)), OcrGeometry.convexHull(listOf(OcrPoint(1.0, 2.0))))
    }

    @Test
    fun minAreaRectFitsAxisAlignedAndRotatedRectangles() {
        val axisAligned =
            listOf(
                OcrPoint(10.0, 20.0),
                OcrPoint(30.0, 20.0),
                OcrPoint(30.0, 50.0),
                OcrPoint(10.0, 50.0),
            )
        val rect = OcrGeometry.minAreaRect(axisAligned)
        assertNotNull(rect)
        rect!!
        assertNear("area", 600.0, rect.area, 1e-6)
        assertNear("minSide", 20.0, rect.minSide, 1e-6)
        assertNear("maxSide", 30.0, rect.maxSide, 1e-6)
        assertNear("centerX", 20.0, rect.centerX, 1e-6)
        assertNear("centerY", 35.0, rect.centerY, 1e-6)

        val angle = Math.toRadians(30.0)
        val source =
            MinAreaRect(
                centerX = 20.0,
                centerY = 20.0,
                axisX = Math.cos(angle),
                axisY = Math.sin(angle),
                width = 10.0,
                height = 4.0,
            )
        val rotated = OcrGeometry.minAreaRect(source.rawCorners())
        assertNotNull(rotated)
        rotated!!
        assertNear("rotated area", 40.0, rotated.area, 1e-6)
        assertNear("rotated minSide", 4.0, rotated.minSide, 1e-6)
        assertNear("rotated maxSide", 10.0, rotated.maxSide, 1e-6)
        assertNear("rotated centerX", 20.0, rotated.centerX, 1e-6)
        assertNear("rotated centerY", 20.0, rotated.centerY, 1e-6)
    }

    @Test
    fun minAreaRectHandlesDegenerateLineAndEmpty() {
        assertEquals(null, OcrGeometry.minAreaRect(emptyList()))
        val rect = OcrGeometry.minAreaRect(listOf(OcrPoint(0.0, 0.0), OcrPoint(10.0, 0.0), OcrPoint(5.0, 0.0)))
        assertNotNull(rect)
        rect!!
        assertNear("width", 10.0, rect.maxSide, 1e-6)
        assertNear("height", 0.0, rect.minSide, 1e-6)
        assertNear("area", 0.0, rect.area, 1e-6)
        assertNear("centerX", 5.0, rect.centerX, 1e-6)
        assertNear("centerY", 0.0, rect.centerY, 1e-6)
    }

    @Test
    fun unclipExpandsByAreaOverPerimeter() {
        val rect = MinAreaRect(0.0, 0.0, 1.0, 0.0, 10.0, 10.0)
        val expanded = OcrGeometry.unclipRect(rect, 1.6)
        // distance = 100 * 1.6 / 40 = 4 → стороны 18×18.
        assertNear("width", 18.0, expanded.width, 1e-6)
        assertNear("height", 18.0, expanded.height, 1e-6)
        assertNear("area", 324.0, expanded.area, 1e-6)
        assertEquals(rect, OcrGeometry.unclipRect(rect, 0.0))
        assertEquals(rect, OcrGeometry.unclipRect(rect, -1.0))
        assertEquals(rect, OcrGeometry.unclipRect(rect, Double.NaN))
    }

    @Test
    fun orderCornersProducesTlTrBrBl() {
        val unordered =
            listOf(
                OcrPoint(30.0, 50.0),
                OcrPoint(10.0, 20.0),
                OcrPoint(30.0, 20.0),
                OcrPoint(10.0, 50.0),
            )
        assertEquals(
            listOf(
                OcrPoint(10.0, 20.0),
                OcrPoint(30.0, 20.0),
                OcrPoint(30.0, 50.0),
                OcrPoint(10.0, 50.0),
            ),
            OcrGeometry.orderCorners(unordered),
        )
        // Вертикальный прямоугольник с осью вдоль Y после сортировки даёт TL,TR,BR,BL.
        val vertical = MinAreaRect(0.0, 0.0, 0.0, 1.0, 20.0, 6.0)
        val ordered = OcrGeometry.rectToOrderedQuad(vertical)
        assertNear("tl.x", -3.0, ordered.points[0].x, 1e-6)
        assertNear("tl.y", -10.0, ordered.points[0].y, 1e-6)
        assertNear("tr.x", 3.0, ordered.points[1].x, 1e-6)
        assertNear("tr.y", -10.0, ordered.points[1].y, 1e-6)
        assertNear("br.x", 3.0, ordered.points[2].x, 1e-6)
        assertNear("br.y", 10.0, ordered.points[2].y, 1e-6)
        assertNear("bl.x", -3.0, ordered.points[3].x, 1e-6)
        assertNear("bl.y", 10.0, ordered.points[3].y, 1e-6)
    }

    @Test
    fun transformQuadScalesOffsetsAndClamps() {
        val quad = rectQuad(0.0, 0.0, 10.0, 5.0)
        val scaled = OcrGeometry.transformQuad(quad, scaleX = 2.0, scaleY = 3.0, offsetX = 1.0, offsetY = 2.0)
        val expected =
            listOf(
                OcrPoint(1.0, 2.0),
                OcrPoint(21.0, 2.0),
                OcrPoint(21.0, 17.0),
                OcrPoint(1.0, 17.0),
            )
        assertEquals(expected, scaled.points)
        val clamped =
            OcrGeometry.transformQuad(
                quad,
                scaleX = 2.0,
                scaleY = 3.0,
                offsetX = 1.0,
                offsetY = 2.0,
                clampWidth = 10.0,
                clampHeight = 10.0,
            )
        assertEquals(
            listOf(
                OcrPoint(1.0, 2.0),
                OcrPoint(10.0, 2.0),
                OcrPoint(10.0, 10.0),
                OcrPoint(1.0, 10.0),
            ),
            clamped.points,
        )
        val clampedLow =
            OcrGeometry.transformQuad(quad, scaleX = -1.0, scaleY = -1.0, clampWidth = 10.0, clampHeight = 10.0)
        assertTrue(clampedLow.points.all { it.x == 0.0 && it.y == 0.0 })
    }

    @Test
    fun extractDetectionsFiltersAndUnclips() {
        val width = 80
        val height = 80
        val probabilities = FloatArray(width * height)
        // Сильная прямоугольная строка 20×10 пикселей (x=10..29, y=12..21), prob 0.9.
        for (y in 12..21) {
            for (x in 10..29) probabilities[y * width + x] = 0.9f
        }
        // Слабая область выше boxThresh (0.3), но ниже boxScoreThresh (0.5): prob 0.4.
        for (y in 12..21) {
            for (x in 40..49) probabilities[y * width + x] = 0.4f
        }
        // Шум: одиночный пиксель 0.95 (area 1 < 9) и квадрат 2×2 (area 4 < 9).
        probabilities[60 * width + 60] = 0.95f
        for (y in 30..31) {
            for (x in 30..31) probabilities[y * width + x] = 0.95f
        }

        val detections = OcrGeometry.extractDetections(probabilities, width, height)
        assertEquals(1, detections.size)
        val box = detections[0]
        assertEquals(0.9, box.score, 1e-4)
        // Компонента: x 10..29 (ширина по точкам 19), y 12..21 (высота 9).
        // area=171, perimeter=56, distance=171*1.6/56=4.885714; расширение на 2*distance.
        val expectedHalfW = 19.0 / 2.0 + 4.885714285714286
        val expectedHalfH = 9.0 / 2.0 + 4.885714285714286
        assertNear("tl.x", 19.5 - expectedHalfW, box.quad.points[0].x, 1e-3)
        assertNear("tl.y", 16.5 - expectedHalfH, box.quad.points[0].y, 1e-3)
        assertNear("tr.x", 19.5 + expectedHalfW, box.quad.points[1].x, 1e-3)
        assertNear("tr.y", 16.5 - expectedHalfH, box.quad.points[1].y, 1e-3)
        assertNear("br.x", 19.5 + expectedHalfW, box.quad.points[2].x, 1e-3)
        assertNear("br.y", 16.5 + expectedHalfH, box.quad.points[2].y, 1e-3)
        assertNear("bl.x", 19.5 - expectedHalfW, box.quad.points[3].x, 1e-3)
        assertNear("bl.y", 16.5 + expectedHalfH, box.quad.points[3].y, 1e-3)

        // Более строгий порог score (0.85) отфильтровывает и сильную область с 0.9? нет, оставляет;
        // порог 0.95 — убирает всё.
        assertTrue(OcrGeometry.extractDetections(probabilities, width, height, boxScoreThresh = 0.95).isEmpty())
    }

    @Test
    fun extractDetectionsLimitsCandidatesAndDropsFullPageNoise() {
        val width = 60
        val height = 60
        val probabilities = FloatArray(width * height)

        // Три раздельные области 12×8.
        fun fillRect(
            left: Int,
            top: Int,
            w: Int,
            h: Int,
        ) {
            for (y in top until top + h) {
                for (x in left until left + w) probabilities[y * width + x] = 0.9f
            }
        }
        fillRect(2, 2, 12, 8)
        fillRect(30, 2, 12, 8)
        fillRect(2, 30, 12, 8)
        val limited = OcrGeometry.extractDetections(probabilities, width, height, maxCandidates = 2)
        assertEquals(2, limited.size)

        val fullPage = FloatArray(40 * 40) { 0.9f }
        assertTrue(OcrGeometry.extractDetections(fullPage, 40, 40).isEmpty())
    }

    @Test
    fun readingOrderSortsRowsThenColumns() {
        data class Item(
            val id: String,
            val quad: OcrQuad,
        )

        val items =
            listOf(
                Item("d", rectQuad(100.0, 11.0, 5.0, 20.0)),
                Item("c", rectQuad(20.0, 60.0, 5.0, 20.0)),
                Item("b", rectQuad(10.0, 10.0, 5.0, 20.0)),
                Item("e", rectQuad(0.0, 61.0, 5.0, 20.0)),
                Item("a", rectQuad(0.0, 12.0, 5.0, 20.0)),
            )
        val sorted = OcrGeometry.sortByReadingOrder(items) { it.quad }
        assertEquals(listOf("a", "b", "d", "e", "c"), sorted.map { it.id })
        assertEquals(listOf("a"), OcrGeometry.sortByReadingOrder(listOf("a")) { rectQuad(0.0, 0.0, 1.0, 1.0) })
    }

    private fun assertThrowsIllegalArgument(block: () -> Unit) {
        var thrown = false
        try {
            block()
        } catch (_: IllegalArgumentException) {
            thrown = true
        }
        assertTrue("Ожидалось IllegalArgumentException", thrown)
    }
}
