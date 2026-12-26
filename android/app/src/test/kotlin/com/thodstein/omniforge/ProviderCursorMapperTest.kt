package com.thodstein.omniforge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ProviderCursorMapperTest {
    @Test
    fun notReadyHealthRowMatchesContract() {
        assertEquals(
            mapOf("status" to "not_ready", "version" to ""),
            ProviderCursorMapper.notReadyHealthRow(),
        )
    }

    @Test
    fun parseHealthReadsStatusAndVersion() {
        val rows =
            ProviderCursorMapper.parseHealth(
                "{\"rows\":[{\"status\":\"ok\",\"version\":\"1.2.3\"}]}",
            )
        assertEquals(1, rows.size)
        assertEquals("ok", rows[0]["status"])
        assertEquals("1.2.3", rows[0]["version"])
    }

    @Test
    fun parseHealthFallsBackToNotReady() {
        for (input in listOf<String?>(
            null,
            "",
            "   ",
            "not json",
            "{}",
            "{\"rows\":[]}",
            "{\"rows\":[null]}",
            "{\"rows\":[{}]}",
        )) {
            val rows = ProviderCursorMapper.parseHealth(input)
            assertEquals("Вход: $input", 1, rows.size)
            assertEquals("Вход: $input", "not_ready", rows[0]["status"])
            assertEquals("Вход: $input", "", rows[0]["version"])
        }
        val blankStatus =
            ProviderCursorMapper.parseHealth(
                "{\"rows\":[{\"status\":\"   \",\"version\":\"  2.0  \"}]}",
            )
        assertEquals("not_ready", blankStatus[0]["status"])
        assertEquals("2.0", blankStatus[0]["version"])
    }

    @Test
    fun parseJobsNormalizesTypesAndColumns() {
        val json =
            """
            {"rows":[
              {"_id":"job-1","kind":"ocr","status":"done","progress":1,"stage":"Готово",
               "error":null,"created_at":1700000000,"finished_at":1700000005,
               "outputs_json":[{"path":"/out/a.pdf"}],"extra":"ignored"},
              {"_id":2,"kind":"pdf.merge","status":"running","progress":"42.5",
               "stage":null,"error":"","created_at":"1700000010","finished_at":null,
               "outputs_json":"[]"}
            ]}
            """.trimIndent()
        val rows = ProviderCursorMapper.parseJobs(json)
        assertEquals(2, rows.size)
        assertEquals(ProviderContract.JOB_COLUMNS, rows[0].keys.toList())
        assertEquals("job-1", rows[0]["_id"])
        assertEquals("ocr", rows[0]["kind"])
        assertEquals("done", rows[0]["status"])
        assertEquals(1.0, rows[0]["progress"])
        assertEquals("Готово", rows[0]["stage"])
        assertNull(rows[0]["error"])
        assertEquals(1700000000L, rows[0]["created_at"])
        assertEquals(1700000005L, rows[0]["finished_at"])
        assertEquals("[{\"path\":\"/out/a.pdf\"}]", rows[0]["outputs_json"])

        assertEquals("2", rows[1]["_id"])
        assertEquals(42.5, rows[1]["progress"])
        assertEquals("", rows[1]["error"])
        assertEquals(1700000010L, rows[1]["created_at"])
        assertNull(rows[1]["finished_at"])
        assertEquals("[]", rows[1]["outputs_json"])
        assertNull(rows[1]["stage"])
    }

    @Test
    fun parseJobsSkipsNonObjectRowsAndBrokenJson() {
        val mixed =
            ProviderCursorMapper.parseJobs(
                "{\"rows\":[null, 5, \"text\", [], {\"_id\":\"ok\",\"status\":\"queued\",\"progress\":\"bad\"}]}",
            )
        assertEquals(1, mixed.size)
        assertEquals("ok", mixed[0]["_id"])
        assertEquals("queued", mixed[0]["status"])
        assertNull(mixed[0]["progress"])

        assertEquals(0, ProviderCursorMapper.parseJobs(null).size)
        assertEquals(0, ProviderCursorMapper.parseJobs("").size)
        assertEquals(0, ProviderCursorMapper.parseJobs("{").size)
        assertEquals(0, ProviderCursorMapper.parseJobs("[]").size)
        assertEquals(0, ProviderCursorMapper.parseJobs("{\"rows\":\"none\"}").size)
        assertEquals(0, ProviderCursorMapper.parseJobs("{\"jobs\":[{\"_id\":\"x\"}]}").size)
    }

    @Test
    fun parseJobSelectsMatchingIdOnly() {
        val json =
            "{\"rows\":[" +
                "{\"_id\":\"a\",\"status\":\"done\"}," +
                "{\"_id\":\"b\",\"status\":\"failed\"}" +
                "]}"
        val found = ProviderCursorMapper.parseJob(json, "b")
        assertEquals(1, found.size)
        assertEquals("b", found[0]["_id"])
        assertEquals("failed", found[0]["status"])

        assertTrue(ProviderCursorMapper.parseJob(json, "missing").isEmpty())
        assertTrue(ProviderCursorMapper.parseJob(json, "a").size == 1)
        assertTrue(ProviderCursorMapper.parseJob(null, "a").isEmpty())

        val firstWhenBlank = ProviderCursorMapper.parseJob(json, null)
        assertEquals(1, firstWhenBlank.size)
        assertEquals("a", firstWhenBlank[0]["_id"])
        assertEquals("a", ProviderCursorMapper.parseJob(json, "  ").first()["_id"])
    }

    @Test
    fun parsePresetsNormalizesFavoriteAndGraph() {
        val json =
            "{\"rows\":[" +
                "{\"_id\":\"p1\",\"name\":\"Сжать PDF\",\"description\":null,\"is_favorite\":1," +
                "\"graph_json\":{\"nodes\":[]}}," +
                "{\"_id\":\"p2\",\"name\":\"OCR\",\"description\":\"Текст\",\"is_favorite\":false," +
                "\"graph_json\":\"{\\\"nodes\\\":[1]}\"}" +
                "]}"
        val rows = ProviderCursorMapper.parsePresets(json)
        assertEquals(2, rows.size)
        assertEquals(ProviderContract.PRESET_COLUMNS, rows[0].keys.toList())
        assertEquals("p1", rows[0]["_id"])
        assertEquals("Сжать PDF", rows[0]["name"])
        assertNull(rows[0]["description"])
        assertEquals(true, rows[0]["is_favorite"])
        assertEquals("{\"nodes\":[]}", rows[0]["graph_json"])
        assertEquals("p2", rows[1]["_id"])
        assertEquals(false, rows[1]["is_favorite"])
        assertEquals("{\"nodes\":[1]}", rows[1]["graph_json"])

        val stringBoolean =
            ProviderCursorMapper.parsePresets(
                "{\"rows\":[{\"_id\":\"p3\",\"is_favorite\":\"true\"},{\"_id\":\"p4\",\"is_favorite\":0}]}",
            )
        assertEquals(true, stringBoolean[0]["is_favorite"])
        assertEquals(false, stringBoolean[1]["is_favorite"])
        assertNull(stringBoolean[0]["graph_json"])
        assertNull(stringBoolean[0]["name"])
    }

    @Test
    fun parseSearchNormalizesRows() {
        val json =
            "{\"rows\":[" +
                "{\"_id\":\"doc:1\",\"path\":\"/docs/a.pdf\",\"title\":\"Договор\",\"snippet\":\"...текст...\",\"rank\":1}," +
                "{\"_id\":\"doc:2\",\"path\":\"/docs/b.pdf\",\"title\":null,\"snippet\":null,\"rank\":\"-2.5\"}" +
                "]}"
        val rows = ProviderCursorMapper.parseSearch(json)
        assertEquals(2, rows.size)
        assertEquals(ProviderContract.SEARCH_COLUMNS, rows[0].keys.toList())
        assertEquals("doc:1", rows[0]["_id"])
        assertEquals("/docs/a.pdf", rows[0]["path"])
        assertEquals("Договор", rows[0]["title"])
        assertEquals("...текст...", rows[0]["snippet"])
        assertEquals(1.0, rows[0]["rank"])
        assertNull(rows[1]["title"])
        assertNull(rows[1]["snippet"])
        assertEquals(-2.5, rows[1]["rank"])
    }

    @Test
    fun filterJobsSupportsOnlyStatusSelection() {
        val rows =
            listOf(
                mapOf("_id" to "1", "status" to "done"),
                mapOf("_id" to "2", "status" to "running"),
                mapOf("_id" to "3", "status" to "done"),
            )
        val done = ProviderCursorMapper.filterJobs(rows, "status = ?", arrayOf("done"))
        assertEquals(listOf("1", "3"), done.map { it["_id"] })

        val upper = ProviderCursorMapper.filterJobs(rows, "  STATUS = ? ", arrayOf("running"))
        assertEquals(listOf("2"), upper.map { it["_id"] })

        val none = ProviderCursorMapper.filterJobs(rows, "status = ?", arrayOf("failed"))
        assertTrue(none.isEmpty())

        assertEquals(rows, ProviderCursorMapper.filterJobs(rows, null, arrayOf("done")))
        assertEquals(rows, ProviderCursorMapper.filterJobs(rows, "  ", arrayOf("done")))
        assertEquals(rows, ProviderCursorMapper.filterJobs(rows, "kind = ?", arrayOf("ocr")))
        assertEquals(rows, ProviderCursorMapper.filterJobs(rows, "status = ? AND kind = ?", arrayOf("done", "ocr")))
        assertEquals(rows, ProviderCursorMapper.filterJobs(rows, "status = ?", null))
        assertEquals(rows, ProviderCursorMapper.filterJobs(rows, "status = ?", emptyArray()))
    }

    @Test
    fun limitFromSortOrderParsesAndClamps() {
        assertEquals(2, ProviderCursorMapper.limitFromSortOrder("limit=2"))
        assertEquals(10, ProviderCursorMapper.limitFromSortOrder("  LIMIT = 10  "))
        assertEquals(0, ProviderCursorMapper.limitFromSortOrder("limit=0"))
        assertEquals(ProviderCursorMapper.MAX_LIMIT, ProviderCursorMapper.limitFromSortOrder("limit=9999"))
        assertNull(ProviderCursorMapper.limitFromSortOrder(null))
        assertNull(ProviderCursorMapper.limitFromSortOrder("  "))
        assertNull(ProviderCursorMapper.limitFromSortOrder("name asc"))
        assertNull(ProviderCursorMapper.limitFromSortOrder("limit=-1"))
        assertNull(ProviderCursorMapper.limitFromSortOrder("limit=abc"))
        assertNull(ProviderCursorMapper.limitFromSortOrder("limit=2 offset=1"))
    }

    @Test
    fun applyLimitTruncatesAndIgnoresInvalidSortOrder() {
        val rows = (1..5).map { mapOf("_id" to it.toString()) }
        assertEquals(listOf("1", "2"), ProviderCursorMapper.applyLimit(rows, "limit=2").map { it["_id"] })
        assertTrue(ProviderCursorMapper.applyLimit(rows, "limit=0").isEmpty())
        assertEquals(rows, ProviderCursorMapper.applyLimit(rows, "limit=99"))
        assertEquals(rows, ProviderCursorMapper.applyLimit(rows, "priority desc"))
        assertEquals(rows, ProviderCursorMapper.applyLimit(rows, null))
    }

    @Test
    fun resolveProjectionFiltersOrdersAndDeduplicates() {
        val columns = ProviderContract.JOB_COLUMNS
        assertEquals(columns, ProviderCursorMapper.resolveProjection(columns, null))
        assertEquals(columns, ProviderCursorMapper.resolveProjection(columns, emptyArray()))
        assertEquals(
            listOf("status", "_id"),
            ProviderCursorMapper.resolveProjection(columns, arrayOf("status", "_id", "status")),
        )
        assertEquals(
            listOf("_id", "status"),
            ProviderCursorMapper.resolveProjection(columns, arrayOf("unknown", "_id", "status")),
        )
        assertEquals(columns, ProviderCursorMapper.resolveProjection(columns, arrayOf("unknown")))
    }

    @Test
    fun miniJsonDecodesUnicodeEscapesAndPreservesCyrillic() {
        val escaped =
            "{\"rows\":[{\"_id\":\"1\",\"name\":\"\\u041f\\u0440\\u0438\\u0432\\u0435\\u0442 \\\"мир\\\"\\n\\\\\",\"status\":\"done\"}]}"
        val rows = ProviderCursorMapper.parseRows(escaped)
        assertEquals(1, rows.size)
        assertEquals("Привет \"мир\"\n\\", rows[0]["name"])
        assertEquals("done", rows[0]["status"])

        val rawCyrillic = "{\"rows\":[{\"_id\":\"2\",\"name\":\"Ёлка\"}]}"
        assertEquals("Ёлка", ProviderCursorMapper.parseRows(rawCyrillic)[0]["name"])
    }

    @Test
    fun miniJsonRejectsMalformedDocuments() {
        val malformed =
            listOf(
                "{\"rows\":[{\"_id\":\"1\"},]}",
                "{\"rows\":[{\"_id\":\"1\"}]",
                "{\"rows\":[{\"_id\":01}]}",
                "{\"rows\":[{\"_id\":\"\\q\"}]}",
                "{\"rows\":[{\"_id\":\"a\nb\"}]}",
                "{\"rows\":[{\"_id\":\"1\"}]} trailing",
                "",
            )
        for (input in malformed) {
            assertTrue("Ожидался пустой результат для: $input", ProviderCursorMapper.parseRows(input).isEmpty())
        }
    }

    @Test
    fun miniJsonStringifyRoundTripsSupportedValues() {
        val value =
            linkedMapOf<String, Any?>(
                "text" to "Привет \"мир\"\n\\\u0001",
                "int" to 42,
                "long" to 1700000000000L,
                "double" to 0.5,
                "bool" to true,
                "nothing" to null,
                "list" to listOf("a", 1, false, null),
                "nested" to linkedMapOf("k" to "v"),
            )
        val encoded = MiniJson.stringify(value)
        val decoded = MiniJson.parse(encoded) as Map<*, *>
        assertEquals(value["text"], decoded["text"])
        assertEquals(42L, decoded["int"])
        assertEquals(1700000000000L, decoded["long"])
        assertEquals(0.5, decoded["double"])
        assertEquals(true, decoded["bool"])
        assertNull(decoded["nothing"])
        assertEquals(listOf("a", 1L, false, null), decoded["list"])
        assertEquals(mapOf("k" to "v"), decoded["nested"])
        assertEquals("Привет", MiniJson.parse(MiniJson.quote("Привет")))
        assertEquals("\"a\\\"b\\\\c\\n\\u0001\"", "\"${MiniJson.escape("a\"b\\c\n\u0001")}\"")
    }

    @Test
    fun miniJsonHandlesNumbersAndRejectsNonFiniteStringify() {
        assertEquals(0L, MiniJson.parse("-0"))
        assertEquals(-12L, MiniJson.parse("-12"))
        assertEquals(1.5e10, MiniJson.parse("1.5e10"))
        assertEquals(0.25, MiniJson.parse("2.5E-1"))
        assertEquals("null", MiniJson.stringify(Double.NaN))
        assertEquals("null", MiniJson.stringify(Double.POSITIVE_INFINITY))
        assertEquals("1.0", MiniJson.stringify(1.0))

        assertThrowsJsonException("\"\\u12\"")
        assertThrowsJsonException("01")
        assertThrowsJsonException("-")
        assertThrowsJsonException("1.")
        assertThrowsJsonException("1e")
        assertThrowsJsonException("tru")
        assertThrowsJsonException("{")
        assertThrowsJsonException("[1,]")
    }

    private fun assertThrowsJsonException(text: String) {
        val failed =
            try {
                MiniJson.parse(text)
                false
            } catch (_: MiniJson.JsonException) {
                true
            }
        assertTrue("Ожидалось исключение MiniJson.JsonException для: $text", failed)
    }
}
