package com.thodstein.omniforge.ocr

import java.util.Locale
import kotlin.math.abs
import kotlin.math.pow

/** Распознанный блок строки: текст, уверенность и бокс в координатах исходного изображения. */
data class OcrBlock(
    val text: String,
    val score: Double,
    val box: OcrQuad,
)

/** Результат распознавания изображения (контракт MethodChannel `recognize`). */
data class OcrResult(
    val width: Int,
    val height: Int,
    val durationMs: Long,
    val blocks: List<OcrBlock>,
) {
    /** 100 — найден хотя бы один блок; 101 — текст не найден (не ошибка). */
    val code: Int get() = if (blocks.isEmpty()) 101 else 100
}

/**
 * Чистая сериализация результата OCR в JSON без org.json (проверяется JVM-тестами):
 * `{"code":100|101,"width":Int,"height":Int,"durationMs":Int,"blocks":[{"text":"...","score":Double,"box":[[x,y]×4]}]}`.
 */
object OcrJson {
    fun encode(result: OcrResult): String {
        val out = StringBuilder(160 + result.blocks.size * 160)
        out.append('{')
        out.append("\"code\":").append(result.code).append(',')
        out.append("\"width\":").append(result.width).append(',')
        out.append("\"height\":").append(result.height).append(',')
        out.append("\"durationMs\":").append(result.durationMs).append(',')
        out.append("\"blocks\":[")
        for ((index, block) in result.blocks.withIndex()) {
            if (index > 0) out.append(',')
            out.append("{\"text\":\"")
            appendEscaped(out, block.text)
            out.append("\",\"score\":")
            out.append(formatFixed(block.score, 4))
            out.append(",\"box\":[")
            for ((pointIndex, point) in block.box.points.withIndex()) {
                if (pointIndex > 0) out.append(',')
                out.append('[')
                out.append(formatFixed(point.x, 1))
                out.append(',')
                out.append(formatFixed(point.y, 1))
                out.append(']')
            }
            out.append("]}")
        }
        out.append("]}")
        return out.toString()
    }

    /** Экранирование строки по правилам JSON (кириллица остаётся как есть, UTF-8). */
    fun escapeJson(text: String): String {
        val out = StringBuilder(text.length + 8)
        appendEscaped(out, text)
        return out.toString()
    }

    private fun appendEscaped(
        out: StringBuilder,
        text: String,
    ) {
        for (ch in text) {
            when (ch) {
                '"' -> out.append("\\\"")
                '\\' -> out.append("\\\\")
                '\b' -> out.append("\\b")
                '\u000C' -> out.append("\\f")
                '\n' -> out.append("\\n")
                '\r' -> out.append("\\r")
                '\t' -> out.append("\\t")
                else ->
                    if (ch.code < 0x20) {
                        out.append(String.format(Locale.ROOT, "\\u%04x", ch.code))
                    } else {
                        out.append(ch)
                    }
            }
        }
    }

    private fun formatFixed(
        value: Double,
        decimals: Int,
    ): String {
        if (!value.isFinite()) return formatZero(decimals)
        val threshold = 0.5 * 10.0.pow(-decimals)
        val normalized = if (abs(value) < threshold) 0.0 else value
        return String.format(Locale.US, "%.${decimals}f", normalized)
    }

    private fun formatZero(decimals: Int): String = if (decimals <= 0) "0" else "0." + "0".repeat(decimals)
}
