package com.thodstein.omniforge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NotificationStateTest {
    @Test
    fun resolveUsesDefaultsWhenFieldsMissing() {
        val state = NotificationState.resolve(title = null, text = null, progress = null)
        assertEquals("Выполнение задач OmniForge", state.title)
        assertEquals("Задачи выполняются в фоне", state.text)
        assertNull(state.progress)
        assertTrue(state.indeterminate)
    }

    @Test
    fun resolveClampsProgressToZeroHundred() {
        assertEquals(0, NotificationState.clampProgress(-25))
        assertEquals(0, NotificationState.clampProgress(0))
        assertEquals(42, NotificationState.clampProgress(42))
        assertEquals(100, NotificationState.clampProgress(100))
        assertEquals(100, NotificationState.clampProgress(250))
        assertNull(NotificationState.clampProgress(null))

        val low = NotificationState.resolve("Сжатие", null, -7)
        assertEquals(0, low.progress)
        assertEquals("Прогресс: 0%", low.text)
        assertFalse(low.indeterminate)

        val high = NotificationState.resolve("OCR", "Страница 3 из 10", 150)
        assertEquals(100, high.progress)
        assertEquals("Страница 3 из 10", high.text)
        assertFalse(high.indeterminate)
    }

    @Test
    fun resolveUsesProgressTextWhenTextMissing() {
        val state = NotificationState.resolve("  OCR  ", "   ", 42)
        assertEquals("OCR", state.title)
        assertEquals("Прогресс: 42%", state.text)
        assertEquals(42, state.progress)
    }

    @Test
    fun sanitizeCollapsesWhitespaceAndControlCharacters() {
        val state =
            NotificationState.resolve(
                title = "Задача\nс\tпереносом\u0007и управлением",
                text = "  Строка 1\r\nСтрока   2  ",
                progress = 10,
            )
        assertEquals("Задача с переносом и управлением", state.title)
        assertEquals("Строка 1 Строка 2", state.text)
    }

    @Test
    fun sanitizeTrimsLongStringsToLimit() {
        val longTitle = "а".repeat(NotificationState.MAX_TITLE_LENGTH + 25)
        val longText = "б ".repeat(NotificationState.MAX_TEXT_LENGTH)
        val state = NotificationState.resolve(longTitle, longText, 5)
        assertEquals(NotificationState.MAX_TITLE_LENGTH, state.title.length)
        assertTrue(state.text.length <= NotificationState.MAX_TEXT_LENGTH)
        assertFalse(state.text.endsWith(" "))
    }

    @Test
    fun sanitizeFallsBackOnBlankStrings() {
        assertEquals("Fallback", NotificationState.sanitize(null, "Fallback", 20))
        assertEquals("Fallback", NotificationState.sanitize("", "Fallback", 20))
        assertEquals("Fallback", NotificationState.sanitize(" \t\n\u0000 ", "Fallback", 20))
        assertEquals("Fallback", NotificationState.sanitize("Текст", "Fallback", 0))
        assertEquals("Текст", NotificationState.sanitize("  Текст  ", "Fallback", 20))
    }

    @Test
    fun progressTextClampsInput() {
        assertEquals("Прогресс: 0%", NotificationState.progressText(-1))
        assertEquals("Прогресс: 100%", NotificationState.progressText(300))
        assertEquals("Прогресс: 73%", NotificationState.progressText(73))
    }

    @Test
    fun constantsMatchContract() {
        assertEquals("omniforge_jobs", NotificationState.CHANNEL_ID)
        assertEquals("Задачи OmniForge", NotificationState.CHANNEL_NAME)
        assertEquals("com.thodstein.omniforge.action.START", NotificationState.ACTION_START)
        assertEquals("com.thodstein.omniforge.action.UPDATE", NotificationState.ACTION_UPDATE)
        assertEquals("com.thodstein.omniforge.action.STOP", NotificationState.ACTION_STOP)
        assertEquals("com.thodstein.omniforge.OPEN_SCANNER", ACTION_OPEN_SCANNER)
    }
}
