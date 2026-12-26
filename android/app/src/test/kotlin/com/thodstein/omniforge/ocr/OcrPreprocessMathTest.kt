package com.thodstein.omniforge.ocr

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OcrPreprocessMathTest {
    @Test
    fun normalizesDetectorChannelsInBgrOrder() {
        // B: (0 - 0.485) / 0.229
        assertEquals(-2.1179039f, OcrPreprocessMath.normalizeDetChannel(0, 0), 1e-4f)
        // G: (1 - 0.456) / 0.224
        assertEquals(2.4285715f, OcrPreprocessMath.normalizeDetChannel(255, 1), 1e-4f)
        // R: (1 - 0.406) / 0.225
        assertEquals(2.64f, OcrPreprocessMath.normalizeDetChannel(255, 2), 1e-4f)
        var thrown = false
        try {
            OcrPreprocessMath.normalizeDetChannel(128, 3)
        } catch (_: IllegalArgumentException) {
            thrown = true
        }
        assertTrue("Канал 3 должен отклоняться", thrown)
    }

    @Test
    fun normalizesRecChannelsToMinusOnePlusOne() {
        assertEquals(-1.0f, OcrPreprocessMath.normalizeRecChannel(0), 1e-6f)
        assertEquals(1.0f, OcrPreprocessMath.normalizeRecChannel(255), 1e-6f)
        assertEquals(0.0f, OcrPreprocessMath.normalizeRecChannel(127), 0.008f)
    }

    @Test
    fun detResizePlanScalesWithoutUpscaleAndAligns32() {
        val large = OcrPreprocessMath.detResizePlan(4000, 3000, 2048)
        assertEquals(2048, large.width)
        assertEquals(1536, large.height)

        val noUpscale = OcrPreprocessMath.detResizePlan(1024, 768, 2048)
        assertEquals(1024, noUpscale.width)
        assertEquals(768, noUpscale.height)

        // 50 / 32 = 1.5625 → ближайшее кратное 64 (как round в PaddleOCR).
        val rounded = OcrPreprocessMath.detResizePlan(50, 50, 2048)
        assertEquals(64, rounded.width)
        assertEquals(64, rounded.height)

        val narrow = OcrPreprocessMath.detResizePlan(20, 4000, 640)
        assertEquals(32, narrow.width)
        assertEquals(640, narrow.height)

        val odd = OcrPreprocessMath.detResizePlan(5000, 3000, 2048)
        assertEquals(2048, odd.width)
        // 3000 * 0.4096 = 1228.8 → 1228.8 / 32 = 38.4 → 38 * 32 = 1216.
        assertEquals(1216, odd.height)
    }

    @Test
    fun roundToAlignMatchesPaddleOcr() {
        assertEquals(32, OcrPreprocessMath.roundToAlign(0.0, 32))
        assertEquals(32, OcrPreprocessMath.roundToAlign(-100.0, 32))
        assertEquals(32, OcrPreprocessMath.roundToAlign(16.0, 32))
        assertEquals(64, OcrPreprocessMath.roundToAlign(48.0, 32))
        assertEquals(240, OcrPreprocessMath.roundToAlign(240.0, 8))
    }

    @Test
    fun computeInSampleSizeKeepsWorkingSideWithinLimit() {
        assertEquals(1, OcrPreprocessMath.computeInSampleSize(4096, 3000, 4096))
        assertEquals(2, OcrPreprocessMath.computeInSampleSize(4097, 10, 4096))
        assertEquals(2, OcrPreprocessMath.computeInSampleSize(8000, 6000, 4096))
        assertEquals(4, OcrPreprocessMath.computeInSampleSize(16000, 100, 4096))
        assertEquals(1, OcrPreprocessMath.computeInSampleSize(100, 100, 4096))
        assertEquals(1, OcrPreprocessMath.computeInSampleSize(0, 100, 4096))
        assertEquals(1, OcrPreprocessMath.computeInSampleSize(-5, 100, 4096))
    }

    @Test
    fun recInputSizeUsesHeight48DynamicWidthAndClamps() {
        val aspect5 = OcrPreprocessMath.recInputSize(100.0, 20.0)
        assertEquals(240, aspect5.width)
        assertEquals(48, aspect5.height)

        val square = OcrPreprocessMath.recInputSize(50.0, 50.0)
        assertEquals(48, square.width)
        assertEquals(48, square.height)

        val tiny = OcrPreprocessMath.recInputSize(1.0, 10.0)
        assertEquals(32, tiny.width)
        assertEquals(48, tiny.height)

        val huge = OcrPreprocessMath.recInputSize(1000.0, 10.0)
        assertEquals(960, huge.width)
        assertEquals(48, huge.height)

        val fixed = OcrPreprocessMath.recInputSize(100.0, 20.0, fixedWidth = 320, fixedHeight = 48)
        assertEquals(320, fixed.width)
        assertEquals(48, fixed.height)

        val fixedHeight = OcrPreprocessMath.recInputSize(100.0, 20.0, fixedWidth = 320, fixedHeight = 64)
        assertEquals(320, fixedHeight.width)
        assertEquals(64, fixedHeight.height)

        val heightOnly = OcrPreprocessMath.recInputSize(100.0, 20.0, fixedWidth = null, fixedHeight = 64)
        assertEquals(320, heightOnly.width)
        assertEquals(64, heightOnly.height)

        val aligned = OcrPreprocessMath.recInputSize(101.0, 20.0)
        assertEquals(240, aligned.width)
    }

    @Test
    fun recCropPlanRotatesVerticalLines() {
        val horizontal = OcrPreprocessMath.recCropPlan(200.0, 40.0)
        assertFalse(horizontal.vertical)
        assertEquals(240, horizontal.width)
        assertEquals(48, horizontal.height)

        val vertical = OcrPreprocessMath.recCropPlan(30.0, 100.0)
        assertTrue(vertical.vertical)
        // После поворота: ширина строки 100, высота 30 → 48 * 100 / 30 = 160.
        assertEquals(160, vertical.width)
        assertEquals(48, vertical.height)

        val belowThreshold = OcrPreprocessMath.recCropPlan(100.0, 149.0)
        assertFalse(belowThreshold.vertical)
        val atThreshold = OcrPreprocessMath.recCropPlan(100.0, 150.0)
        assertTrue(atThreshold.vertical)
        assertEquals(72, atThreshold.width)
    }

    @Test
    fun fixedDimensionReadsOnlyPositiveShapeValues() {
        assertNull(OcrPreprocessMath.recFixedWidth(longArrayOf(1, 3, 48, -1)))
        assertEquals(48, OcrPreprocessMath.recFixedHeight(longArrayOf(1, 3, 48, -1)))
        assertEquals(320, OcrPreprocessMath.recFixedWidth(longArrayOf(1, 3, -1, 320)))
        assertNull(OcrPreprocessMath.recFixedHeight(longArrayOf(1, 3, -1, 320)))
        assertNull(OcrPreprocessMath.fixedDimension(null, 2))
        assertNull(OcrPreprocessMath.fixedDimension(longArrayOf(1, 3), 2))
        assertNull(OcrPreprocessMath.fixedDimension(longArrayOf(1, 3, 0, 5), 2))

        assertEquals(Size2(192, 48), OcrPreprocessMath.clsFixedSize(longArrayOf(1, 3, -1, -1)))
        assertEquals(Size2(256, 64), OcrPreprocessMath.clsFixedSize(longArrayOf(1, 3, 64, 256)))
        assertNull(OcrPreprocessMath.detFixedSize(longArrayOf(1, 3, -1, -1)))
        assertEquals(Size2(960, 640), OcrPreprocessMath.detFixedSize(longArrayOf(1, 3, 640, 960)))
    }

    @Test
    fun defaultNumThreadsCapsAtFour() {
        assertEquals(1, OcrPreprocessMath.defaultNumThreads(1))
        assertEquals(2, OcrPreprocessMath.defaultNumThreads(2))
        assertEquals(4, OcrPreprocessMath.defaultNumThreads(4))
        assertEquals(4, OcrPreprocessMath.defaultNumThreads(8))
        assertEquals(1, OcrPreprocessMath.defaultNumThreads(0))
        assertEquals(1, OcrPreprocessMath.defaultNumThreads(-3))
    }
}
