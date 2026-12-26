package com.thodstein.omniforge.pdf

import java.math.BigDecimal
import java.math.RoundingMode

/**
 * Ручное кодирование JSON без внешних зависимостей (и без `org.json`, чтобы
 * хелперы можно было проверять JVM-тестами). Строки экранируются по RFC 8259,
 * не-ASCII символы (включая кириллицу) остаются в UTF-8 как есть.
 */
object PdfJson {
    fun quote(value: String): String {
        val out = StringBuilder(value.length + 2)
        out.append('"')
        for (ch in value) {
            when (ch) {
                '"' -> out.append("\\\"")
                '\\' -> out.append("\\\\")
                '\b' -> out.append("\\b")
                '\u000C' -> out.append("\\f")
                '\n' -> out.append("\\n")
                '\r' -> out.append("\\r")
                '\t' -> out.append("\\t")
                else -> {
                    if (ch < ' ') {
                        out.append("\\u")
                        out.append(ch.code.toString(16).padStart(4, '0'))
                    } else {
                        out.append(ch)
                    }
                }
            }
        }
        out.append('"')
        return out.toString()
    }

    fun number(
        value: Double,
        digits: Int = 2,
    ): String {
        if (!value.isFinite()) return "0"
        val scale = digits.coerceIn(0, 8)
        val rounded = BigDecimal.valueOf(value).setScale(scale, RoundingMode.HALF_UP)
        if (rounded.compareTo(BigDecimal.ZERO) == 0) return "0"
        return rounded.stripTrailingZeros().toPlainString()
    }

    fun numberOrNull(
        value: Double?,
        digits: Int = 2,
    ): String = if (value == null || !value.isFinite()) "null" else number(value, digits)

    fun stringOrNull(value: String?): String = if (value == null) "null" else quote(value)

    fun intOrNull(value: Int?): String = value?.toString() ?: "null"

    fun bool(value: Boolean): String = if (value) "true" else "false"

    fun array(items: Iterable<String>): String = items.joinToString(prefix = "[", postfix = "]", separator = ",")

    fun obj(fields: List<Pair<String, String>>): String =
        fields.joinToString(prefix = "{", postfix = "}", separator = ",") { (key, encodedValue) ->
            quote(key) + ":" + encodedValue
        }
}
