package com.thodstein.omniforge

/**
 * Минимальный JSON-кодек без зависимостей от `org.json`/Android API.
 *
 * В JVM-юнит-тестах Android-классы (`org.json` и др.) являются заглушками,
 * поэтому парсинг и сериализация ответов Dart-мостов вынесены в чистый
 * Kotlin-код и покрываются обычными JUnit-тестами.
 *
 * Строки экранируются по RFC 8259; не-ASCII символы (включая кириллицу)
 * остаются в UTF-8 как есть. Парсер строгий: отвергает незавершённые
 * конструкции, недопустимые escape-последовательности, управляющие символы
 * внутри строк, числа с ведущими нулями, «висящие» запятые и лишние символы
 * после корневого значения; глубина вложенности ограничена [MAX_DEPTH].
 */
object MiniJson {
    class JsonException(
        message: String,
    ) : Exception(message)

    private const val MAX_DEPTH = 64

    fun escape(value: String): String {
        val out = StringBuilder(value.length + 8)
        appendEscaped(out, value)
        return out.toString()
    }

    fun quote(value: String): String =
        buildString(value.length + 2) {
            append('"')
            appendEscaped(this, value)
            append('"')
        }

    fun stringify(value: Any?): String {
        val out = StringBuilder()
        writeValue(out, value, 0)
        return out.toString()
    }

    fun parse(text: String): Any? {
        val parser = Parser(text)
        val value = parser.parseValue(0)
        parser.skipWhitespace()
        if (!parser.atEnd()) {
            throw JsonException("Лишние символы в JSON на позиции ${parser.position}")
        }
        return value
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
                        out.append("\\u")
                        out.append(ch.code.toString(16).padStart(4, '0'))
                    } else {
                        out.append(ch)
                    }
            }
        }
    }

    private fun writeValue(
        out: StringBuilder,
        value: Any?,
        depth: Int,
    ) {
        if (depth > MAX_DEPTH) {
            throw JsonException("Слишком глубокая вложенность JSON при сериализации")
        }
        when (value) {
            null -> out.append("null")
            is String -> {
                out.append('"')
                appendEscaped(out, value)
                out.append('"')
            }
            is Boolean -> out.append(if (value) "true" else "false")
            is Int, is Long, is Short, is Byte -> out.append(value.toString())
            is Double -> out.append(formatDouble(value))
            is Float -> out.append(formatDouble(value.toDouble()))
            is Map<*, *> -> {
                out.append('{')
                var first = true
                for ((key, item) in value) {
                    if (!first) out.append(',')
                    first = false
                    out.append('"')
                    appendEscaped(out, key?.toString() ?: "null")
                    out.append("\":")
                    writeValue(out, item, depth + 1)
                }
                out.append('}')
            }
            is Iterable<*> -> {
                out.append('[')
                var first = true
                for (item in value) {
                    if (!first) out.append(',')
                    first = false
                    writeValue(out, item, depth + 1)
                }
                out.append(']')
            }
            is Array<*> -> {
                out.append('[')
                var first = true
                for (item in value) {
                    if (!first) out.append(',')
                    first = false
                    writeValue(out, item, depth + 1)
                }
                out.append(']')
            }
            else -> {
                out.append('"')
                appendEscaped(out, value.toString())
                out.append('"')
            }
        }
    }

    private fun formatDouble(value: Double): String = if (value.isFinite()) value.toString() else "null"

    private class Parser(
        private val text: String,
    ) {
        var position: Int = 0
            private set

        fun atEnd(): Boolean = position >= text.length

        fun skipWhitespace() {
            while (position < text.length) {
                val ch = text[position]
                if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') {
                    position++
                } else {
                    break
                }
            }
        }

        fun parseValue(depth: Int): Any? {
            if (depth > MAX_DEPTH) {
                throw JsonException("Слишком глубокая вложенность JSON")
            }
            skipWhitespace()
            if (atEnd()) {
                throw JsonException("Неожиданный конец JSON")
            }
            return when (val ch = text[position]) {
                '{' -> parseObject(depth)
                '[' -> parseArray(depth)
                '"' -> parseString()
                't' -> {
                    expectLiteral("true")
                    true
                }
                'f' -> {
                    expectLiteral("false")
                    false
                }
                'n' -> {
                    expectLiteral("null")
                    null
                }
                else -> {
                    if (ch == '-' || ch in '0'..'9') {
                        parseNumber()
                    } else {
                        throw JsonException("Неожиданный символ '$ch' на позиции $position")
                    }
                }
            }
        }

        private fun parseObject(depth: Int): Map<String, Any?> {
            position++ // '{'
            val map = LinkedHashMap<String, Any?>()
            skipWhitespace()
            if (peek() == '}') {
                position++
                return map
            }
            while (true) {
                skipWhitespace()
                if (peek() != '"') {
                    throw JsonException("Ожидался ключ объекта на позиции $position")
                }
                val key = parseString()
                skipWhitespace()
                if (peek() != ':') {
                    throw JsonException("Ожидалось ':' на позиции $position")
                }
                position++
                map[key] = parseValue(depth + 1)
                skipWhitespace()
                when (val ch = peek()) {
                    ',' -> position++
                    '}' -> {
                        position++
                        return map
                    }
                    else -> throw JsonException("Ожидалась ',' или '}' на позиции $position, получено '$ch'")
                }
            }
        }

        private fun parseArray(depth: Int): List<Any?> {
            position++ // '['
            val items = ArrayList<Any?>()
            skipWhitespace()
            if (peek() == ']') {
                position++
                return items
            }
            while (true) {
                items.add(parseValue(depth + 1))
                skipWhitespace()
                when (val ch = peek()) {
                    ',' -> position++
                    ']' -> {
                        position++
                        return items
                    }
                    else -> throw JsonException("Ожидалась ',' или ']' на позиции $position, получено '$ch'")
                }
            }
        }

        private fun parseString(): String {
            position++ // '"'
            val out = StringBuilder()
            while (true) {
                if (atEnd()) {
                    throw JsonException("Незавершённая строка JSON")
                }
                val ch = text[position++]
                when (ch) {
                    '"' -> return out.toString()
                    '\\' -> {
                        if (atEnd()) {
                            throw JsonException("Незавершённая escape-последовательность JSON")
                        }
                        when (val escaped = text[position++]) {
                            '"' -> out.append('"')
                            '\\' -> out.append('\\')
                            '/' -> out.append('/')
                            'b' -> out.append('\b')
                            'f' -> out.append('\u000C')
                            'n' -> out.append('\n')
                            'r' -> out.append('\r')
                            't' -> out.append('\t')
                            'u' -> out.append(parseUnicodeEscape())
                            else ->
                                throw JsonException(
                                    "Неизвестная escape-последовательность '\\$escaped' на позиции ${position - 1}",
                                )
                        }
                    }
                    else -> {
                        if (ch.code < 0x20) {
                            throw JsonException(
                                "Недопустимый управляющий символ в строке JSON на позиции ${position - 1}",
                            )
                        }
                        out.append(ch)
                    }
                }
            }
        }

        private fun parseUnicodeEscape(): Char {
            if (position + 4 > text.length) {
                throw JsonException("Незавершённая \\u-последовательность JSON")
            }
            var value = 0
            for (offset in 0 until 4) {
                val digit = text[position + offset]
                val numeric =
                    when (digit) {
                        in '0'..'9' -> digit - '0'
                        in 'a'..'f' -> digit - 'a' + 10
                        in 'A'..'F' -> digit - 'A' + 10
                        else ->
                            throw JsonException(
                                "Некорректная \\u-последовательность JSON на позиции ${position + offset}",
                            )
                    }
                value = (value shl 4) or numeric
            }
            position += 4
            return value.toChar()
        }

        private fun parseNumber(): Any {
            val start = position
            if (peek() == '-') position++
            if (atEnd()) {
                throw JsonException("Незавершённое число JSON")
            }
            when (val first = text[position]) {
                '0' -> position++
                in '1'..'9' -> {
                    position++
                    while (!atEnd() && text[position] in '0'..'9') position++
                }
                else -> throw JsonException("Некорректное число JSON на позиции $position: '$first'")
            }
            var isInteger = true
            if (!atEnd() && text[position] == '.') {
                isInteger = false
                position++
                val fractionStart = position
                while (!atEnd() && text[position] in '0'..'9') position++
                if (position == fractionStart) {
                    throw JsonException("Ожидались цифры дробной части числа JSON на позиции $position")
                }
            }
            if (!atEnd() && (text[position] == 'e' || text[position] == 'E')) {
                isInteger = false
                position++
                if (!atEnd() && (text[position] == '+' || text[position] == '-')) position++
                val exponentStart = position
                while (!atEnd() && text[position] in '0'..'9') position++
                if (position == exponentStart) {
                    throw JsonException("Ожидались цифры экспоненты числа JSON на позиции $position")
                }
            }
            val raw = text.substring(start, position)
            if (isInteger) {
                raw.toLongOrNull()?.let { return it }
            }
            val doubleValue = raw.toDoubleOrNull() ?: throw JsonException("Некорректное число JSON: $raw")
            if (!doubleValue.isFinite()) {
                throw JsonException("Число JSON вне допустимого диапазона: $raw")
            }
            return doubleValue
        }

        private fun expectLiteral(literal: String) {
            if (!text.startsWith(literal, position)) {
                throw JsonException("Ожидалось '$literal' на позиции $position")
            }
            position += literal.length
        }

        private fun peek(): Char = if (position < text.length) text[position] else '\u0000'
    }
}
