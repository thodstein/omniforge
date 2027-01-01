package com.thodstein.omniforge.image

import org.junit.Assert.assertEquals
import org.junit.Test

class ImageDecodeMathTest {
    @Test
    fun unlimitedDecodeKeepsFullResolution() {
        // Операции без явного лимита (convert/crop/rotate/strip/stitch) декодируют
        // исходник в полном разрешении: inSampleSize = 1.
        assertEquals(1, ImageDecodeMath.sampleSizeForMaxLongSide(8000, 6000, 0))
        assertEquals(1, ImageDecodeMath.sampleSizeForMaxLongSide(8000, 6000, -1))
        assertEquals(1, ImageDecodeMath.sampleSizeForMaxLongSide(0, 6000, 4096))
        assertEquals(1, ImageDecodeMath.sampleSizeForMaxLongSide(8000, 0, 4096))
    }

    @Test
    fun maxLongSideCapsUsePowerOfTwoSamples() {
        assertEquals(1, ImageDecodeMath.sampleSizeForMaxLongSide(1000, 1000, 4096))
        assertEquals(2, ImageDecodeMath.sampleSizeForMaxLongSide(8000, 6000, 4096))
        assertEquals(4, ImageDecodeMath.sampleSizeForMaxLongSide(8000, 6000, 3200))
        // Контактный лист с плиткой 240 px: лимит 2×240 = 480 px по длинной стороне.
        assertEquals(32, ImageDecodeMath.sampleSizeForMaxLongSide(8000, 6000, 240 * 2))
        assertEquals(1, ImageDecodeMath.sampleSizeForMaxLongSide(400, 300, 480))
    }

    @Test
    fun targetSampleNeverUndershootsRequestedOutput() {
        // Без уменьшения — полное разрешение.
        assertEquals(1, ImageDecodeMath.sampleSizeForTarget(8000, 6000, 8000, 6000))
        // Увеличение/цель больше исходника тоже требует полного декода.
        assertEquals(1, ImageDecodeMath.sampleSizeForTarget(8000, 6000, 10000, 7500))
        assertEquals(1, ImageDecodeMath.sampleSizeForTarget(0, 6000, 100, 100))

        assertEquals(2, ImageDecodeMath.sampleSizeForTarget(8000, 6000, 4000, 3000))
        assertEquals(4, ImageDecodeMath.sampleSizeForTarget(8000, 6000, 2000, 1500))
        assertEquals(16, ImageDecodeMath.sampleSizeForTarget(8000, 6000, 500, 375))
        // 8000/16 = 500 < 501 — шаг 16 недопустим, остаётся 8.
        assertEquals(8, ImageDecodeMath.sampleSizeForTarget(8000, 6000, 501, 375))
        // Неровные размеры: 8001/16 = 500 >= 500, 6000/16 = 375 >= 375.
        assertEquals(16, ImageDecodeMath.sampleSizeForTarget(8001, 6000, 500, 375))
    }
}
