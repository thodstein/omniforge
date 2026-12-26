package com.thodstein.omniforge.pdf

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class PdfGeometryMathTest {
    private fun assertNear(
        message: String,
        expected: Double,
        actual: Double,
        tolerance: Double = 1e-6,
    ) {
        assertTrue("$message: ожидалось $expected, получено $actual", abs(expected - actual) <= tolerance)
    }

    private fun assertBoxNear(
        expected: PdfBox,
        actual: PdfBox,
        tolerance: Double = 1e-6,
    ) {
        assertNear("left", expected.left, actual.left, tolerance)
        assertNear("bottom", expected.bottom, actual.bottom, tolerance)
        assertNear("right", expected.right, actual.right, tolerance)
        assertNear("top", expected.top, actual.top, tolerance)
    }

    private fun applyTransform(
        transform: PdfTransform,
        x: Double,
        y: Double,
    ): PdfPoint =
        PdfPoint(
            transform.a * x + transform.c * y + transform.e,
            transform.b * x + transform.d * y + transform.f,
        )

    @Test
    fun normalizesAndValidatesRotation() {
        assertEquals(270, PdfGeometryMath.normalizeRotation(-90))
        assertEquals(90, PdfGeometryMath.normalizeRotation(450))
        assertEquals(0, PdfGeometryMath.normalizeRotation(360))
        assertEquals(270, PdfGeometryMath.validateRotation(-90))
        var thrown = false
        try {
            PdfGeometryMath.validateRotation(45)
        } catch (_: IllegalArgumentException) {
            thrown = true
        }
        assertTrue("Поворот 45° должен отклоняться", thrown)
    }

    @Test
    fun displaySizeSwapsForQuarterTurns() {
        val box = PdfBox(0.0, 0.0, 200.0, 100.0)
        assertEquals(PageSize(200.0, 100.0), PdfGeometryMath.displaySize(box, 0))
        assertEquals(PageSize(100.0, 200.0), PdfGeometryMath.displaySize(box, 90))
        assertEquals(PageSize(200.0, 100.0), PdfGeometryMath.displaySize(box, 180))
        assertEquals(PageSize(100.0, 200.0), PdfGeometryMath.displaySize(box, 270))
    }

    @Test
    fun effectiveBoxClipsCropToMedia() {
        val media = PdfBox(0.0, 0.0, 600.0, 800.0)
        assertEquals(media, PdfGeometryMath.effectiveBox(media, null))
        val crop = PdfBox(50.0, 100.0, 650.0, 700.0)
        assertBoxNear(PdfBox(50.0, 100.0, 600.0, 700.0), PdfGeometryMath.effectiveBox(media, crop))
        val outside = PdfBox(700.0, 900.0, 800.0, 1000.0)
        assertBoxNear(media, PdfGeometryMath.effectiveBox(media, outside))
    }

    @Test
    fun pdfPointToDisplayMatchesRotationMath() {
        // CropBox со смещением: W = 200, H = 400; точка (60, 120) → u = 0.25, v = 0.25.
        val box = PdfBox(10.0, 20.0, 210.0, 420.0)
        val point = PdfPoint(60.0, 120.0)
        val rot0 = PdfGeometryMath.pdfPointToDisplay(point, box, 0)
        assertNear("rot0.x", 50.0, rot0.x)
        assertNear("rot0.y", 300.0, rot0.y)
        val rot90 = PdfGeometryMath.pdfPointToDisplay(point, box, 90)
        assertNear("rot90.x", 100.0, rot90.x)
        assertNear("rot90.y", 50.0, rot90.y)
        val rot180 = PdfGeometryMath.pdfPointToDisplay(point, box, 180)
        assertNear("rot180.x", 150.0, rot180.x)
        assertNear("rot180.y", 100.0, rot180.y)
        val rot270 = PdfGeometryMath.pdfPointToDisplay(point, box, 270)
        assertNear("rot270.x", 300.0, rot270.x)
        assertNear("rot270.y", 150.0, rot270.y)
    }

    @Test
    fun displayPointToPdfRoundTripsForAllRotations() {
        val box = PdfBox(10.0, 20.0, 210.0, 420.0)
        val points =
            listOf(
                PdfPoint(10.0, 20.0),
                PdfPoint(210.0, 420.0),
                PdfPoint(60.0, 120.0),
                PdfPoint(135.5, 333.25),
            )
        for (rotation in listOf(0, 90, 180, 270)) {
            for (point in points) {
                val display = PdfGeometryMath.pdfPointToDisplay(point, box, rotation)
                val back = PdfGeometryMath.displayPointToPdf(display, box, rotation)
                assertNear("rot $rotation x", point.x, back.x)
                assertNear("rot $rotation y", point.y, back.y)
            }
        }
    }

    @Test
    fun pdfRectToDisplayRectHandlesCropOffsetAndRotation() {
        val box = PdfBox(10.0, 20.0, 210.0, 420.0)
        val rect0 = PdfGeometryMath.pdfRectToDisplayRect(60.0, 120.0, 110.0, 220.0, box, 0)
        assertNear("rot0.left", 50.0, rect0.left)
        assertNear("rot0.top", 200.0, rect0.top)
        assertNear("rot0.right", 100.0, rect0.right)
        assertNear("rot0.bottom", 300.0, rect0.bottom)
        val rect90 = PdfGeometryMath.pdfRectToDisplayRect(60.0, 120.0, 110.0, 220.0, box, 90)
        assertNear("rot90.left", 100.0, rect90.left)
        assertNear("rot90.top", 50.0, rect90.top)
        assertNear("rot90.right", 200.0, rect90.right)
        assertNear("rot90.bottom", 100.0, rect90.bottom)
    }

    @Test
    fun displayNormalizedRectToPdfBoxMatchesWindowsFormula() {
        val box = PdfBox(10.0, 20.0, 210.0, 420.0)
        val rect = NormalizedRect(0.1, 0.2, 0.5, 0.6)
        val pdf = PdfGeometryMath.displayNormalizedRectToPdfBox(rect, box, 0)
        assertBoxNear(PdfBox(30.0, 180.0, 110.0, 340.0), pdf)
    }

    @Test
    fun displayNormalizedRectToPdfBoxRoundTripsForAllRotations() {
        val box = PdfBox(10.0, 20.0, 210.0, 420.0)
        val source = PdfBox(60.0, 120.0, 110.0, 220.0)
        for (rotation in listOf(0, 90, 180, 270)) {
            val display =
                PdfGeometryMath.pdfRectToDisplayRect(
                    source.left,
                    source.bottom,
                    source.right,
                    source.top,
                    box,
                    rotation,
                )
            val size = PdfGeometryMath.displaySize(box, rotation)
            val normalized =
                NormalizedRect(
                    display.left / size.width,
                    display.top / size.height,
                    display.right / size.width,
                    display.bottom / size.height,
                )
            val back = PdfGeometryMath.displayNormalizedRectToPdfBox(normalized, box, rotation)
            assertBoxNear(source, back, 1e-6)
        }
    }

    @Test
    fun rotateNormalizedRectRotatesClockwise() {
        val topHalf = NormalizedRect(0.0, 0.0, 1.0, 0.5)
        assertEquals(topHalf, PdfGeometryMath.rotateNormalizedRect(topHalf, 0))
        val rot90 = PdfGeometryMath.rotateNormalizedRect(topHalf, 90)
        assertNear("rot90.left", 0.5, rot90.left)
        assertNear("rot90.top", 0.0, rot90.top)
        assertNear("rot90.right", 1.0, rot90.right)
        assertNear("rot90.bottom", 1.0, rot90.bottom)
        val rot180 = PdfGeometryMath.rotateNormalizedRect(topHalf, 180)
        assertNear("rot180.left", 0.0, rot180.left)
        assertNear("rot180.top", 0.5, rot180.top)
        assertNear("rot180.right", 1.0, rot180.right)
        assertNear("rot180.bottom", 1.0, rot180.bottom)
        val rot270 = PdfGeometryMath.rotateNormalizedRect(topHalf, 270)
        assertNear("rot270.left", 0.0, rot270.left)
        assertNear("rot270.top", 0.0, rot270.top)
        assertNear("rot270.right", 0.5, rot270.right)
        assertNear("rot270.bottom", 1.0, rot270.bottom)
    }

    @Test
    fun intersectNormalizedThrowsOnEmpty() {
        val first = NormalizedRect(0.0, 0.0, 0.5, 0.5)
        val second = NormalizedRect(0.25, 0.25, 0.75, 0.75)
        val result = PdfGeometryMath.intersectNormalized(first, second)
        assertNear("left", 0.25, result.left)
        assertNear("top", 0.25, result.top)
        assertNear("right", 0.5, result.right)
        assertNear("bottom", 0.5, result.bottom)
        var thrown = false
        try {
            PdfGeometryMath.intersectNormalized(first, NormalizedRect(0.6, 0.6, 0.9, 0.9))
        } catch (_: IllegalArgumentException) {
            thrown = true
        }
        assertTrue("Пустое пересечение должно отклоняться", thrown)
    }

    @Test
    fun intersectBoxesThrowsOnEmpty() {
        val result = PdfGeometryMath.intersectBoxes(PdfBox(0.0, 0.0, 100.0, 100.0), PdfBox(50.0, 50.0, 150.0, 150.0))
        assertBoxNear(PdfBox(50.0, 50.0, 100.0, 100.0), result)
        var thrown = false
        try {
            PdfGeometryMath.intersectBoxes(PdfBox(0.0, 0.0, 10.0, 10.0), PdfBox(20.0, 20.0, 30.0, 30.0))
        } catch (_: IllegalArgumentException) {
            thrown = true
        }
        assertTrue("Пустое пересечение боксов должно отклоняться", thrown)
    }

    @Test
    fun marginsToNormalizedConvertsPoints() {
        val rect = PdfGeometryMath.marginsToNormalized(10.0, 20.0, 30.0, 40.0, 200.0, 400.0)
        assertNear("left", 0.05, rect.left)
        assertNear("top", 0.05, rect.top)
        assertNear("right", 0.85, rect.right)
        assertNear("bottom", 0.9, rect.bottom)
        var thrown = false
        try {
            PdfGeometryMath.marginsToNormalized(-1.0, 0.0, 0.0, 0.0, 200.0, 400.0)
        } catch (_: IllegalArgumentException) {
            thrown = true
        }
        assertTrue("Отрицательные поля должны отклоняться", thrown)
    }

    @Test
    fun wrapTransformCentersAndScales() {
        val box = PdfBox(10.0, 20.0, 110.0, 220.0)
        val rot0 = PdfGeometryMath.wrapTransform(box, 0, 200.0, 200.0)
        assertNear("rot0.a", 1.0, rot0.a)
        assertNear("rot0.b", 0.0, rot0.b)
        assertNear("rot0.c", 0.0, rot0.c)
        assertNear("rot0.d", 1.0, rot0.d)
        assertNear("rot0.e", 40.0, rot0.e)
        assertNear("rot0.f", -20.0, rot0.f)
        val corners0 =
            listOf(
                applyTransform(rot0, box.left, box.bottom),
                applyTransform(rot0, box.right, box.bottom),
                applyTransform(rot0, box.left, box.top),
                applyTransform(rot0, box.right, box.top),
            )
        assertNear("rot0 minX", 50.0, corners0.minOf { it.x })
        assertNear("rot0 maxX", 150.0, corners0.maxOf { it.x })
        assertNear("rot0 minY", 0.0, corners0.minOf { it.y })
        assertNear("rot0 maxY", 200.0, corners0.maxOf { it.y })

        val rot90 = PdfGeometryMath.wrapTransform(box, 90, 300.0, 150.0)
        assertNear("rot90.a", 0.0, rot90.a)
        assertNear("rot90.b", -1.5, rot90.b)
        assertNear("rot90.c", 1.5, rot90.c)
        assertNear("rot90.d", 0.0, rot90.d)
        assertNear("rot90.e", -30.0, rot90.e)
        assertNear("rot90.f", 165.0, rot90.f)
        val corners90 =
            listOf(
                applyTransform(rot90, box.left, box.bottom),
                applyTransform(rot90, box.right, box.bottom),
                applyTransform(rot90, box.left, box.top),
                applyTransform(rot90, box.right, box.top),
            )
        assertNear("rot90 minX", 0.0, corners90.minOf { it.x })
        assertNear("rot90 maxX", 300.0, corners90.maxOf { it.x })
        assertNear("rot90 minY", 0.0, corners90.minOf { it.y })
        assertNear("rot90 maxY", 150.0, corners90.maxOf { it.y })
    }

    @Test
    fun overlayFitScalesAndCenters() {
        val same = PdfGeometryMath.overlayFit(595.0, 842.0, 595.0, 842.0)
        assertNear("same.scale", 1.0, same.scale)
        assertNear("same.tx", 0.0, same.translateX)
        assertNear("same.ty", 0.0, same.translateY)
        val square = PdfGeometryMath.overlayFit(600.0, 800.0, 300.0, 300.0)
        assertNear("square.scale", 2.0, square.scale)
        assertNear("square.tx", 0.0, square.translateX)
        assertNear("square.ty", 100.0, square.translateY)
        val wide = PdfGeometryMath.overlayFit(800.0, 600.0, 400.0, 400.0)
        assertNear("wide.scale", 1.5, wide.scale)
        assertNear("wide.tx", 100.0, wide.translateX)
        assertNear("wide.ty", 0.0, wide.translateY)
    }

    @Test
    fun scaledRenderSizeRespectsDpiAndLimit() {
        val at72 = PdfGeometryMath.scaledRenderSize(595.28, 841.89, 72)
        assertEquals(595.0, at72.width, 0.0)
        assertEquals(842.0, at72.height, 0.0)
        val at200 = PdfGeometryMath.scaledRenderSize(595.28, 841.89, 200)
        assertEquals(1654.0, at200.width, 0.0)
        assertEquals(2339.0, at200.height, 0.0)
        val limited = PdfGeometryMath.scaledRenderSize(10000.0, 10000.0, 300, 8000)
        assertEquals(8000.0, limited.width, 0.0)
        assertEquals(8000.0, limited.height, 0.0)
        assertNear("renderScale", 0.8, PdfGeometryMath.renderScale(10000.0, 10000.0, 300, 8000))
    }

    @Test
    fun autoTrimBoundingBoxFindsContentWithPadding() {
        val width = 100
        val height = 100
        val pixels = IntArray(width * height) { 0xFFFFFFFF.toInt() }
        for (y in 30..49) {
            for (x in 20..39) {
                pixels[y * width + x] = 0xFF000000.toInt()
            }
        }
        val rect = PdfGeometryMath.autoTrimBoundingBox(pixels, width, height)
        assertNear("left", 0.14, rect.left)
        assertNear("top", 0.24, rect.top)
        assertNear("right", 0.46, rect.right)
        assertNear("bottom", 0.56, rect.bottom)
    }

    @Test
    fun autoTrimBoundingBoxReturnsFullPageForEmptyOrTinyContent() {
        val empty = IntArray(100 * 100) { 0xFFFFFFFF.toInt() }
        assertEquals(NormalizedRect(0.0, 0.0, 1.0, 1.0), PdfGeometryMath.autoTrimBoundingBox(empty, 100, 100))
        val tiny = IntArray(1000 * 1000) { 0xFFFFFFFF.toInt() }
        tiny[500 * 1000 + 500] = 0xFF000000.toInt()
        assertEquals(NormalizedRect(0.0, 0.0, 1.0, 1.0), PdfGeometryMath.autoTrimBoundingBox(tiny, 1000, 1000))
        assertEquals(NormalizedRect(0.0, 0.0, 1.0, 1.0), PdfGeometryMath.autoTrimBoundingBox(IntArray(4), 2, 2))
    }

    @Test
    fun displayLineToPdfHandlesRotation() {
        val box = PdfBox(0.0, 0.0, 200.0, 400.0)
        val horizontal = PdfGeometryMath.displayLineToPdf(0.0, 24.0, 200.0, 24.0, box, 0)
        assertNear("rot0.x0", 0.0, horizontal.x0)
        assertNear("rot0.y0", 376.0, horizontal.y0)
        assertNear("rot0.x1", 200.0, horizontal.x1)
        assertNear("rot0.y1", 376.0, horizontal.y1)
        val rotated = PdfGeometryMath.displayLineToPdf(0.0, 24.0, 400.0, 24.0, box, 90)
        assertNear("rot90.x0", 24.0, rotated.x0)
        assertNear("rot90.y0", 0.0, rotated.y0)
        assertNear("rot90.x1", 24.0, rotated.x1)
        assertNear("rot90.y1", 400.0, rotated.y1)
    }

    @Test
    fun clamp01HandlesInvalidValues() {
        assertEquals(0.0, PdfGeometryMath.clamp01(-1.0), 0.0)
        assertEquals(1.0, PdfGeometryMath.clamp01(2.0), 0.0)
        assertEquals(0.0, PdfGeometryMath.clamp01(Double.NaN), 0.0)
        assertFalse(PdfGeometryMath.clamp01(0.5).isNaN())
    }
}
