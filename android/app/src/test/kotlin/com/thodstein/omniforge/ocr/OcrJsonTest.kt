package com.thodstein.omniforge.ocr

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class OcrJsonTest {
    private fun quad(
        x0: Double,
        y0: Double,
        x1: Double,
        y1: Double,
    ): OcrQuad =
        OcrQuad(
            listOf(
                OcrPoint(x0, y0),
                OcrPoint(x1, y0),
                OcrPoint(x1, y1),
                OcrPoint(x0, y1),
            ),
        )

    @Test
    fun encodesEmptyResultWithCode101() {
        val result = OcrResult(width = 640, height = 480, durationMs = 12, blocks = emptyList())
        assertEquals(101, result.code)
        assertEquals(
            "{\"code\":101,\"width\":640,\"height\":480,\"durationMs\":12,\"blocks\":[]}",
            OcrJson.encode(result),
        )
    }

    @Test
    fun encodesBlocksWithEscapingAndRoundedNumbers() {
        val block =
            OcrBlock(
                text = "Привет \"мир\"\n\\",
                score = 0.91234,
                box = quad(12.34, 5.66, 112.0, 35.04),
            )
        val result = OcrResult(width = 200, height = 100, durationMs = 345, blocks = listOf(block))
        assertEquals(100, result.code)
        val expected =
            "{\"code\":100,\"width\":200,\"height\":100,\"durationMs\":345,\"blocks\":[" +
                "{\"text\":\"Привет \\\"мир\\\"\\n\\\\\",\"score\":0.9123," +
                "\"box\":[[12.3,5.7],[112.0,5.7],[112.0,35.0],[12.3,35.0]]}]}"
        assertEquals(expected, OcrJson.encode(result))
    }

    @Test
    fun escapesControlCharacters() {
        val input = "a\"b\\c\n\t\r\b\u000C\u0001\u001F"
        val expected = "a\\\"b\\\\c\\n\\t\\r\\b\\f\\u0001\\u001f"
        assertEquals(expected, OcrJson.escapeJson(input))
    }

    @Test
    fun avoidsNegativeZeroAndHandlesNonFiniteNumbers() {
        val block =
            OcrBlock(
                text = "x",
                score = Double.NaN,
                box = quad(-0.04, -0.0, 0.04, 0.0),
            )
        val result = OcrResult(width = 10, height = 10, durationMs = 0, blocks = listOf(block))
        val json = OcrJson.encode(result)
        assertTrue(json, json.contains("\"score\":0.0000"))
        assertTrue(json, json.contains("\"box\":[[0.0,0.0],[0.0,0.0],[0.0,0.0],[0.0,0.0]]"))
        assertFalse(json, json.contains("-0.0"))
        assertFalse(json, json.contains("NaN"))
    }

    @Test
    fun encodesTwoBlocksInOrderWithComma() {
        val result =
            OcrResult(
                width = 100,
                height = 50,
                durationMs = 7,
                blocks =
                    listOf(
                        OcrBlock("первая", 0.5, quad(0.0, 0.0, 10.0, 5.0)),
                        OcrBlock("вторая", 1.0, quad(0.0, 10.0, 10.0, 15.0)),
                    ),
            )
        val json = OcrJson.encode(result)
        assertTrue(json.startsWith("{\"code\":100,\"width\":100,\"height\":50,\"durationMs\":7,\"blocks\":["))
        assertTrue(json.contains("\"text\":\"первая\",\"score\":0.5000"))
        assertTrue(json.contains("\"text\":\"вторая\",\"score\":1.0000"))
        assertTrue(json.endsWith("]}]}"))
    }
}
