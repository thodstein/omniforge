package com.thodstein.omniforge

/**
 * Состояние уведомления фонового сервиса задач OmniForge.
 *
 * Чистая Kotlin-логика без обращений к Android API: нормализация строк,
 * ограничение длины, зажим прогресса в диапазон 0..100 и подстановка русских
 * значений по умолчанию. Покрывается JVM-тестами.
 */
data class NotificationState(
    val title: String,
    val text: String,
    val progress: Int?,
) {
    /** Прогресс не задан — уведомление без шкалы выполнения. */
    val indeterminate: Boolean
        get() = progress == null

    companion object {
        const val CHANNEL_ID = "omniforge_jobs"
        const val CHANNEL_NAME = "Задачи OmniForge"
        const val CHANNEL_DESCRIPTION = "Выполнение длительных задач OmniForge в фоне"
        const val NOTIFICATION_ID = 4201
        const val ACTION_START = "com.thodstein.omniforge.action.START"
        const val ACTION_UPDATE = "com.thodstein.omniforge.action.UPDATE"
        const val ACTION_STOP = "com.thodstein.omniforge.action.STOP"
        const val EXTRA_TITLE = "title"
        const val EXTRA_TEXT = "text"
        const val EXTRA_PROGRESS = "progress"
        const val DEFAULT_TITLE = "Выполнение задач OmniForge"
        const val DEFAULT_TEXT = "Задачи выполняются в фоне"
        const val MAX_TITLE_LENGTH = 80
        const val MAX_TEXT_LENGTH = 160

        /** Ограничивает прогресс диапазоном 0..100; null остаётся null. */
        fun clampProgress(value: Int?): Int? = value?.coerceIn(0, 100)

        /** Текст прогресса по умолчанию, например «Прогресс: 42%». */
        fun progressText(progress: Int): String = "Прогресс: ${progress.coerceIn(0, 100)}%"

        /**
         * Собирает итоговое состояние уведомления из необязательных аргументов
         * канала: пустые/пробельные строки заменяются значениями по умолчанию,
         * управляющие символы и переносы строк схлопываются в пробелы, прогресс
         * зажимается в 0..100.
         */
        fun resolve(
            title: String?,
            text: String?,
            progress: Int?,
        ): NotificationState {
            val clamped = clampProgress(progress)
            val resolvedTitle = sanitize(title, DEFAULT_TITLE, MAX_TITLE_LENGTH)
            val fallbackText =
                if (clamped != null) progressText(clamped) else DEFAULT_TEXT
            val resolvedText = sanitize(text, fallbackText, MAX_TEXT_LENGTH)
            return NotificationState(resolvedTitle, resolvedText, clamped)
        }

        /**
         * Нормализует строку уведомления: схлопывает пробельные и управляющие
         * символы в одиночные пробелы, обрезает края и длину до [maxLength],
         * подставляет [fallback], если ничего не осталось.
         */
        fun sanitize(
            value: String?,
            fallback: String,
            maxLength: Int,
        ): String {
            if (value == null || maxLength <= 0) return fallback
            val builder = StringBuilder(minOf(value.length, maxLength + 1))
            var pendingSpace = false
            for (character in value) {
                val isControl = character.code < 0x20 || character.code == 0x7F
                val isWhitespace = character.isWhitespace() || isControl
                if (isWhitespace) {
                    if (builder.isNotEmpty()) pendingSpace = true
                    continue
                }
                if (pendingSpace && builder.length < maxLength) {
                    builder.append(' ')
                }
                pendingSpace = false
                if (builder.length >= maxLength) break
                builder.append(character)
            }
            val result = builder.toString().trim()
            return result.ifEmpty { fallback }
        }
    }
}
