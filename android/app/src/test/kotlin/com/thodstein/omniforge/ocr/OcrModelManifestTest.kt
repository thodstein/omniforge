package com.thodstein.omniforge.ocr

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OcrModelManifestTest {
    private val fullManifest =
        """
        {
          "manifest_version": "1.0.0",
          "pipeline_name": "PP-OCRv4-OmniForge",
          "detection": { "model": "ch_PP-OCRv4_det_infer.onnx", "description": "DBNet" },
          "classifier": { "model": "ch_ppocr_mobile_v2.0_cls_infer.onnx" },
          "languages": [
            { "code": "cyrillic", "model": "cyrillic_PP-OCRv3_rec_infer.onnx", "dictionary": "cyrillic_dict.txt", "label": "Russian / Cyrillic" },
            { "code": "en", "model": "en_PP-OCRv4_rec_infer.onnx", "dictionary": "en_dict.txt", "label": "English / Latin" }
          ],
          "table_structure": { "model": "slanet_plus.onnx" }
        }
        """.trimIndent()

    @Test
    fun parsesFullManifest() {
        val manifest = OcrModelManifest.parse(fullManifest)
        assertEquals("1.0.0", manifest.manifestVersion)
        assertEquals("PP-OCRv4-OmniForge", manifest.pipelineName)
        assertEquals("ch_PP-OCRv4_det_infer.onnx", manifest.detectionModel)
        assertEquals("ch_ppocr_mobile_v2.0_cls_infer.onnx", manifest.classifierModel)
        assertEquals("slanet_plus.onnx", manifest.tableModel)
        assertEquals(2, manifest.languages.size)
        val cyrillic = manifest.languageSpec(OcrLanguage.CYRILLIC)
        assertEquals("cyrillic_PP-OCRv3_rec_infer.onnx", cyrillic.model)
        assertEquals("cyrillic_dict.txt", cyrillic.dictionary)
        val english = manifest.languageSpec(OcrLanguage.ENGLISH)
        assertEquals("en_PP-OCRv4_rec_infer.onnx", english.model)
        assertEquals("en_dict.txt", english.dictionary)
    }

    @Test
    fun parsesPartialManifestWithDefaults() {
        val manifest = OcrModelManifest.parse("""{"detection":{"model":"custom_det.onnx"}}""")
        assertEquals("custom_det.onnx", manifest.detectionModel)
        assertEquals(OcrModelManifest.CLASSIFIER_MODEL, manifest.classifierModel)
        assertEquals(OcrModelManifest.TABLE_MODEL, manifest.tableModel)
        assertNull(manifest.manifestVersion)
        assertNull(manifest.pipelineName)
        assertEquals(OcrModelManifest.CYRILLIC_MODEL, manifest.languageSpec(OcrLanguage.CYRILLIC).model)
        assertEquals(OcrModelManifest.ENGLISH_MODEL, manifest.languageSpec(OcrLanguage.ENGLISH).model)
    }

    @Test
    fun parsesUnicodeEscapesAndEscapedCharacters() {
        val json =
            "{\"pipeline_name\": \"Тест \\\"кавычки\\\" \\\\ \\u041e\\u041a\", \"detection\": {\"model\": \"m.onnx\"}}"
        val manifest = OcrModelManifest.parse(json)
        assertEquals("Тест \"кавычки\" \\ ОК", manifest.pipelineName)
    }

    @Test
    fun rejectsMalformedJsonAndManifestStructure() {
        val invalidInputs =
            listOf(
                "",
                "{",
                "[]",
                "{\"detection\": }",
                "{\"pipeline_name\": \"незакрытая}",
                "{\"languages\": {}}",
                "{\"languages\": [{\"code\": \"en\"}]}",
                "{\"languages\": [{\"code\": \"en\", \"model\": \"m\"}]}",
            )
        for (input in invalidInputs) {
            var thrown = false
            try {
                OcrModelManifest.parse(input)
            } catch (_: IllegalArgumentException) {
                thrown = true
            }
            assertTrue("Ожидалась ошибка разбора для: $input", thrown)
        }
        val trailingGarbage = "{\"detection\":{\"model\":\"m\"}} trailing"
        var thrown = false
        try {
            OcrModelManifest.parse(trailingGarbage)
        } catch (_: IllegalArgumentException) {
            thrown = true
        }
        assertTrue("Лишние символы после JSON должны отклоняться", thrown)
    }

    @Test
    fun resolveFallsBackToDefaults() {
        assertEquals(OcrModelManifest.DEFAULT, OcrModelManifest.resolve(null))
        assertEquals(OcrModelManifest.DEFAULT, OcrModelManifest.resolve("   "))
        assertEquals(OcrModelManifest.DEFAULT, OcrModelManifest.resolve("{broken"))
        val valid = OcrModelManifest.resolve(fullManifest)
        assertEquals("ch_PP-OCRv4_det_infer.onnx", valid.detectionModel)
    }

    @Test
    fun languageWireNamesAreStrict() {
        assertNull(OcrLanguage.fromWireOrNull(null))
        assertEquals(OcrLanguage.CYRILLIC, OcrLanguage.fromWireOrNull("cyrillic"))
        assertEquals(OcrLanguage.CYRILLIC, OcrLanguage.fromWireOrNull("  Cyrillic  "))
        assertEquals(OcrLanguage.ENGLISH, OcrLanguage.fromWireOrNull("english"))
        assertEquals("cyrillic", OcrLanguage.CYRILLIC.wireName)
        assertEquals("en", OcrLanguage.ENGLISH.manifestCode)
        assertNull(OcrLanguage.fromWireOrNull("en"))
        assertNull(OcrLanguage.fromWireOrNull("de"))
        assertNull(OcrLanguage.fromWireOrNull(""))
    }

    @Test
    fun requiredFilesCoverCoreAndLanguageSets() {
        val manifest = OcrModelManifest.DEFAULT
        assertEquals(
            listOf(
                OcrModelManifest.DETECTION_MODEL,
                OcrModelManifest.CYRILLIC_MODEL,
                OcrModelManifest.CYRILLIC_DICTIONARY,
            ),
            OcrModelManifest.requiredCoreFiles(manifest),
        )
        assertEquals(
            listOf(
                OcrModelManifest.DETECTION_MODEL,
                OcrModelManifest.CYRILLIC_MODEL,
                OcrModelManifest.CYRILLIC_DICTIONARY,
            ),
            OcrModelManifest.requiredLanguageFiles(manifest, OcrLanguage.CYRILLIC, includeClassifier = false),
        )
        assertEquals(
            listOf(
                OcrModelManifest.DETECTION_MODEL,
                OcrModelManifest.CYRILLIC_MODEL,
                OcrModelManifest.CYRILLIC_DICTIONARY,
                OcrModelManifest.CLASSIFIER_MODEL,
            ),
            OcrModelManifest.requiredLanguageFiles(manifest, OcrLanguage.CYRILLIC, includeClassifier = true),
        )
        assertEquals(
            listOf(
                OcrModelManifest.DETECTION_MODEL,
                OcrModelManifest.ENGLISH_MODEL,
                OcrModelManifest.ENGLISH_DICTIONARY,
            ),
            OcrModelManifest.requiredLanguageFiles(manifest, OcrLanguage.ENGLISH, includeClassifier = false),
        )
    }

    @Test
    fun availabilitySeparatesCoreAndEnglish() {
        val manifest = OcrModelManifest.DEFAULT
        val coreOnly =
            setOf(
                OcrModelManifest.DETECTION_MODEL,
                OcrModelManifest.CYRILLIC_MODEL,
                OcrModelManifest.CYRILLIC_DICTIONARY,
            )
        val core = OcrModelManifest.checkAvailability(manifest, coreOnly)
        assertTrue(core.modelsAvailable)
        assertFalse(core.englishAvailable)
        assertTrue(core.missingCore.isEmpty())
        assertEquals(
            listOf(OcrModelManifest.ENGLISH_MODEL, OcrModelManifest.ENGLISH_DICTIONARY),
            core.missingEnglish,
        )

        val all = coreOnly + setOf(OcrModelManifest.ENGLISH_MODEL, OcrModelManifest.ENGLISH_DICTIONARY)
        val complete = OcrModelManifest.checkAvailability(manifest, all)
        assertTrue(complete.modelsAvailable)
        assertTrue(complete.englishAvailable)
        assertTrue(complete.missingEnglish.isEmpty())

        val withoutDict = all - OcrModelManifest.CYRILLIC_DICTIONARY
        val broken = OcrModelManifest.checkAvailability(manifest, withoutDict)
        assertFalse(broken.modelsAvailable)
        assertFalse(broken.englishAvailable)
        assertEquals(listOf(OcrModelManifest.CYRILLIC_DICTIONARY), broken.missingCore)

        val none = OcrModelManifest.checkAvailability(manifest, emptySet())
        assertFalse(none.modelsAvailable)
        assertEquals(3, none.missingCore.size)
    }

    @Test
    fun parsesSha256ChecksumFile() {
        val hashA = "a".repeat(64)
        val hashB = "B".repeat(64)
        val text =
            listOf(
                "$hashA *ch_det.onnx",
                "$hashB  dir/en_dict.txt",
                "# комментарий",
                "",
                "short *bad.onnx",
                "${"c".repeat(63)} *bad2.onnx",
                "${"z".repeat(64)} *bad3.onnx",
            ).joinToString("\r\n")
        val parsed = OcrModelManifest.parseSha256(text)
        assertEquals(2, parsed.size)
        assertEquals(hashA, parsed["ch_det.onnx"])
        assertEquals(hashB.lowercase(), parsed["dir/en_dict.txt"])
        assertTrue(OcrModelManifest.parseSha256("").isEmpty())
    }
}
