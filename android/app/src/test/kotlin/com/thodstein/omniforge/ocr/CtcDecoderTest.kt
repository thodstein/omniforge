package com.thodstein.omniforge.ocr

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CtcDecoderTest {
    private fun row(vararg values: Double): FloatArray = FloatArray(values.size) { values[it].toFloat() }

    private fun flatten(vararg rows: FloatArray): FloatArray {
        val size = rows.sumOf { it.size }
        val result = FloatArray(size)
        var offset = 0
        for (item in rows) {
            item.copyInto(result, offset)
            offset += item.size
        }
        return result
    }

    private val tokens = listOf("a", "b", "c")

    @Test
    fun decodesGreedyCollapsingRepeatsAndBlanks() {
        val values =
            flatten(
                row(0.0, 0.9, 0.05, 0.05), // a
                row(0.0, 0.8, 0.1, 0.1), // повтор a — схлопывается
                row(0.95, 0.02, 0.02, 0.01), // blank
                row(0.0, 0.05, 0.85, 0.1), // b
                row(0.0, 0.7, 0.2, 0.1), // a
                row(0.0, 0.7, 0.2, 0.1), // повтор a — схлопывается
            )
        val result = CtcDecoder.decode(values, steps = 6, classes = 4, tokens = tokens, outputIsProbability = true)
        assertEquals("aba", result.text)
        assertEquals(3, result.tokenCount)
        assertEquals((0.9 + 0.85 + 0.7) / 3.0, result.score, 1e-6)
    }

    @Test
    fun blankSeparatesRepeatedCharacters() {
        val values =
            flatten(
                row(0.0, 0.9, 0.05, 0.05),
                row(0.95, 0.02, 0.02, 0.01),
                row(0.0, 0.88, 0.07, 0.05),
            )
        val result = CtcDecoder.decode(values, steps = 3, classes = 4, tokens = tokens, outputIsProbability = true)
        assertEquals("aa", result.text)
        assertEquals(2, result.tokenCount)
        assertEquals((0.9 + 0.88) / 2.0, result.score, 1e-6)
    }

    @Test
    fun logitsUseSoftmaxOnlyForScore() {
        val values = row(0.0, 1.0, 0.0)
        val result =
            CtcDecoder.decode(
                values,
                steps = 1,
                classes = 3,
                tokens = listOf("x", "y"),
                outputIsProbability = false,
            )
        assertEquals("x", result.text)
        assertEquals(1, result.tokenCount)
        val expected = Math.exp(1.0) / (Math.exp(1.0) + 2.0)
        assertEquals(expected, result.score, 1e-4)
    }

    @Test
    fun supportsMultiCharacterTokens() {
        val values =
            flatten(
                row(0.0, 0.9, 0.05, 0.05),
                row(0.95, 0.02, 0.02, 0.01),
                row(0.0, 0.05, 0.9, 0.05),
            )
        val result =
            CtcDecoder.decode(
                values,
                steps = 3,
                classes = 4,
                tokens = listOf("ab", "cd", "ef"),
                outputIsProbability = true,
            )
        assertEquals("abcd", result.text)
        assertEquals(2, result.tokenCount)
        assertEquals(0.9, result.score, 1e-6)
    }

    @Test
    fun classesBeyondDictionaryAreTreatedAsSpace() {
        val values =
            flatten(
                row(0.0, 0.8, 0.1, 0.1), // a
                row(0.0, 0.1, 0.1, 0.8), // лишний класс use_space_char → пробел
                row(0.0, 0.1, 0.8, 0.1), // b
            )
        val result =
            CtcDecoder.decode(
                values,
                steps = 3,
                classes = 4,
                tokens = listOf("a", "b"),
                outputIsProbability = true,
            )
        assertEquals("a b", result.text)
        assertEquals(3, result.tokenCount)
        assertEquals(0.8, result.score, 1e-6)
        assertEquals("", CtcDecoder.tokenFor(0, listOf("a")))
        assertEquals("a", CtcDecoder.tokenFor(1, listOf("a")))
        assertEquals(" ", CtcDecoder.tokenFor(2, listOf("a")))
        assertEquals(" ", CtcDecoder.tokenFor(5, listOf("a")))
    }

    @Test
    fun allBlanksProduceEmptyResult() {
        val values =
            flatten(
                row(1.0, 0.0, 0.0, 0.0),
                row(1.0, 0.0, 0.0, 0.0),
                row(1.0, 0.0, 0.0, 0.0),
            )
        val result = CtcDecoder.decode(values, steps = 3, classes = 4, tokens = tokens, outputIsProbability = true)
        assertEquals("", result.text)
        assertEquals(0, result.tokenCount)
        assertEquals(0.0, result.score, 0.0)
    }

    @Test
    fun zeroStepsProduceEmptyResult() {
        val result =
            CtcDecoder.decode(
                FloatArray(0),
                steps = 0,
                classes = 4,
                tokens = tokens,
                outputIsProbability = true,
            )
        assertEquals("", result.text)
        assertEquals(0, result.tokenCount)
        assertEquals(0.0, result.score, 0.0)
    }

    @Test
    fun rejectsInvalidDimensionsAndShortBuffer() {
        assertThrowsIllegalArgument {
            CtcDecoder.decode(FloatArray(4), steps = -1, classes = 4, tokens = tokens, outputIsProbability = true)
        }
        assertThrowsIllegalArgument {
            CtcDecoder.decode(FloatArray(4), steps = 1, classes = 0, tokens = tokens, outputIsProbability = true)
        }
        assertThrowsIllegalArgument {
            CtcDecoder.decode(FloatArray(3), steps = 1, classes = 4, tokens = tokens, outputIsProbability = true)
        }
        assertThrowsIllegalArgument { CtcDecoder.looksLikeSoftmax(FloatArray(3), steps = 1, classes = 4) }
    }

    @Test
    fun detectsSoftmaxVersusLogits() {
        val probabilities =
            flatten(
                row(0.0, 0.9, 0.1),
                row(0.2, 0.3, 0.5),
            )
        assertTrue(CtcDecoder.looksLikeSoftmax(probabilities, steps = 2, classes = 3))
        val logits =
            flatten(
                row(-1.5, 2.0, 0.3),
                row(0.0, 1.0, 0.0),
            )
        assertFalse(CtcDecoder.looksLikeSoftmax(logits, steps = 2, classes = 3))
        // Значения в [0, 1], но сумма строки не равна единице.
        val notNormalized = flatten(row(0.2, 0.2, 0.2))
        assertFalse(CtcDecoder.looksLikeSoftmax(notNormalized, steps = 1, classes = 3))
        val nanValues = floatArrayOf(0.5f, Float.NaN, 0.5f)
        assertFalse(CtcDecoder.looksLikeSoftmax(nanValues, steps = 1, classes = 3))
        assertTrue(CtcDecoder.looksLikeSoftmax(FloatArray(0), steps = 0, classes = 3))
        assertNotNull(CtcDecoder)
    }

    private fun assertThrowsIllegalArgument(block: () -> Unit) {
        var thrown = false
        try {
            block()
        } catch (_: IllegalArgumentException) {
            thrown = true
        }
        assertTrue("Ожидалось IllegalArgumentException", thrown)
    }
}
