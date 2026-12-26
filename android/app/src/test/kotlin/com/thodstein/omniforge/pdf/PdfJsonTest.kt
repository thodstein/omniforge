package com.thodstein.omniforge.pdf

import org.junit.Assert.assertEquals
import org.junit.Test

class PdfJsonTest {
    @Test
    fun quoteEscapesSpecialCharacters() {
        assertEquals("\"Привет \\\"мир\\\"\\n\\\\\"", PdfJson.quote("Привет \"мир\"\n\\"))
        assertEquals("\"a\\tb\\rc\\bd\\fe\"", PdfJson.quote("a\tb\rc\bd\u000Ce"))
        assertEquals("\"\\u0001\"", PdfJson.quote("\u0001"))
        assertEquals("\"\"", PdfJson.quote(""))
    }

    @Test
    fun numberRoundsAndNormalizes() {
        assertEquals("595.28", PdfJson.number(595.28))
        assertEquals("0", PdfJson.number(0.0))
        assertEquals("0", PdfJson.number(-0.0))
        assertEquals("0", PdfJson.number(Double.NaN))
        assertEquals("0", PdfJson.number(Double.POSITIVE_INFINITY))
        assertEquals("1.01", PdfJson.number(1.005, 2))
        assertEquals("1.23", PdfJson.number(1.23456, 2))
        assertEquals("2", PdfJson.number(2.0))
        assertEquals("-3.5", PdfJson.number(-3.5))
    }

    @Test
    fun nullableHelpersEncodeNull() {
        assertEquals("null", PdfJson.numberOrNull(null))
        assertEquals("null", PdfJson.numberOrNull(Double.NaN))
        assertEquals("12.5", PdfJson.numberOrNull(12.5))
        assertEquals("null", PdfJson.stringOrNull(null))
        assertEquals("\"текст\"", PdfJson.stringOrNull("текст"))
        assertEquals("null", PdfJson.intOrNull(null))
        assertEquals("7", PdfJson.intOrNull(7))
        assertEquals("true", PdfJson.bool(true))
        assertEquals("false", PdfJson.bool(false))
    }

    @Test
    fun buildsObjectsAndArrays() {
        val json =
            PdfJson.obj(
                listOf(
                    "a" to PdfJson.number(1.5),
                    "b" to PdfJson.array(listOf(PdfJson.quote("x"), "null")),
                    "c" to PdfJson.bool(false),
                ),
            )
        assertEquals("{\"a\":1.5,\"b\":[\"x\",null],\"c\":false}", json)
        assertEquals("[]", PdfJson.array(emptyList()))
    }
}
