package com.thodstein.omniforge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ExternalIntentParserTest {
    private fun parse(
        action: String?,
        extras: Map<String, Any?> = emptyMap(),
        streamPaths: List<String> = emptyList(),
        dataPath: String? = null,
    ): ExternalIntentParseResult = ExternalIntentParser.parse(action, extras, streamPaths, dataPath)

    private fun parsed(result: ExternalIntentParseResult): ParsedExternalIntent {
        assertTrue("Ожидался Parsed, получено: $result", result is ExternalIntentParseResult.Parsed)
        return (result as ExternalIntentParseResult.Parsed).intent
    }

    private fun invalid(result: ExternalIntentParseResult): ExternalIntentParseResult.Invalid {
        assertTrue("Ожидался Invalid, получено: $result", result is ExternalIntentParseResult.Invalid)
        return result as ExternalIntentParseResult.Invalid
    }

    @Test
    fun actionsAndExtrasMatchContract() {
        assertEquals("com.thodstein.omniforge.action.RUN_PIPELINE", ExternalIntentParser.ACTION_RUN_PIPELINE)
        assertEquals("com.thodstein.omniforge.action.CONVERT", ExternalIntentParser.ACTION_CONVERT)
        assertEquals("com.thodstein.omniforge.action.OCR", ExternalIntentParser.ACTION_OCR)
        assertEquals("pipeline_id", ExternalIntentParser.EXTRA_PIPELINE_ID)
        assertEquals("pipeline_name", ExternalIntentParser.EXTRA_PIPELINE_NAME)
        assertEquals("input_paths", ExternalIntentParser.EXTRA_INPUT_PATHS)
        assertEquals("input_path", ExternalIntentParser.EXTRA_INPUT_PATH)
        assertEquals("android.intent.extra.STREAM", ExternalIntentParser.EXTRA_STREAM)
        assertEquals("source_path", ExternalIntentParser.EXTRA_SOURCE_PATH)
        assertEquals("target_format", ExternalIntentParser.EXTRA_TARGET_FORMAT)
        assertEquals("output_format", ExternalIntentParser.EXTRA_OUTPUT_FORMAT)
        assertEquals("output_dir", ExternalIntentParser.EXTRA_OUTPUT_DIR)
        assertEquals("languages", ExternalIntentParser.EXTRA_LANGUAGES)
        assertEquals("BAD_ARGS", ExternalIntentParser.ERROR_BAD_ARGS)
        assertEquals("text", ExternalIntentParser.DEFAULT_OUTPUT_FORMAT)
        assertEquals(100, ExternalIntentParser.MAX_PATHS)
        assertEquals(16, ExternalIntentParser.MAX_LANGUAGES)
        assertEquals(
            setOf(
                ExternalIntentParser.ACTION_RUN_PIPELINE,
                ExternalIntentParser.ACTION_CONVERT,
                ExternalIntentParser.ACTION_OCR,
            ),
            ExternalIntentParser.HANDLED_ACTIONS,
        )
        assertTrue(ExternalIntentParser.isHandledAction(ExternalIntentParser.ACTION_RUN_PIPELINE))
        assertTrue(ExternalIntentParser.isHandledAction(ExternalIntentParser.ACTION_CONVERT))
        assertTrue(ExternalIntentParser.isHandledAction(ExternalIntentParser.ACTION_OCR))
        assertFalse(ExternalIntentParser.isHandledAction("android.intent.action.SEND"))
        assertFalse(ExternalIntentParser.isHandledAction(null))
        assertFalse(ExternalIntentParser.isHandledAction(""))
    }

    @Test
    fun foreignOrMissingActionsReturnNotHandled() {
        val extras =
            mapOf(
                ExternalIntentParser.EXTRA_PIPELINE_ID to "p1",
                ExternalIntentParser.EXTRA_INPUT_PATH to "/a.pdf",
            )
        assertTrue(parse(null, extras) is ExternalIntentParseResult.NotHandled)
        assertTrue(parse("android.intent.action.SEND", extras) is ExternalIntentParseResult.NotHandled)
        assertTrue(parse("com.thodstein.omniforge.action.UNKNOWN", extras) is ExternalIntentParseResult.NotHandled)
    }

    @Test
    fun pipelineParsesIdListAndNormalizes() {
        val result =
            parse(
                ExternalIntentParser.ACTION_RUN_PIPELINE,
                mapOf(
                    ExternalIntentParser.EXTRA_PIPELINE_ID to "  compress_and_sign  ",
                    ExternalIntentParser.EXTRA_INPUT_PATHS to
                        arrayOf(" /docs/a.pdf ", "", "   ", "/docs/a.pdf", "/docs/b.pdf"),
                    ExternalIntentParser.EXTRA_INPUT_PATH to " /docs/c.pdf ",
                    ExternalIntentParser.EXTRA_OUTPUT_DIR to "  /out  ",
                ),
            )
        val intent = parsed(result)
        assertEquals(ExternalIntentType.PIPELINE, intent.type)
        assertEquals("compress_and_sign", intent.pipelineId)
        assertNull(intent.pipelineName)
        assertEquals(listOf("/docs/a.pdf", "/docs/b.pdf", "/docs/c.pdf"), intent.paths)
        assertEquals("/out", intent.outputDir)
        assertNull(intent.targetFormat)
        assertNull(intent.outputFormat)
        assertTrue(intent.languages.isEmpty())
    }

    @Test
    fun pipelineByNameCombinesStreamsAndData() {
        val result =
            parse(
                ExternalIntentParser.ACTION_RUN_PIPELINE,
                mapOf(
                    ExternalIntentParser.EXTRA_PIPELINE_NAME to "  OCR пакет  ",
                    ExternalIntentParser.EXTRA_INPUT_PATHS to arrayListOf("/docs/1.pdf"),
                ),
                streamPaths = listOf("/cache/external_inbox/u1/a.jpg", "/docs/1.pdf"),
                dataPath = "/cache/external_inbox/u2/b.jpg",
            )
        val intent = parsed(result)
        assertEquals(ExternalIntentType.PIPELINE, intent.type)
        assertNull(intent.pipelineId)
        assertEquals("OCR пакет", intent.pipelineName)
        assertEquals(
            listOf("/docs/1.pdf", "/cache/external_inbox/u1/a.jpg", "/cache/external_inbox/u2/b.jpg"),
            intent.paths,
        )
    }

    @Test
    fun pipelineRejectsMissingIdentifierOrInputs() {
        val noId =
            invalid(
                parse(
                    ExternalIntentParser.ACTION_RUN_PIPELINE,
                    mapOf(
                        ExternalIntentParser.EXTRA_INPUT_PATH to "/a.pdf",
                    ),
                ),
            )
        assertEquals("BAD_ARGS", noId.code)
        assertTrue(noId.message.contains("pipeline_id"))

        val blankId =
            invalid(
                parse(
                    ExternalIntentParser.ACTION_RUN_PIPELINE,
                    mapOf(
                        ExternalIntentParser.EXTRA_PIPELINE_ID to "   ",
                        ExternalIntentParser.EXTRA_INPUT_PATH to "/a.pdf",
                    ),
                ),
            )
        assertEquals("BAD_ARGS", blankId.code)

        val noInputs =
            invalid(
                parse(
                    ExternalIntentParser.ACTION_RUN_PIPELINE,
                    mapOf(
                        ExternalIntentParser.EXTRA_PIPELINE_ID to "p1",
                        ExternalIntentParser.EXTRA_INPUT_PATHS to listOf("", "  "),
                    ),
                ),
            )
        assertEquals("BAD_ARGS", noInputs.code)
        assertTrue(noInputs.message.contains("входные файлы"))
    }

    @Test
    fun rejectsWrongTypesAndInvalidPathCharacters() {
        assertEquals(
            "BAD_ARGS",
            invalid(
                parse(
                    ExternalIntentParser.ACTION_RUN_PIPELINE,
                    mapOf(
                        ExternalIntentParser.EXTRA_PIPELINE_ID to 42,
                        ExternalIntentParser.EXTRA_INPUT_PATH to "/a.pdf",
                    ),
                ),
            ).code,
        )
        assertEquals(
            "BAD_ARGS",
            invalid(
                parse(
                    ExternalIntentParser.ACTION_RUN_PIPELINE,
                    mapOf(
                        ExternalIntentParser.EXTRA_PIPELINE_ID to "p1",
                        ExternalIntentParser.EXTRA_INPUT_PATHS to listOf("/a.pdf", 7),
                    ),
                ),
            ).code,
        )
        assertEquals(
            "BAD_ARGS",
            invalid(
                parse(
                    ExternalIntentParser.ACTION_RUN_PIPELINE,
                    mapOf(
                        ExternalIntentParser.EXTRA_PIPELINE_ID to "p1",
                        ExternalIntentParser.EXTRA_INPUT_PATHS to mapOf("path" to "/a.pdf"),
                    ),
                ),
            ).code,
        )
        val newlinePath =
            invalid(
                parse(
                    ExternalIntentParser.ACTION_RUN_PIPELINE,
                    mapOf(
                        ExternalIntentParser.EXTRA_PIPELINE_ID to "p1",
                        ExternalIntentParser.EXTRA_INPUT_PATH to "/docs/bad\nname.pdf",
                    ),
                ),
            )
        assertEquals("BAD_ARGS", newlinePath.code)
        val longPath =
            invalid(
                parse(
                    ExternalIntentParser.ACTION_OCR,
                    mapOf(ExternalIntentParser.EXTRA_SOURCE_PATH to "/" + "a".repeat(5000)),
                ),
            )
        assertEquals("BAD_ARGS", longPath.code)
    }

    @Test
    fun acceptsSingleStringForInputPaths() {
        val intent =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_RUN_PIPELINE,
                    mapOf(
                        ExternalIntentParser.EXTRA_PIPELINE_ID to "p1",
                        ExternalIntentParser.EXTRA_INPUT_PATHS to " /a.pdf ",
                    ),
                ),
            )
        assertEquals(listOf("/a.pdf"), intent.paths)
    }

    @Test
    fun enforcesPathLimitAndDeduplicates() {
        val exactlyHundred = (1..ExternalIntentParser.MAX_PATHS).map { "/docs/$it.pdf" }
        val ok =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_RUN_PIPELINE,
                    mapOf(
                        ExternalIntentParser.EXTRA_PIPELINE_ID to "p1",
                        ExternalIntentParser.EXTRA_INPUT_PATHS to exactlyHundred,
                    ),
                ),
            )
        assertEquals(ExternalIntentParser.MAX_PATHS, ok.paths.size)

        val tooMany =
            invalid(
                parse(
                    ExternalIntentParser.ACTION_RUN_PIPELINE,
                    mapOf(
                        ExternalIntentParser.EXTRA_PIPELINE_ID to "p1",
                        ExternalIntentParser.EXTRA_INPUT_PATHS to exactlyHundred + "/docs/101.pdf",
                    ),
                ),
            )
        assertEquals("BAD_ARGS", tooMany.code)
        assertTrue(tooMany.message.contains("100"))

        val withDuplicates =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_RUN_PIPELINE,
                    mapOf(
                        ExternalIntentParser.EXTRA_PIPELINE_ID to "p1",
                        ExternalIntentParser.EXTRA_INPUT_PATHS to exactlyHundred + exactlyHundred.first(),
                    ),
                ),
            )
        assertEquals(ExternalIntentParser.MAX_PATHS, withDuplicates.paths.size)
    }

    @Test
    fun convertRequiresTargetFormatAndNormalizes() {
        val intent =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_CONVERT,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to " /in/a.docx ",
                        ExternalIntentParser.EXTRA_TARGET_FORMAT to "  PDF  ",
                        ExternalIntentParser.EXTRA_OUTPUT_DIR to " /out ",
                    ),
                ),
            )
        assertEquals(ExternalIntentType.CONVERT, intent.type)
        assertEquals(listOf("/in/a.docx"), intent.paths)
        assertEquals("pdf", intent.targetFormat)
        assertEquals("/out", intent.outputDir)
        assertNull(intent.pipelineId)
        assertNull(intent.outputFormat)

        val missingFormat =
            invalid(
                parse(
                    ExternalIntentParser.ACTION_CONVERT,
                    mapOf(ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/a.docx"),
                ),
            )
        assertEquals("BAD_ARGS", missingFormat.code)
        assertTrue(missingFormat.message.contains("target_format"))

        val blankFormat =
            invalid(
                parse(
                    ExternalIntentParser.ACTION_CONVERT,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/a.docx",
                        ExternalIntentParser.EXTRA_TARGET_FORMAT to "   ",
                    ),
                ),
            )
        assertEquals("BAD_ARGS", blankFormat.code)

        val spacedFormat =
            invalid(
                parse(
                    ExternalIntentParser.ACTION_CONVERT,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/a.docx",
                        ExternalIntentParser.EXTRA_TARGET_FORMAT to "p df",
                    ),
                ),
            )
        assertEquals("BAD_ARGS", spacedFormat.code)

        val longFormat =
            invalid(
                parse(
                    ExternalIntentParser.ACTION_CONVERT,
                    mapOf(
                        ExternalIntentParser.EXTRA_TARGET_FORMAT to "a".repeat(33),
                    ),
                    streamPaths = listOf("/in/a.docx"),
                ),
            )
        assertEquals("BAD_ARGS", longFormat.code)
    }

    @Test
    fun convertCombinesSourceStreamAndDataDeduplicated() {
        val intent =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_CONVERT,
                    mapOf(ExternalIntentParser.EXTRA_TARGET_FORMAT to "pdf"),
                    streamPaths = listOf("/cache/a.pdf", "/in/a.docx"),
                    dataPath = "/cache/a.pdf",
                ),
            )
        assertEquals(listOf("/cache/a.pdf", "/in/a.docx"), intent.paths)
        assertEquals("pdf", intent.targetFormat)
    }

    @Test
    fun ocrDefaultsOutputFormatAndNormalizesLanguages() {
        val intent =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_OCR,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/scan.jpg",
                        ExternalIntentParser.EXTRA_LANGUAGES to listOf(" RU ", "en", "ru", "", "  ", "En-US"),
                        ExternalIntentParser.EXTRA_OUTPUT_DIR to "  ",
                    ),
                ),
            )
        assertEquals(ExternalIntentType.OCR, intent.type)
        assertEquals(listOf("/in/scan.jpg"), intent.paths)
        assertEquals("text", intent.outputFormat)
        assertEquals(listOf("ru", "en", "en-us"), intent.languages)
        assertNull(intent.outputDir)
    }

    @Test
    fun ocrAcceptsCustomFormatAndSingleLanguage() {
        val intent =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_OCR,
                    mapOf(
                        ExternalIntentParser.EXTRA_OUTPUT_FORMAT to " Searchable_PDF ",
                        ExternalIntentParser.EXTRA_LANGUAGES to " RU ",
                        ExternalIntentParser.EXTRA_OUTPUT_DIR to " /out ",
                    ),
                    streamPaths = listOf("/cache/external_inbox/1/scan.png"),
                ),
            )
        assertEquals("searchable_pdf", intent.outputFormat)
        assertEquals(listOf("ru"), intent.languages)
        assertEquals("/out", intent.outputDir)
        assertEquals(listOf("/cache/external_inbox/1/scan.png"), intent.paths)
    }

    @Test
    fun ocrRejectsInvalidLanguagesAndTooMany() {
        val badLanguage =
            invalid(
                parse(
                    ExternalIntentParser.ACTION_OCR,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/scan.jpg",
                        ExternalIntentParser.EXTRA_LANGUAGES to "r u",
                    ),
                ),
            )
        assertEquals("BAD_ARGS", badLanguage.code)
        assertTrue(badLanguage.message.contains("языка"))

        val distinct = (0 until 17).map { index -> "l" + ('a' + index) }
        val tooManyResult =
            invalid(
                parse(
                    ExternalIntentParser.ACTION_OCR,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/scan.jpg",
                        ExternalIntentParser.EXTRA_LANGUAGES to distinct,
                    ),
                ),
            )
        assertEquals("BAD_ARGS", tooManyResult.code)
        assertTrue(tooManyResult.message.contains("16"))
    }

    @Test
    fun jsonEventEscapesStringsAndRoundTrips() {
        val intent =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_RUN_PIPELINE,
                    mapOf(
                        ExternalIntentParser.EXTRA_PIPELINE_NAME to "Пайплайн \"тест\" \\ строка",
                        ExternalIntentParser.EXTRA_INPUT_PATH to "/docs/отчёт.pdf",
                        ExternalIntentParser.EXTRA_OUTPUT_DIR to "/out/папка",
                    ),
                ),
            )
        val json = intent.toJson()
        val decoded = MiniJson.parse(json) as Map<*, *>
        assertEquals("pipeline", decoded["type"])
        assertEquals("Пайплайн \"тест\" \\ строка", decoded["pipeline_name"])
        assertEquals(listOf("/docs/отчёт.pdf"), decoded["paths"])
        assertEquals("/out/папка", decoded["output_dir"])
        assertFalse(decoded.containsKey("pipeline_id"))
        assertFalse(decoded.containsKey("target_format"))
        assertFalse(decoded.containsKey("output_format"))
        assertFalse(decoded.containsKey("languages"))
    }

    @Test
    fun convertAndOcrJsonContainTypeSpecificFields() {
        val convert =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_CONVERT,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/a.docx",
                        ExternalIntentParser.EXTRA_TARGET_FORMAT to "PDF",
                    ),
                ),
            )
        val convertMap = MiniJson.parse(convert.toJson()) as Map<*, *>
        assertEquals("convert", convertMap["type"])
        assertEquals("pdf", convertMap["target_format"])
        assertEquals(listOf("/in/a.docx"), convertMap["paths"])

        val ocr =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_OCR,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/a.jpg",
                        ExternalIntentParser.EXTRA_LANGUAGES to listOf("ru", "en"),
                    ),
                ),
            )
        val ocrMap = MiniJson.parse(ocr.toJson()) as Map<*, *>
        assertEquals("ocr", ocrMap["type"])
        assertEquals("text", ocrMap["output_format"])
        assertEquals(listOf("ru", "en"), ocrMap["languages"])
        assertFalse(ocrMap.containsKey("target_format"))
    }

    @Test
    fun limitsPipelineNameLengthAndControlCharacters() {
        val longName =
            invalid(
                parse(
                    ExternalIntentParser.ACTION_RUN_PIPELINE,
                    mapOf(
                        ExternalIntentParser.EXTRA_PIPELINE_NAME to "a".repeat(257),
                        ExternalIntentParser.EXTRA_INPUT_PATH to "/a.pdf",
                    ),
                ),
            )
        assertEquals("BAD_ARGS", longName.code)

        val controlName =
            invalid(
                parse(
                    ExternalIntentParser.ACTION_RUN_PIPELINE,
                    mapOf(
                        ExternalIntentParser.EXTRA_PIPELINE_NAME to "bad\u0007name",
                        ExternalIntentParser.EXTRA_INPUT_PATH to "/a.pdf",
                    ),
                ),
            )
        assertEquals("BAD_ARGS", controlName.code)
    }
}
