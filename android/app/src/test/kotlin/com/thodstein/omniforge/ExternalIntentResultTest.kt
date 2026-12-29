package com.thodstein.omniforge

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class ExternalIntentResultTest {
    @Before
    fun setUp() {
        ExternalRequestBridge.clear()
    }

    @After
    fun tearDown() {
        ExternalRequestBridge.clear()
    }

    @Test
    fun successSpecContainsTextMetaStreamFlagsAndClipLabel() {
        val spec =
            ExternalResultBuilder.build(
                ok = true,
                text = "Полный распознанный текст",
                metaJson = "{\"schema_version\":\"1.0\"}",
                outputUri = "content://com.thodstein.omniforge.fileprovider/result_inbox/req-1/result.pdf",
            )
        assertEquals(ExternalResultBuilder.RESULT_CODE_OK, spec.resultCode)
        assertEquals(-1, spec.resultCode)
        assertEquals("Полный распознанный текст", spec.extras[ExternalResultBuilder.EXTRA_EXTRACTED_TEXT])
        assertEquals("{\"schema_version\":\"1.0\"}", spec.extras[ExternalResultBuilder.EXTRA_META_JSON])
        assertFalse(spec.extras.containsKey(ExternalResultBuilder.EXTRA_ERROR))
        assertEquals(ExternalResultBuilder.FLAG_GRANT_READ_URI, spec.flags)
        assertEquals(1, spec.flags)
        assertEquals(
            "content://com.thodstein.omniforge.fileprovider/result_inbox/req-1/result.pdf",
            spec.streamUri,
        )
        assertEquals(ExternalResultBuilder.CLIP_LABEL, spec.clipLabel)
        assertEquals("application/pdf", spec.mimeType)
        assertEquals("android.intent.extra.STREAM", ExternalResultBuilder.EXTRA_STREAM_NAME)
        assertEquals("extra_extracted_text", ExternalResultBuilder.EXTRA_EXTRACTED_TEXT)
        assertEquals("extra_meta_json", ExternalResultBuilder.EXTRA_META_JSON)
        assertEquals("extra_error", ExternalResultBuilder.EXTRA_ERROR)
    }

    @Test
    fun successWithoutOutputFileHasNoStreamOrFlags() {
        val spec =
            ExternalResultBuilder.build(
                ok = true,
                text = "",
                metaJson = null,
                outputUri = "  ",
            )
        assertEquals(ExternalResultBuilder.RESULT_CODE_OK, spec.resultCode)
        assertEquals(mapOf(ExternalResultBuilder.EXTRA_EXTRACTED_TEXT to ""), spec.extras)
        assertEquals(0, spec.flags)
        assertNull(spec.streamUri)
        assertNull(spec.clipLabel)
        assertNull(spec.mimeType)
    }

    @Test
    fun failureSpecHasCanceledCodeAndErrorExtra() {
        val spec =
            ExternalResultBuilder.build(
                ok = false,
                text = "не должно попасть",
                metaJson = "{\"job\":\"1\"}",
                outputUri = "content://example/file.txt",
                error = "Задание завершилось с ошибкой.",
            )
        assertEquals(ExternalResultBuilder.RESULT_CODE_CANCELED, spec.resultCode)
        assertEquals(0, spec.resultCode)
        assertEquals("Задание завершилось с ошибкой.", spec.extras[ExternalResultBuilder.EXTRA_ERROR])
        assertEquals("{\"job\":\"1\"}", spec.extras[ExternalResultBuilder.EXTRA_META_JSON])
        assertFalse(spec.extras.containsKey(ExternalResultBuilder.EXTRA_EXTRACTED_TEXT))
        assertEquals(0, spec.flags)
        assertNull(spec.streamUri)
        assertNull(spec.clipLabel)
        assertNull(spec.mimeType)

        val blankError = ExternalResultBuilder.build(ok = false, error = "   ")
        assertEquals(ExternalResultBuilder.DEFAULT_ERROR, blankError.extras[ExternalResultBuilder.EXTRA_ERROR])
    }

    @Test
    fun mimeTypesAreDetectedByExtension() {
        assertEquals("application/pdf", ExternalResultBuilder.mimeTypeFor("content://x/file.pdf?token=1"))
        assertEquals("text/plain", ExternalResultBuilder.mimeTypeFor("/cache/result.txt"))
        assertEquals("text/markdown", ExternalResultBuilder.mimeTypeFor("/cache/result.MD"))
        assertEquals("application/json", ExternalResultBuilder.mimeTypeFor("/cache/meta.json"))
        assertEquals(
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            ExternalResultBuilder.mimeTypeFor("/cache/tables.xlsx"),
        )
        assertEquals("text/csv", ExternalResultBuilder.mimeTypeFor("/cache/tables.csv"))
        assertEquals("image/png", ExternalResultBuilder.mimeTypeFor("/cache/page.png"))
        assertEquals("application/octet-stream", ExternalResultBuilder.mimeTypeFor("/cache/archive.bin"))
    }

    @Test
    fun bridgeRegistersCompletesAndCleansPendingRequests() {
        val received = mutableListOf<ExternalRequestCompletion>()
        val listener =
            object : ExternalRequestBridge.Listener {
                override fun onExternalResult(completion: ExternalRequestCompletion) {
                    received.add(completion)
                }
            }
        assertFalse(ExternalRequestBridge.register("   ", listener))
        assertTrue(ExternalRequestBridge.register("req-1", listener))
        assertFalse(
            "Повторная регистрация того же requestId запрещена",
            ExternalRequestBridge.register("req-1", listener),
        )
        assertEquals(1, ExternalRequestBridge.pendingCount())

        assertFalse(
            ExternalRequestBridge.complete(
                ExternalRequestCompletion(requestId = "unknown", ok = true, text = "x"),
            ),
        )
        assertTrue(received.isEmpty())

        assertTrue(
            ExternalRequestBridge.complete(
                ExternalRequestCompletion(
                    requestId = " req-1 ",
                    ok = true,
                    text = "Текст",
                    metaJson = "{}",
                    outputPath = "/out/result.txt",
                ),
            ),
        )
        assertEquals(1, received.size)
        assertEquals("req-1", received.single().requestId)
        assertEquals("Текст", received.single().text)
        assertEquals("{}", received.single().metaJson)
        assertEquals("/out/result.txt", received.single().outputPath)
        assertEquals(0, ExternalRequestBridge.pendingCount())

        // Повторное завершение уже завершённого запроса не доставляет результат.
        assertFalse(
            ExternalRequestBridge.complete(
                ExternalRequestCompletion(requestId = "req-1", ok = false, error = "dup"),
            ),
        )
        assertEquals(1, received.size)
    }

    @Test
    fun bridgeUnregisterOnlyRemovesMatchingListener() {
        val first =
            object : ExternalRequestBridge.Listener {
                override fun onExternalResult(completion: ExternalRequestCompletion) = Unit
            }
        val second =
            object : ExternalRequestBridge.Listener {
                override fun onExternalResult(completion: ExternalRequestCompletion) = Unit
            }
        assertTrue(ExternalRequestBridge.register("req-2", first))
        assertFalse(ExternalRequestBridge.unregister("req-2", second))
        assertEquals(1, ExternalRequestBridge.pendingCount())
        assertTrue(ExternalRequestBridge.unregister("req-2", first))
        assertEquals(0, ExternalRequestBridge.pendingCount())
        assertFalse(ExternalRequestBridge.unregister("req-2", first))
        assertFalse(
            ExternalRequestBridge.complete(
                ExternalRequestCompletion(requestId = "req-2", ok = true),
            ),
        )
    }
}
