package com.thodstein.omniforge.ocr

import kotlin.math.max
import kotlin.math.min

/** Размеры в пикселях. */
data class Size2(
    val width: Int,
    val height: Int,
)

/** Размер входа детектора (кратен 32). */
data class DetResizePlan(
    val width: Int,
    val height: Int,
)

/** Размер входа распознавателя строк (высота 48, ширина динамическая/фиксированная). */
data class RecInputPlan(
    val width: Int,
    val height: Int,
)

/** План вырезки строки: нужно ли повернуть вертикальную строку и итоговый размер входа rec-модели. */
data class RecCropPlan(
    val vertical: Boolean,
    val width: Int,
    val height: Int,
)

/**
 * Чистая математика препроцессинга OCR (без Android Graphics):
 * размеры ресайза детектора/распознавателя, учёт динамических/фиксированных входов ONNX,
 * нормировка пикселей как в PaddleOCR (BGR-порядок каналов).
 */
object OcrPreprocessMath {
    // --- Детектор (DBNet, PP-OCRv4): ImageNet-нормировка в BGR-порядке (как PaddleOCR NormalizeImage). ---
    const val DET_MEAN_B = 0.485
    const val DET_MEAN_G = 0.456
    const val DET_MEAN_R = 0.406
    const val DET_STD_B = 0.229
    const val DET_STD_G = 0.224
    const val DET_STD_R = 0.225
    const val DET_ALIGN = 32
    const val DET_MIN_SIDE = 32

    // --- Параметры распознавания по умолчанию и допустимые диапазоны. ---
    const val DEFAULT_MAX_SIDE_LEN = 2048
    const val MIN_MAX_SIDE_LEN = 640
    const val MAX_MAX_SIDE_LEN = 4096
    const val DEFAULT_BOX_THRESH = 0.3
    const val DEFAULT_BOX_SCORE_THRESH = 0.5
    const val DEFAULT_UNCLIP_RATIO = 1.6
    const val MIN_COMPONENT_AREA = 9
    const val MIN_RECT_SIDE = 3.0
    const val MIN_CROP_SIDE = 6.0
    const val MAX_DETECTIONS = 300
    const val MIN_NUM_THREADS = 1
    const val MAX_NUM_THREADS = 16
    const val DEFAULT_NUM_THREADS_CAP = 4

    // --- Распознаватель строк (SVTR/LCNet PP-OCR rec). ---
    const val REC_HEIGHT = 48
    const val REC_MIN_WIDTH = 32
    const val REC_MAX_WIDTH = 960
    const val REC_WIDTH_ALIGN = 8

    /** Вертикальная строка поворачивается на 90° (как np.rot90 в PaddleOCR) при h/w >= 1.5. */
    const val VERTICAL_ASPECT_RATIO = 1.5

    // --- Классификатор ориентации 0°/180° (PP-OCR cls). ---
    const val CLS_WIDTH = 192
    const val CLS_HEIGHT = 48

    /** Ограничение декодируемого рабочего растра (память Android): максимум стороны 4096 пикс. */
    const val MAX_WORKING_SIDE = 4096

    /**
     * Нормировка канала детектора: `(value / 255 - mean) / std`.
     * [channelIndex]: 0 = B (mean 0.485/std 0.229), 1 = G (0.456/0.224), 2 = R (0.406/0.225)
     * — именно такой порядок получается в PaddleOCR при DecodeImage(BGR) + NormalizeImage.
     */
    fun normalizeDetChannel(
        channelValue: Int,
        channelIndex: Int,
    ): Float {
        val mean =
            when (channelIndex) {
                0 -> DET_MEAN_B
                1 -> DET_MEAN_G
                2 -> DET_MEAN_R
                else -> throw IllegalArgumentException("Индекс канала детектора должен быть 0..2 (B, G, R)")
            }
        val std =
            when (channelIndex) {
                0 -> DET_STD_B
                1 -> DET_STD_G
                else -> DET_STD_R
            }
        return ((channelValue / 255.0 - mean) / std).toFloat()
    }

    /** Нормировка rec/cls: `(value / 255 - 0.5) / 0.5` (PaddleOCR, каналы BGR). */
    fun normalizeRecChannel(channelValue: Int): Float = ((channelValue / 255.0 - 0.5) / 0.5).toFloat()

    /** Округление к ближайшему кратному [align] с минимумом [align] (PaddleOCR: round(v/32)*32). */
    fun roundToAlign(
        value: Double,
        align: Int,
    ): Int {
        require(align > 0) { "align должен быть положительным" }
        if (!value.isFinite() || value <= 0.0) return align
        val units = (value / align + 0.5).toInt()
        return max(align, units * align)
    }

    /**
     * Размер входа детектора: `ratio = min(maxSideLen / max(w, h), 1.0)` (без апскейла),
     * стороны округляются к кратному 32 и ограничены снизу 32.
     */
    fun detResizePlan(
        sourceWidth: Int,
        sourceHeight: Int,
        maxSideLen: Int,
    ): DetResizePlan {
        require(sourceWidth > 0 && sourceHeight > 0) { "Размеры изображения должны быть положительными" }
        require(maxSideLen > 0) { "maxSideLen должен быть положительным" }
        val ratio = min(1.0, maxSideLen.toDouble() / max(sourceWidth, sourceHeight).toDouble())
        return DetResizePlan(
            width = roundToAlign(sourceWidth * ratio, DET_ALIGN),
            height = roundToAlign(sourceHeight * ratio, DET_ALIGN),
        )
    }

    /**
     * Подбор inSampleSize (степень двойки) для BitmapFactory, чтобы после декодирования
     * максимальная сторона не превышала [maxSide]. Координаты пересчитываются обратно
     * через исходные размеры (см. OcrGeometry.transformQuad).
     */
    fun computeInSampleSize(
        rawWidth: Int,
        rawHeight: Int,
        maxSide: Int = MAX_WORKING_SIDE,
    ): Int {
        require(maxSide > 0) { "maxSide должен быть положительным" }
        if (rawWidth <= 0 || rawHeight <= 0) return 1
        var sample = 1
        val longest = max(rawWidth, rawHeight)
        while (longest / sample > maxSide) sample *= 2
        return sample
    }

    /**
     * Размер входа rec-модели: высота 48 (или фиксированная из модели), ширина
     * `round(48 * w/h)` с выравниванием к 8 и ограничением [32, 960].
     * Если модель требует фиксированную ширину/высоту (`session.inputInfo`), они имеют приоритет.
     */
    fun recInputSize(
        cropWidth: Double,
        cropHeight: Double,
        fixedWidth: Int? = null,
        fixedHeight: Int? = null,
    ): RecInputPlan {
        require(cropWidth > 0.0 && cropHeight > 0.0) { "Размеры строки должны быть положительными" }
        val height = if (fixedHeight != null && fixedHeight > 0) fixedHeight else REC_HEIGHT
        if (fixedWidth != null && fixedWidth > 0) return RecInputPlan(fixedWidth, height)
        val rawWidth = height * (cropWidth / cropHeight)
        val aligned = roundToAlign(rawWidth, REC_WIDTH_ALIGN)
        val width = aligned.coerceIn(REC_MIN_WIDTH, REC_MAX_WIDTH)
        return RecInputPlan(width, height)
    }

    /** Проверка вертикальности строки: h/w >= 1.5 (порог поворота как в PaddleOCR). */
    fun isVerticalAspect(
        width: Double,
        height: Double,
    ): Boolean = width > 0.0 && height >= width * VERTICAL_ASPECT_RATIO

    /**
     * План распознавания строки: для вертикальной строки (cropHeight >= 1.5 * cropWidth)
     * она поворачивается на 90° против часовой стрелки, поэтому соотношение сторон меняется
     * на cropHeight / cropWidth.
     */
    fun recCropPlan(
        cropWidth: Double,
        cropHeight: Double,
        fixedWidth: Int? = null,
        fixedHeight: Int? = null,
    ): RecCropPlan {
        require(cropWidth > 0.0 && cropHeight > 0.0) { "Размеры строки должны быть положительными" }
        val vertical = isVerticalAspect(cropWidth, cropHeight)
        val aspectWidth = if (vertical) cropHeight else cropWidth
        val aspectHeight = if (vertical) cropWidth else cropHeight
        val input = recInputSize(aspectWidth, aspectHeight, fixedWidth, fixedHeight)
        return RecCropPlan(vertical = vertical, width = input.width, height = input.height)
    }

    /** Положительная размерность тензора по индексу (null для динамической оси -1). */
    fun fixedDimension(
        shape: LongArray?,
        index: Int,
    ): Int? {
        if (shape == null || index !in shape.indices) return null
        val value = shape[index]
        return if (value in 1..Int.MAX_VALUE.toLong()) value.toInt() else null
    }

    /** Фиксированная ширина rec-модели (ось W входа [N,3,H,W]), либо null для динамической. */
    fun recFixedWidth(shape: LongArray?): Int? = fixedDimension(shape, 3)

    /** Фиксированная высота rec-модели (ось H входа [N,3,H,W]), либо null для динамической. */
    fun recFixedHeight(shape: LongArray?): Int? = fixedDimension(shape, 2)

    /** Размер входа классификатора: из фиксированной формы модели либо 192×48 по умолчанию. */
    fun clsFixedSize(shape: LongArray?): Size2 =
        Size2(
            width = fixedDimension(shape, 3) ?: CLS_WIDTH,
            height = fixedDimension(shape, 2) ?: CLS_HEIGHT,
        )

    /** Фиксированный H×W детектора, если модель не динамическая; иначе null. */
    fun detFixedSize(shape: LongArray?): Size2? {
        val height = fixedDimension(shape, 2) ?: return null
        val width = fixedDimension(shape, 3) ?: return null
        return Size2(width = width, height = height)
    }

    /** Число intra-op потоков по умолчанию: min(4, число ядер). */
    fun defaultNumThreads(cores: Int): Int = max(MIN_NUM_THREADS, min(DEFAULT_NUM_THREADS_CAP, cores))
}
