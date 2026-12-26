package com.thodstein.omniforge.ocr

import kotlin.math.exp

/** Результат CTC greedy-декодирования одной строки. */
data class CtcDecodeResult(
    val text: String,
    val score: Double,
    val tokenCount: Int,
)

/**
 * Чистый CTC greedy-декодер для rec-моделей PP-OCR (выход `[T, C]`).
 *
 * Индекс 0 — blank. Индексы 1..tokens.size соответствуют строкам словаря.
 * Если классов больше, чем tokens.size + 1 (PaddleOCR `use_space_char=True` добавляет
 * пробел в конец алфавита; у наших моделей C = словарь + 2), лишние классы трактуются
 * как пробел. Повторы схлопываются по стандартному правилу CTC (blank разделяет
 * одинаковые символы), score — средняя вероятность (softmax) выбранных не-blank шагов.
 */
object CtcDecoder {
    const val BLANK_INDEX = 0

    /**
     * @param values плоский массив выхода rec-модели, построчно `steps * classes`.
     * @param outputIsProbability true — значения уже softmax-вероятности (выход Softmax);
     *   false — логиты, для score применяется softmax (argmax при этом не меняется).
     */
    fun decode(
        values: FloatArray,
        steps: Int,
        classes: Int,
        tokens: List<String>,
        outputIsProbability: Boolean,
    ): CtcDecodeResult {
        require(steps >= 0) { "Число шагов CTC должно быть неотрицательным" }
        require(classes >= 1) { "Число классов CTC должно быть положительным" }
        require(values.size >= steps * classes) { "Размер выхода rec-модели меньше steps*classes" }
        if (steps == 0) return CtcDecodeResult("", 0.0, 0)
        val text = StringBuilder()
        var scoreSum = 0.0
        var tokenCount = 0
        var previousIndex = -1
        for (step in 0 until steps) {
            val base = step * classes
            var bestIndex = 0
            var bestValue = values[base]
            for (classIndex in 1 until classes) {
                val value = values[base + classIndex]
                if (value > bestValue) {
                    bestValue = value
                    bestIndex = classIndex
                }
            }
            val probability =
                if (outputIsProbability) {
                    bestValue.toDouble().coerceIn(0.0, 1.0)
                } else {
                    var sum = 0.0
                    for (classIndex in 0 until classes) {
                        sum += exp((values[base + classIndex] - bestValue).toDouble())
                    }
                    if (sum > 0.0) 1.0 / sum else 0.0
                }
            if (bestIndex != previousIndex && bestIndex != BLANK_INDEX) {
                text.append(tokenFor(bestIndex, tokens))
                scoreSum += probability
                tokenCount++
            }
            previousIndex = bestIndex
        }
        val score = if (tokenCount > 0) scoreSum / tokenCount else 0.0
        return CtcDecodeResult(text.toString(), score, tokenCount)
    }

    /** Символ для индекса класса: 0 — blank, 1..tokens.size — словарь, дальше — пробел. */
    fun tokenFor(
        index: Int,
        tokens: List<String>,
    ): String {
        if (index <= BLANK_INDEX) return ""
        val tokenIndex = index - 1
        return if (tokenIndex < tokens.size) tokens[tokenIndex] else " "
    }

    /**
     * Проверяет, похож ли выход модели на softmax-вероятности (все значения в [0, 1],
     * суммы первых строк близки к 1). Иначе выход трактуется как логиты.
     */
    fun looksLikeSoftmax(
        values: FloatArray,
        steps: Int,
        classes: Int,
    ): Boolean {
        require(steps >= 0) { "Число шагов CTC должно быть неотрицательным" }
        require(classes >= 1) { "Число классов CTC должно быть положительным" }
        val total = steps * classes
        require(values.size >= total) { "Размер выхода rec-модели меньше steps*classes" }
        if (total == 0) return true
        var minValue = Float.POSITIVE_INFINITY
        var maxValue = Float.NEGATIVE_INFINITY
        for (i in 0 until total) {
            val value = values[i]
            if (!value.isFinite()) return false
            if (value < minValue) minValue = value
            if (value > maxValue) maxValue = value
        }
        if (minValue < -1e-4f || maxValue > 1.0001f) return false
        val rowsToCheck = minOf(steps, 8)
        for (step in 0 until rowsToCheck) {
            var sum = 0.0
            val base = step * classes
            for (classIndex in 0 until classes) {
                sum += values[base + classIndex].toDouble()
            }
            if (sum < 0.95 || sum > 1.05) return false
        }
        return true
    }
}
