package com.thodstein.omniforge.pdf

import kotlin.math.roundToInt

/** Вспомогательные расчёты для рекомпрессии изображений PDF (чистые функции). */
object PdfImageMath {
    /** Яркость ARGB-пикселя (0..255), формула BT.601 в целочисленной арифметике. */
    fun luma(argb: Int): Int {
        val r = (argb shr 16) and 0xFF
        val g = (argb shr 8) and 0xFF
        val b = argb and 0xFF
        return (77 * r + 150 * g + 29 * b) shr 8
    }

    /** Порог Оцу по гистограмме яркости (256 корзин). */
    fun otsuThreshold(histogram: IntArray): Int {
        require(histogram.size == 256) { "Гистограмма яркости должна содержать 256 корзин" }
        var total = 0
        for (count in histogram) total += count
        if (total <= 0) return 128
        var sum = 0.0
        for (i in 0..255) sum += i.toDouble() * histogram[i]
        var sumBack = 0.0
        var weightBack = 0
        var bestVariance = -1.0
        var bestThreshold = 128
        for (t in 0..255) {
            weightBack += histogram[t]
            if (weightBack == 0) continue
            val weightFore = total - weightBack
            if (weightFore == 0) break
            sumBack += t.toDouble() * histogram[t]
            val meanBack = sumBack / weightBack
            val meanFore = (sum - sumBack) / weightFore
            val diff = meanBack - meanFore
            val variance = weightBack.toDouble() * weightFore * diff * diff
            if (variance > bestVariance) {
                bestVariance = variance
                bestThreshold = t
            }
        }
        return bestThreshold
    }

    /** Эффективное разрешение изображения (DPI) по размещённому на странице размеру в пунктах. */
    fun effectiveDpi(
        pixelWidth: Int,
        pixelHeight: Int,
        drawnWidthPt: Double,
        drawnHeightPt: Double,
    ): Double {
        val byWidth = if (drawnWidthPt > 0.0) pixelWidth * 72.0 / drawnWidthPt else 0.0
        val byHeight = if (drawnHeightPt > 0.0) pixelHeight * 72.0 / drawnHeightPt else 0.0
        return maxOf(byWidth, byHeight)
    }

    /** Размеры изображения после пропорционального понижения разрешения до целевого DPI. */
    fun scaledImageSize(
        pixelWidth: Int,
        pixelHeight: Int,
        effectiveDpi: Double,
        targetDpi: Int,
    ): Pair<Int, Int> {
        if (pixelWidth <= 0 || pixelHeight <= 0) {
            return pixelWidth.coerceAtLeast(1) to pixelHeight.coerceAtLeast(1)
        }
        if (effectiveDpi <= targetDpi || effectiveDpi <= 0.0) return pixelWidth to pixelHeight
        val scale = (targetDpi / effectiveDpi).coerceIn(0.05, 1.0)
        val width = maxOf(1, (pixelWidth * scale).roundToInt())
        val height = maxOf(1, (pixelHeight * scale).roundToInt())
        return width to height
    }
}
