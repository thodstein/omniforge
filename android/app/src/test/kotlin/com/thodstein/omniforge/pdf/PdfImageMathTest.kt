package com.thodstein.omniforge.pdf

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class PdfImageMathTest {
    @Test
    fun lumaMatchesBt601() {
        assertEquals(255, PdfImageMath.luma(0xFFFFFFFF.toInt()))
        assertEquals(0, PdfImageMath.luma(0xFF000000.toInt()))
        assertEquals(76, PdfImageMath.luma(0xFFFF0000.toInt()))
        assertEquals(149, PdfImageMath.luma(0xFF00FF00.toInt()))
        assertEquals(28, PdfImageMath.luma(0xFF0000FF.toInt()))
    }

    @Test
    fun otsuThresholdSeparatesBimodalHistogram() {
        val histogram = IntArray(256)
        histogram[20] = 100
        histogram[220] = 100
        val threshold = PdfImageMath.otsuThreshold(histogram)
        assertTrue("Порог $threshold должен отделять тёмные пиксели от светлых", threshold in 20..219)
        assertEquals(128, PdfImageMath.otsuThreshold(IntArray(256)))
        val uniform = IntArray(256)
        uniform[128] = 1000
        assertEquals(128, PdfImageMath.otsuThreshold(uniform))
        val allWhite = IntArray(256)
        allWhite[255] = 1000
        assertEquals(128, PdfImageMath.otsuThreshold(allWhite))
    }

    @Test
    fun effectiveDpiUsesDrawnSizeInPoints() {
        val dpi = PdfImageMath.effectiveDpi(2480, 3508, 595.28, 841.89)
        assertTrue("Ожидалось ~300 DPI, получено $dpi", abs(dpi - 300.0) < 1.0)
        assertEquals(0.0, PdfImageMath.effectiveDpi(100, 100, 0.0, 0.0), 0.0)
    }

    @Test
    fun scaledImageSizeDownscalesProportionally() {
        val scaled = PdfImageMath.scaledImageSize(2480, 3508, 300.0, 150)
        assertEquals(1240, scaled.first)
        assertEquals(1754, scaled.second)
        val unchanged = PdfImageMath.scaledImageSize(1000, 800, 100.0, 150)
        assertEquals(1000, unchanged.first)
        assertEquals(800, unchanged.second)
        val tiny = PdfImageMath.scaledImageSize(10, 10, 10000.0, 24)
        assertTrue(tiny.first >= 1 && tiny.second >= 1)
    }
}
