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
        assertEquals("omniforge_request_id", ExternalIntentParser.EXTRA_REQUEST_ID)
        assertEquals("extra_return_text", ExternalIntentParser.EXTRA_RETURN_TEXT)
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

    @Test
    fun legacyActionAliasesAndExtrasMapToCanonical() {
        assertEquals(
            ExternalIntentParser.ACTION_RUN_PIPELINE,
            ExternalIntentParser.canonicalAction(ExternalIntentParser.ACTION_RUN_PIPELINE_LEGACY),
        )
        assertEquals(
            ExternalIntentParser.ACTION_CONVERT,
            ExternalIntentParser.canonicalAction(ExternalIntentParser.ACTION_CONVERT_LEGACY),
        )
        assertEquals(
            ExternalIntentParser.ACTION_OCR,
            ExternalIntentParser.canonicalAction(ExternalIntentParser.ACTION_OCR_LEGACY),
        )
        assertNull(ExternalIntentParser.canonicalAction("com.omniforge.action.OTHER"))
        assertTrue(ExternalIntentParser.isHandledAction(ExternalIntentParser.ACTION_RUN_PIPELINE_LEGACY))
        assertTrue(ExternalIntentParser.isHandledAction(ExternalIntentParser.ACTION_CONVERT_LEGACY))
        assertTrue(ExternalIntentParser.isHandledAction(ExternalIntentParser.ACTION_OCR_LEGACY))

        val pipeline =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_RUN_PIPELINE_LEGACY,
                    mapOf(
                        ExternalIntentParser.EXTRA_PRESET_ID to "  archive_document ",
                        ExternalIntentParser.EXTRA_STREAM_LIST to
                            arrayOf(
                                " content://provider/doc.pdf ",
                                "/docs/2.pdf",
                            ),
                    ),
                ),
            )
        assertEquals(ExternalIntentType.PIPELINE, pipeline.type)
        assertEquals("archive_document", pipeline.pipelineId)
        assertNull(pipeline.pipelineName)
        assertEquals(listOf("content://provider/doc.pdf", "/docs/2.pdf"), pipeline.paths)

        val canonical =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_RUN_PIPELINE,
                    mapOf(
                        ExternalIntentParser.EXTRA_PIPELINE_ID to "canonical",
                        ExternalIntentParser.EXTRA_PRESET_ID to "ignored-old",
                        ExternalIntentParser.EXTRA_INPUT_PATHS to listOf("/docs/a.pdf"),
                        ExternalIntentParser.EXTRA_STREAM_LIST to listOf("/docs/a.pdf", "/docs/b.pdf"),
                    ),
                ),
            )
        assertEquals("canonical", canonical.pipelineId)
        assertEquals(listOf("/docs/a.pdf", "/docs/b.pdf"), canonical.paths)

        val convert =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_CONVERT_LEGACY,
                    mapOf(
                        ExternalIntentParser.EXTRA_TARGET_FORMAT to "pdf",
                        ExternalIntentParser.EXTRA_STREAM_LIST to arrayOf("/in/a.docx"),
                    ),
                ),
            )
        assertEquals(ExternalIntentType.CONVERT, convert.type)
        assertEquals(listOf("/in/a.docx"), convert.paths)
        assertEquals("pdf", convert.targetFormat)
    }

    @Test
    fun languagesStringSeparatorsAndLimit() {
        fun langs(
            key: String,
            value: Any?,
        ): List<String> =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_OCR,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/scan.jpg",
                        key to value,
                    ),
                ),
            ).languages

        assertEquals(listOf("ru", "en"), langs(ExternalIntentParser.EXTRA_LANGUAGES, "ru,en"))
        assertEquals(listOf("ru", "en"), langs(ExternalIntentParser.EXTRA_LANGUAGES, "ru en"))
        assertEquals(listOf("ru", "en"), langs(ExternalIntentParser.EXTRA_LANGUAGES, "ru;en"))
        assertEquals(listOf("ru", "en", "en-us"), langs(ExternalIntentParser.EXTRA_LANGUAGES, " RU, en ; EN-US "))
        assertEquals(listOf("ru", "en"), langs(ExternalIntentParser.EXTRA_LANGUAGES, arrayOf("ru,en")))
        assertEquals(listOf("ru", "en"), langs(ExternalIntentParser.EXTRA_LANGUAGES, listOf("ru;en")))
        assertEquals(listOf("ru", "en"), langs(ExternalIntentParser.EXTRA_LANG, "ru,en"))
        assertEquals(listOf("ru", "en"), langs(ExternalIntentParser.EXTRA_LANG, arrayOf("ru", "en")))

        val invalidToken =
            invalid(
                parse(
                    ExternalIntentParser.ACTION_OCR,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/scan.jpg",
                        ExternalIntentParser.EXTRA_LANGUAGES to "ru,??",
                    ),
                ),
            )
        assertEquals("BAD_ARGS", invalidToken.code)
        assertTrue(invalidToken.message.contains("языка"))

        val seventeen = (0 until 17).joinToString(",") { index -> "l" + ('a' + index) }
        val tooMany =
            invalid(
                parse(
                    ExternalIntentParser.ACTION_OCR,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/scan.jpg",
                        ExternalIntentParser.EXTRA_LANGUAGES to seventeen,
                    ),
                ),
            )
        assertEquals("BAD_ARGS", tooMany.code)
        assertTrue(tooMany.message.contains("16"))

        val duplicateString =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_OCR,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/scan.jpg",
                        ExternalIntentParser.EXTRA_LANGUAGES to "ru,ru;RU en",
                    ),
                ),
            )
        assertEquals(listOf("ru", "en"), duplicateString.languages)
    }

    @Test
    fun legacyOcrExtrasNormalizeOutputModeAndReturnText() {
        fun format(extra: Map<String, Any?>): String =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_OCR,
                    mapOf(ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/scan.jpg") + extra,
                ),
            ).outputFormat ?: ""

        assertEquals("text", format(mapOf(ExternalIntentParser.EXTRA_OUTPUT_MODE to "PLAIN_TEXT")))
        assertEquals("searchable_pdf", format(mapOf(ExternalIntentParser.EXTRA_OUTPUT_MODE to "SEARCHABLE_PDF")))
        assertEquals("tables", format(mapOf(ExternalIntentParser.EXTRA_OUTPUT_MODE to "STRUCTURED_JSON")))
        assertEquals("tables", format(mapOf(ExternalIntentParser.EXTRA_OUTPUT_MODE to "tables")))
        assertEquals("md", format(mapOf(ExternalIntentParser.EXTRA_OUTPUT_MODE to "MD")))
        assertEquals("md", format(mapOf(ExternalIntentParser.EXTRA_OUTPUT_MODE to "markdown")))
        assertEquals(
            "text",
            format(
                mapOf(
                    ExternalIntentParser.EXTRA_OUTPUT_FORMAT to "searchable_pdf",
                    ExternalIntentParser.EXTRA_RETURN_TEXT to true,
                ),
            ),
        )
        assertEquals(
            "text",
            format(
                mapOf(
                    ExternalIntentParser.EXTRA_OUTPUT_FORMAT to "searchable_pdf",
                    ExternalIntentParser.EXTRA_RETURN_TEXT to "true",
                ),
            ),
        )
        assertEquals(
            "searchable_pdf",
            format(
                mapOf(
                    ExternalIntentParser.EXTRA_OUTPUT_FORMAT to "searchable_pdf",
                    ExternalIntentParser.EXTRA_RETURN_TEXT to false,
                ),
            ),
        )

        val badReturn =
            invalid(
                parse(
                    ExternalIntentParser.ACTION_OCR,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/scan.jpg",
                        ExternalIntentParser.EXTRA_RETURN_TEXT to "maybe",
                    ),
                ),
            )
        assertEquals("BAD_ARGS", badReturn.code)
        val badModeType =
            invalid(
                parse(
                    ExternalIntentParser.ACTION_OCR,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/scan.jpg",
                        ExternalIntentParser.EXTRA_OUTPUT_MODE to 5,
                    ),
                ),
            )
        assertEquals("BAD_ARGS", badModeType.code)
    }

    @Test
    fun deepLinkParsesContractExampleAndVariants() {
        val contractLink =
            "omniforge://pipeline/archive_document" +
                "?uri=content%3A%2F%2Fcom.myapp%2Ffiles%2Fdoc.pdf&callback=myapp%3A%2F%2Fprocessed"
        assertTrue(ExternalIntentParser.isDeepLinkData(contractLink))
        assertFalse(ExternalIntentParser.isDeepLinkData("https://example.org/pipeline"))
        val intent = parsed(ExternalIntentParser.parseDeepLink(contractLink))
        assertEquals(ExternalIntentType.PIPELINE, intent.type)
        assertEquals("archive_document", intent.pipelineId)
        assertNull(intent.pipelineName)
        assertEquals(listOf("content://com.myapp/files/doc.pdf"), intent.paths)
        assertNull(intent.outputDir)

        val upper =
            parsed(
                ExternalIntentParser.parseDeepLink(
                    "OMNIFORGE://PIPELINE/%D0%9D%D0%BE%D1%87%D0%BD%D0%BE%D0%B9" +
                        "?input=%2Fdocs%2Fa.pdf&file=%2Fdocs%2Fb.pdf&output=%2Fout&callback=ignored",
                ),
            )
        assertEquals("Ночной", upper.pipelineId)
        assertEquals(listOf("/docs/a.pdf", "/docs/b.pdf"), upper.paths)
        assertEquals("/out", upper.outputDir)

        val queryId =
            parsed(
                ExternalIntentParser.parseDeepLink(
                    "omniforge://pipeline?pipeline_name=OCR%20%D0%BF%D0%B0%D0%BA%D0%B5%D1%82" +
                        "&file=%2Fa.pdf&out=%2Fresult#fragment",
                ),
            )
        assertNull(queryId.pipelineId)
        assertEquals("OCR пакет", queryId.pipelineName)
        assertEquals(listOf("/a.pdf"), queryId.paths)
        assertEquals("/result", queryId.outputDir)

        val viaParse =
            parsed(
                ExternalIntentParser.parse(
                    ExternalIntentParser.ACTION_VIEW,
                    emptyMap(),
                    data = "omniforge://pipeline/p1?uri=content%3A%2F%2Fprovider%2F1&output=%2Fout",
                ),
            )
        assertEquals("p1", viaParse.pipelineId)
        assertEquals(listOf("content://provider/1"), viaParse.paths)
        assertEquals("/out", viaParse.outputDir)

        val noPaths = parsed(ExternalIntentParser.parseDeepLink("omniforge://pipeline/p1?callback=x"))
        assertEquals("p1", noPaths.pipelineId)
        assertTrue(noPaths.paths.isEmpty())
    }

    @Test
    fun deepLinkRejectsMalformedAndForeignLinks() {
        assertTrue(ExternalIntentParser.parseDeepLink(null) is ExternalIntentParseResult.NotHandled)
        assertTrue(ExternalIntentParser.parseDeepLink("") is ExternalIntentParseResult.NotHandled)
        assertTrue(ExternalIntentParser.parseDeepLink("https://pipeline/p1") is ExternalIntentParseResult.NotHandled)
        assertTrue(ExternalIntentParser.parseDeepLink("omniforge:/pipeline/p1") is ExternalIntentParseResult.NotHandled)
        assertTrue(
            ExternalIntentParser.parse(ExternalIntentParser.ACTION_VIEW, emptyMap(), data = "content://x/y") is
                ExternalIntentParseResult.NotHandled,
        )

        val rejected =
            listOf(
                "omniforge://other/p1?uri=%2Fa.pdf",
                "omniforge:///p1?uri=%2Fa.pdf",
                "omniforge://pipeline?uri=%2Fa.pdf",
                "omniforge://pipeline/p1/extra?uri=%2Fa.pdf",
                "omniforge://pipeline/%ZZ?uri=%2Fa.pdf",
                "omniforge://pipeline/p1?uri=%2Fbad%0Aname.pdf",
                "omniforge://pipeline/p1?uri=%E0%A4%A",
                "omniforge://pipeline/p1?uri=%2F" + "a".repeat(5000),
                "omniforge://pipeline/" + "a".repeat(257) + "?uri=%2Fa.pdf",
                "omniforge://pipeline/p1?" + (1..65).joinToString("&") { "uri=%2Ff$it.pdf" },
                "omniforge://pipeline/p1?uri=%2Fa.pdf\u0007",
            )
        for (link in rejected) {
            val result = ExternalIntentParser.parseDeepLink(link)
            assertTrue("Ожидался Invalid для $link, получено $result", result is ExternalIntentParseResult.Invalid)
            assertEquals("BAD_ARGS", (result as ExternalIntentParseResult.Invalid).code)
        }
    }

    @Test
    fun scannerActionsAndKnownExtrasAreRecognized() {
        assertTrue(ExternalIntentParser.isOpenScannerAction(ACTION_OPEN_SCANNER))
        assertTrue(ExternalIntentParser.isOpenScannerAction(ExternalIntentParser.ACTION_SCAN_DOCUMENT))
        assertTrue(ExternalIntentParser.isOpenScannerAction(ExternalIntentParser.ACTION_SCAN_DOCUMENT_LEGACY))
        assertFalse(ExternalIntentParser.isOpenScannerAction(ExternalIntentParser.ACTION_OCR))
        assertFalse(ExternalIntentParser.isOpenScannerAction(null))
        assertFalse(ExternalIntentParser.isHandledAction(ExternalIntentParser.ACTION_SCAN_DOCUMENT))
        assertFalse(ExternalIntentParser.isHandledAction(ExternalIntentParser.ACTION_VIEW))

        assertTrue(
            ExternalIntentParser.EXTERNAL_EXTRA_KEYS.containsAll(
                setOf(
                    ExternalIntentParser.EXTRA_PIPELINE_ID,
                    ExternalIntentParser.EXTRA_PIPELINE_NAME,
                    ExternalIntentParser.EXTRA_INPUT_PATHS,
                    ExternalIntentParser.EXTRA_INPUT_PATH,
                    ExternalIntentParser.EXTRA_STREAM,
                    ExternalIntentParser.EXTRA_SOURCE_PATH,
                    ExternalIntentParser.EXTRA_TARGET_FORMAT,
                    ExternalIntentParser.EXTRA_OUTPUT_FORMAT,
                    ExternalIntentParser.EXTRA_OUTPUT_DIR,
                    ExternalIntentParser.EXTRA_LANGUAGES,
                    ExternalIntentParser.EXTRA_PRESET_ID,
                    ExternalIntentParser.EXTRA_STREAM_LIST,
                    ExternalIntentParser.EXTRA_LANG,
                    ExternalIntentParser.EXTRA_OUTPUT_MODE,
                    ExternalIntentParser.EXTRA_RETURN_TEXT,
                    ExternalIntentParser.EXTRA_REQUEST_ID,
                ),
            ),
        )
    }

    @Test
    fun requestIdAndReturnTextAreParsedAndSerialized() {
        val ocr =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_OCR,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/scan.jpg",
                        ExternalIntentParser.EXTRA_OUTPUT_FORMAT to "searchable_pdf",
                        ExternalIntentParser.EXTRA_RETURN_TEXT to true,
                        ExternalIntentParser.EXTRA_REQUEST_ID to " 550e8400-e29b-41d4-a716-446655440000 ",
                    ),
                ),
            )
        assertEquals(ExternalIntentType.OCR, ocr.type)
        assertEquals("text", ocr.outputFormat)
        assertEquals(true, ocr.returnText)
        assertEquals("550e8400-e29b-41d4-a716-446655440000", ocr.requestId)
        val ocrJson = MiniJson.parse(ocr.toJson()) as Map<*, *>
        assertEquals("550e8400-e29b-41d4-a716-446655440000", ocrJson["request_id"])
        assertEquals(true, ocrJson["return_text"])
        assertEquals("text", ocrJson["output_format"])

        val plainOcr =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_OCR,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/scan.jpg",
                        ExternalIntentParser.EXTRA_OUTPUT_FORMAT to "searchable_pdf",
                        ExternalIntentParser.EXTRA_RETURN_TEXT to false,
                    ),
                ),
            )
        assertEquals("searchable_pdf", plainOcr.outputFormat)
        assertEquals(false, plainOcr.returnText)
        assertNull(plainOcr.requestId)
        val plainJson = MiniJson.parse(plainOcr.toJson()) as Map<*, *>
        assertFalse(plainJson.containsKey("request_id"))
        assertFalse(plainJson.containsKey("return_text"))

        val pipeline =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_RUN_PIPELINE,
                    mapOf(
                        ExternalIntentParser.EXTRA_PIPELINE_ID to "p1",
                        ExternalIntentParser.EXTRA_INPUT_PATH to "/docs/a.pdf",
                        ExternalIntentParser.EXTRA_REQUEST_ID to "req_123",
                    ),
                ),
            )
        assertEquals("req_123", pipeline.requestId)
        assertEquals(
            "req_123",
            (MiniJson.parse(pipeline.toJson()) as Map<*, *>)["request_id"],
        )

        val convert =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_CONVERT,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/a.docx",
                        ExternalIntentParser.EXTRA_TARGET_FORMAT to "pdf",
                        ExternalIntentParser.EXTRA_REQUEST_ID to "req-2",
                    ),
                ),
            )
        assertEquals("req-2", convert.requestId)
        assertEquals(false, convert.returnText)
    }

    @Test
    fun invalidRequestIdIsRejected() {
        val badValues: List<Any?> =
            listOf(
                42,
                "bad id",
                "a".repeat(65),
                "req/1",
                "req\u0007",
            )
        for (bad in badValues) {
            val result =
                parse(
                    ExternalIntentParser.ACTION_OCR,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/scan.jpg",
                        ExternalIntentParser.EXTRA_REQUEST_ID to bad,
                    ),
                )
            assertEquals("Ожидался Invalid для $bad", "BAD_ARGS", invalid(result).code)
        }
        val blank =
            parsed(
                parse(
                    ExternalIntentParser.ACTION_OCR,
                    mapOf(
                        ExternalIntentParser.EXTRA_SOURCE_PATH to "/in/scan.jpg",
                        ExternalIntentParser.EXTRA_REQUEST_ID to "   ",
                    ),
                ),
            )
        assertNull(blank.requestId)
    }
}
