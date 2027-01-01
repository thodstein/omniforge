package com.thodstein.omniforge.pdf

import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSStream
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDDocumentInformation
import com.tom_roush.pdfbox.pdmodel.PDDocumentNameDictionary
import com.tom_roush.pdfbox.pdmodel.PDEmbeddedFilesNameTreeNode
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.PDResources
import com.tom_roush.pdfbox.pdmodel.common.PDMetadata
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.common.filespecification.PDComplexFileSpecification
import com.tom_roush.pdfbox.pdmodel.common.filespecification.PDEmbeddedFile
import com.tom_roush.pdfbox.pdmodel.graphics.form.PDFormXObject
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAnnotation
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAnnotationSquareCircle
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAnnotationWidget
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAppearanceDictionary
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDAcroForm
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDField
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDRadioButton
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.File
import java.nio.ByteBuffer
import java.util.Base64
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * JVM-проверка диспетчера `PdfToolsController`: контракт MethodChannel,
 * коды ошибок и PDF-операции, не требующие Android Bitmap/PdfRenderer/шрифтов
 * из assets (информация, геометрия, склейка, план страниц, шифрование,
 * метаданные, PDF/A, формы). Рендеринг и сжатие изображений проверяются на устройстве.
 */
class PdfToolsControllerTest {
    private lateinit var dir: File
    private lateinit var controller: PdfToolsController

    @Before
    fun setUp() {
        dir = File(System.getProperty("java.io.tmpdir"), "omniforge-pdf-controller-${System.nanoTime()}")
        dir.mkdirs()
        controller = PdfToolsController(FakeMessenger()) { action -> action() }
    }

    @After
    fun tearDown() {
        controller.dispose()
        dir.deleteRecursively()
    }

    private fun call(
        method: String,
        args: Map<String, Any?>? = null,
    ): CapturingResult {
        val result = CapturingResult()
        controller.onMethodCall(MethodCall(method, args), result)
        return result.await()
    }

    private fun createPdf(
        name: String,
        vararg pages: PageSpec,
        configure: (PDDocument) -> Unit = {},
    ): File {
        val file = File(dir, name)
        val doc = PDDocument()
        try {
            for (spec in pages) {
                val page = PDPage(PDRectangle(0f, 0f, spec.width, spec.height))
                if (spec.crop != null) page.setCropBox(spec.crop)
                if (spec.rotation != 0) page.rotation = spec.rotation
                doc.addPage(page)
            }
            configure(doc)
            doc.save(file)
        } finally {
            doc.close()
        }
        return file
    }

    private data class PageSpec(
        val width: Float,
        val height: Float,
        val crop: PDRectangle? = null,
        val rotation: Int = 0,
    )

    @Test
    fun pingReturnsEngineAndVersion() {
        val result = call("ping")
        assertNull(result.errorCode)
        val payload = result.successValue as Map<*, *>
        assertEquals("PDFBox-Android", payload["engine"])
        assertTrue((payload["version"] as String).isNotBlank())
    }

    @Test
    fun unknownMethodReturnsUnsupported() {
        val result = call("doesNotExist")
        assertEquals("UNSUPPORTED", result.errorCode)
    }

    @Test
    fun cancelReturnsSuccessForUnknownToken() {
        val result = call("cancel", mapOf("token" to "unknown-token"))
        assertNull(result.errorCode)
        assertNull(result.successValue)
    }

    @Test
    fun infoReturnsPageCountMetadataAndVersion() {
        val file =
            createPdf("info.pdf", PageSpec(100f, 200f), PageSpec(300f, 400f)) { doc ->
                val info = PDDocumentInformation()
                info.title = "Заголовок"
                info.author = "Автор"
                info.creator = "OmniForge"
                doc.documentInformation = info
            }
        val result = call("info", mapOf("path" to file.absolutePath))
        assertNull(result.errorMessage, result.errorCode)
        val payload = result.successValue as Map<*, *>
        assertEquals(2, payload["pageCount"])
        assertEquals(false, payload["encrypted"])
        assertTrue(Regex("\\d+\\.\\d+").matches(payload["version"] as String))
        val metadata = payload["metadata"] as Map<*, *>
        assertEquals("Заголовок", metadata["title"])
        assertEquals("Автор", metadata["author"])
        assertEquals("OmniForge", metadata["creator"])
        assertFalse(metadata.containsKey("subject"))
    }

    @Test
    fun infoRequiresPasswordForEncryptedPdf() {
        val plain = createPdf("plain-enc.pdf", PageSpec(100f, 200f))
        val encrypted = File(dir, "encrypted.pdf")
        val encryptResult =
            call(
                "encrypt",
                mapOf(
                    "source" to plain.absolutePath,
                    "target" to encrypted.absolutePath,
                    "userPassword" to "secret",
                    "ownerPassword" to "owner",
                ),
            )
        assertNull(encryptResult.errorMessage, encryptResult.errorCode)
        val withoutPassword = call("info", mapOf("path" to encrypted.absolutePath))
        assertEquals("PASSWORD_REQUIRED", withoutPassword.errorCode)
        val wrongPassword = call("info", mapOf("path" to encrypted.absolutePath, "password" to "wrong"))
        assertEquals("PASSWORD_REQUIRED", wrongPassword.errorCode)
        val withPassword = call("info", mapOf("path" to encrypted.absolutePath, "password" to "secret"))
        assertNull(withPassword.errorMessage, withPassword.errorCode)
        val payload = withPassword.successValue as Map<*, *>
        assertEquals(true, payload["encrypted"])
        assertEquals(1, payload["pageCount"])
    }

    @Test
    fun pageGeometriesReportsDisplayedSizesAndCropBox() {
        val file =
            createPdf(
                "geometry.pdf",
                PageSpec(200f, 400f, PDRectangle(10f, 20f, 180f, 360f), rotation = 90),
                PageSpec(300f, 500f),
                PageSpec(300f, 500f, rotation = 180),
                PageSpec(300f, 500f, rotation = 270),
            )
        val result = call("pageGeometries", mapOf("path" to file.absolutePath))
        assertNull(result.errorMessage, result.errorCode)
        val pages = result.successValue as List<*>
        assertEquals(4, pages.size)
        val first = pages[0] as Map<*, *>
        assertEquals(360.0, first["width"] as Double, 0.01)
        assertEquals(180.0, first["height"] as Double, 0.01)
        assertEquals(90, first["rotation"])
        assertEquals(listOf(0.0, 0.0, 200.0, 400.0), first["mediaBox"])
        assertEquals(listOf(10.0, 20.0, 190.0, 380.0), first["cropBox"])
        val second = pages[1] as Map<*, *>
        assertEquals(300.0, second["width"] as Double, 0.01)
        assertEquals(500.0, second["height"] as Double, 0.01)
        assertEquals(0, second["rotation"])
        assertNull(second["cropBox"])
        val third = pages[2] as Map<*, *>
        assertEquals(300.0, third["width"] as Double, 0.01)
        assertEquals(500.0, third["height"] as Double, 0.01)
        assertEquals(180, third["rotation"])
        val fourth = pages[3] as Map<*, *>
        assertEquals(500.0, fourth["width"] as Double, 0.01)
        assertEquals(300.0, fourth["height"] as Double, 0.01)
        assertEquals(270, fourth["rotation"])
    }

    @Test
    fun mergeCombinesInputs() {
        val first = createPdf("merge-a.pdf", PageSpec(100f, 200f))
        val second = createPdf("merge-b.pdf", PageSpec(300f, 400f), PageSpec(500f, 600f))
        val target = File(dir, "merged.pdf")
        val result =
            call(
                "merge",
                mapOf(
                    "inputs" to listOf(first.absolutePath, second.absolutePath),
                    "target" to target.absolutePath,
                ),
            )
        assertNull(result.errorMessage, result.errorCode)
        assertEquals(target.absolutePath, result.successValue)
        val doc = PDDocument.load(target, "")
        try {
            assertEquals(3, doc.numberOfPages)
            assertEquals(100f, doc.getPage(0).mediaBox.width, 0.01f)
            assertEquals(300f, doc.getPage(1).mediaBox.width, 0.01f)
            assertEquals(500f, doc.getPage(2).mediaBox.width, 0.01f)
        } finally {
            doc.close()
        }
        val empty = call("merge", mapOf("inputs" to emptyList<String>(), "target" to target.absolutePath))
        assertEquals("BAD_ARGS", empty.errorCode)
    }

    @Test
    fun extractPagesSupportsDuplicatesAndOrder() {
        val source =
            createPdf(
                "extract-src.pdf",
                PageSpec(100f, 200f),
                PageSpec(200f, 300f),
                PageSpec(300f, 400f),
            )
        val target = File(dir, "extract-out.pdf")
        val result =
            call(
                "extractPages",
                mapOf(
                    "source" to source.absolutePath,
                    "pages" to listOf(2, 0, 2),
                    "target" to target.absolutePath,
                ),
            )
        assertNull(result.errorMessage, result.errorCode)
        val doc = PDDocument.load(target, "")
        try {
            assertEquals(3, doc.numberOfPages)
            assertEquals(300f, doc.getPage(0).mediaBox.width, 0.01f)
            assertEquals(100f, doc.getPage(1).mediaBox.width, 0.01f)
            assertEquals(300f, doc.getPage(2).mediaBox.width, 0.01f)
        } finally {
            doc.close()
        }
        val outOfRange =
            call(
                "extractPages",
                mapOf(
                    "source" to source.absolutePath,
                    "pages" to listOf(5),
                    "target" to File(dir, "bad.pdf").absolutePath,
                ),
            )
        assertEquals("BAD_ARGS", outOfRange.errorCode)
    }

    @Test
    fun applyPagePlanBuildsBlankRotatedCroppedAndNormalizedPages() {
        val source = createPdf("plan-src.pdf", PageSpec(100f, 200f), PageSpec(300f, 400f))
        val target = File(dir, "plan-out.pdf")
        val plan =
            listOf(
                mapOf("sourcePage" to 1, "rotation" to 90),
                mapOf(
                    "sourcePage" to null,
                    "blankSize" to mapOf("width" to 200.0, "height" to 300.0),
                    "background" to "grid",
                ),
                mapOf(
                    "sourcePage" to 0,
                    "crop" to mapOf("left" to 10.0, "top" to 20.0, "right" to 30.0, "bottom" to 40.0),
                ),
                mapOf(
                    "sourcePage" to 1,
                    "normalize" to mapOf("width" to 200.0, "height" to 200.0),
                ),
                mapOf(
                    "sourcePage" to null,
                    "blankSize" to mapOf("width" to 200.0, "height" to 300.0),
                    "background" to "ruled",
                    "rotation" to 90,
                ),
            )
        val result =
            call(
                "applyPagePlan",
                mapOf("source" to source.absolutePath, "target" to target.absolutePath, "plan" to plan),
            )
        assertNull(result.errorMessage, result.errorCode)
        val doc = PDDocument.load(target, "")
        try {
            assertEquals(5, doc.numberOfPages)
            val rotated = doc.getPage(0)
            assertEquals(90, rotated.rotation)
            assertEquals(300f, rotated.mediaBox.width, 0.01f)
            assertEquals(400f, rotated.mediaBox.height, 0.01f)
            val blankGrid = doc.getPage(1)
            assertEquals(0, blankGrid.rotation)
            assertEquals(200f, blankGrid.mediaBox.width, 0.01f)
            assertEquals(300f, blankGrid.mediaBox.height, 0.01f)
            assertTrue(blankGrid.hasContents())
            val cropped = doc.getPage(2)
            assertEquals(10f, cropped.cropBox.lowerLeftX, 0.01f)
            assertEquals(40f, cropped.cropBox.lowerLeftY, 0.01f)
            assertEquals(70f, cropped.cropBox.upperRightX, 0.01f)
            assertEquals(180f, cropped.cropBox.upperRightY, 0.01f)
            val normalized = doc.getPage(3)
            assertEquals(200f, normalized.mediaBox.width, 0.01f)
            assertEquals(200f, normalized.mediaBox.height, 0.01f)
            assertEquals(0, normalized.rotation)
            assertFalse(normalized.cosObject.containsKey(COSName.CROP_BOX))
            assertFalse(normalized.cosObject.containsKey(COSName.ROTATE))
            assertTrue(normalized.hasContents())
            val blankRuled = doc.getPage(4)
            assertEquals(90, blankRuled.rotation)
            assertEquals(200f, blankRuled.mediaBox.width, 0.01f)
            assertEquals(300f, blankRuled.mediaBox.height, 0.01f)
            assertTrue(blankRuled.hasContents())
        } finally {
            doc.close()
        }
    }

    @Test
    fun applyPagePlanRejectsInvalidPlan() {
        val source = createPdf("plan-bad-src.pdf", PageSpec(100f, 200f))
        val target = File(dir, "plan-bad-out.pdf").absolutePath
        val empty =
            call(
                "applyPagePlan",
                mapOf("source" to source.absolutePath, "target" to target, "plan" to emptyList<Any>()),
            )
        assertEquals("BAD_ARGS", empty.errorCode)
        val outOfRange =
            call(
                "applyPagePlan",
                mapOf(
                    "source" to source.absolutePath,
                    "target" to target,
                    "plan" to listOf(mapOf("sourcePage" to 5)),
                ),
            )
        assertEquals("BAD_ARGS", outOfRange.errorCode)
        val negativeCrop =
            call(
                "applyPagePlan",
                mapOf(
                    "source" to source.absolutePath,
                    "target" to target,
                    "plan" to
                        listOf(
                            mapOf(
                                "sourcePage" to 0,
                                "crop" to mapOf("left" to -1.0, "top" to 0.0, "right" to 0.0, "bottom" to 0.0),
                            ),
                        ),
                ),
            )
        assertEquals("BAD_ARGS", negativeCrop.errorCode)
        val badRotation =
            call(
                "applyPagePlan",
                mapOf(
                    "source" to source.absolutePath,
                    "target" to target,
                    "plan" to listOf(mapOf("sourcePage" to 0, "rotation" to 45)),
                ),
            )
        assertEquals("BAD_ARGS", badRotation.errorCode)
        val badBackground =
            call(
                "applyPagePlan",
                mapOf(
                    "source" to source.absolutePath,
                    "target" to target,
                    "plan" to listOf(mapOf("sourcePage" to null, "background" to "stripes")),
                ),
            )
        assertEquals("BAD_ARGS", badBackground.errorCode)
    }

    @Test
    fun encryptDecryptAndPermissions() {
        val plain = createPdf("enc-plain.pdf", PageSpec(200f, 300f))
        val encrypted = File(dir, "enc-encrypted.pdf")
        val decrypted = File(dir, "enc-decrypted.pdf")
        val permissions =
            mapOf(
                "print" to false,
                "printHighQuality" to false,
                "copy" to false,
                "modify" to false,
                "annotate" to false,
                "forms" to false,
                "assemble" to false,
                "accessibility" to true,
            )
        val encryptResult =
            call(
                "encrypt",
                mapOf(
                    "source" to plain.absolutePath,
                    "target" to encrypted.absolutePath,
                    "userPassword" to "user-pass",
                    "ownerPassword" to "owner-pass",
                    "permissions" to permissions,
                ),
            )
        assertNull(encryptResult.errorMessage, encryptResult.errorCode)
        val loaded = PDDocument.load(encrypted, "user-pass")
        try {
            assertTrue(loaded.isEncrypted)
            assertFalse(loaded.currentAccessPermission.canPrint())
            assertFalse(loaded.currentAccessPermission.canExtractContent())
            assertFalse(loaded.currentAccessPermission.canFillInForm())
            assertTrue(loaded.currentAccessPermission.canExtractForAccessibility())
        } finally {
            loaded.close()
        }
        val wrongDecrypt =
            call(
                "decrypt",
                mapOf(
                    "source" to encrypted.absolutePath,
                    "target" to decrypted.absolutePath,
                    "password" to "wrong",
                ),
            )
        assertEquals("PASSWORD_REQUIRED", wrongDecrypt.errorCode)
        val decryptResult =
            call(
                "decrypt",
                mapOf(
                    "source" to encrypted.absolutePath,
                    "target" to decrypted.absolutePath,
                    "password" to "user-pass",
                ),
            )
        assertNull(decryptResult.errorMessage, decryptResult.errorCode)
        val reloaded = PDDocument.load(decrypted, "")
        try {
            assertFalse(reloaded.isEncrypted)
            assertEquals(1, reloaded.numberOfPages)
        } finally {
            reloaded.close()
        }
    }

    @Test
    fun sanitizeMetadataClearsInfoAndXmp() {
        val source =
            createPdf("sanitize-src.pdf", PageSpec(100f, 200f)) { doc ->
                val info = PDDocumentInformation()
                info.title = "Секретный заголовок"
                info.author = "Автор"
                doc.documentInformation = info
                val metadata = PDMetadata(doc)
                metadata.importXMPMetadata("<x:xmpmeta/>".toByteArray(Charsets.UTF_8))
                doc.documentCatalog.metadata = metadata
            }
        val target = File(dir, "sanitize-out.pdf")
        val result =
            call(
                "sanitizeMetadata",
                mapOf("source" to source.absolutePath, "target" to target.absolutePath),
            )
        assertNull(result.errorMessage, result.errorCode)
        val doc = PDDocument.load(target, "")
        try {
            assertNull(doc.documentInformation.title)
            assertNull(doc.documentInformation.author)
            assertNull(doc.documentCatalog.metadata)
        } finally {
            doc.close()
        }
    }

    @Test
    fun readMetadataUpdateMetadataStripAndRemoveAttachments() {
        val source =
            createPdf("metadata-src.pdf", PageSpec(100f, 200f)) { doc ->
                val info = PDDocumentInformation()
                info.title = "Исходный заголовок"
                info.author = "Старый автор"
                info.creator = "OldCreator"
                doc.documentInformation = info
                val metadata = PDMetadata(doc)
                metadata.importXMPMetadata("<x:xmpmeta><old/></x:xmpmeta>".toByteArray(Charsets.UTF_8))
                doc.documentCatalog.metadata = metadata
            }
        val read = call("readMetadata", mapOf("path" to source.absolutePath))
        assertNull(read.errorMessage, read.errorCode)
        val readPayload = read.successValue as Map<*, *>
        assertEquals(true, readPayload["hasXmp"])
        val readMeta = readPayload["metadata"] as Map<*, *>
        assertEquals("Исходный заголовок", readMeta["title"])
        assertEquals("Старый автор", readMeta["author"])
        assertEquals("OldCreator", readMeta["creator"])

        val updated = File(dir, "metadata-updated.pdf")
        val update =
            call(
                "updateMetadata",
                mapOf(
                    "source" to source.absolutePath,
                    "target" to updated.absolutePath,
                    "fields" to
                        mapOf(
                            "title" to "Новый заголовок",
                            "author" to "",
                            "subject" to "Тема",
                            "keywords" to "альфа, бета",
                            "modDate" to "D:20261229120000Z",
                        ),
                ),
            )
        assertNull(update.errorMessage, update.errorCode)
        val doc = PDDocument.load(updated, "")
        try {
            assertFalse(doc.isEncrypted)
            assertEquals("Новый заголовок", doc.documentInformation.title)
            assertNull(doc.documentInformation.author)
            assertEquals("Тема", doc.documentInformation.subject)
            assertEquals("альфа, бета", doc.documentInformation.keywords)
            assertEquals("OldCreator", doc.documentInformation.creator)
            assertEquals(
                "D:20261229120000Z",
                doc.documentInformation.cosObject.getString(COSName.MOD_DATE),
            )
            val xmp = doc.documentCatalog.metadata
            assertNotNull(xmp)
            val xmpText = xmp!!.exportXMPMetadata().use { it.readBytes().toString(Charsets.UTF_8) }
            assertTrue(xmpText.contains("dc:title"))
            assertTrue(xmpText.contains("Новый заголовок"))
            assertTrue(xmpText.contains("pdf:Keywords"))
            assertFalse(xmpText.contains("Старый автор"))
        } finally {
            doc.close()
        }
        val readUpdated = call("readMetadata", mapOf("path" to updated.absolutePath))
        assertNull(readUpdated.errorMessage, readUpdated.errorCode)
        val updatedPayload = readUpdated.successValue as Map<*, *>
        val updatedMeta = updatedPayload["metadata"] as Map<*, *>
        assertEquals("Новый заголовок", updatedMeta["title"])
        assertFalse(updatedMeta.containsKey("author"))
        assertEquals("Тема", updatedMeta["subject"])

        val stripped = File(dir, "metadata-stripped.pdf")
        val strip =
            call(
                "updateMetadata",
                mapOf(
                    "source" to updated.absolutePath,
                    "target" to stripped.absolutePath,
                    "stripAll" to true,
                    "fields" to mapOf("title" to "Только заголовок"),
                ),
            )
        assertNull(strip.errorMessage, strip.errorCode)
        val stripDoc = PDDocument.load(stripped, "")
        try {
            assertEquals("Только заголовок", stripDoc.documentInformation.title)
            assertNull(stripDoc.documentInformation.subject)
            assertNull(stripDoc.documentInformation.creator)
            assertNotNull(stripDoc.documentCatalog.metadata)
        } finally {
            stripDoc.close()
        }

        val empty = File(dir, "metadata-empty.pdf")
        val stripAll =
            call(
                "updateMetadata",
                mapOf(
                    "source" to updated.absolutePath,
                    "target" to empty.absolutePath,
                    "stripAll" to true,
                ),
            )
        assertNull(stripAll.errorMessage, stripAll.errorCode)
        val emptyDoc = PDDocument.load(empty, "")
        try {
            assertNull(emptyDoc.documentInformation.title)
            assertNull(emptyDoc.documentCatalog.metadata)
        } finally {
            emptyDoc.close()
        }
        val readEmpty = call("readMetadata", mapOf("path" to empty.absolutePath))
        assertNull(readEmpty.errorMessage, readEmpty.errorCode)
        val emptyPayload = readEmpty.successValue as Map<*, *>
        assertEquals(false, emptyPayload["hasXmp"])
        assertTrue((emptyPayload["metadata"] as Map<*, *>).isEmpty())

        val withAttachments = createResourcesPdf("metadata-attachments.pdf")
        val noAttachments = File(dir, "metadata-no-attachments.pdf")
        val removeAtt =
            call(
                "updateMetadata",
                mapOf(
                    "source" to withAttachments.absolutePath,
                    "target" to noAttachments.absolutePath,
                    "removeAttachments" to true,
                ),
            )
        assertNull(removeAtt.errorMessage, removeAtt.errorCode)
        val listed = call("listAttachments", mapOf("path" to noAttachments.absolutePath))
        assertNull(listed.errorMessage, listed.errorCode)
        assertTrue((listed.successValue as List<*>).isEmpty())

        val badField =
            call(
                "updateMetadata",
                mapOf(
                    "source" to source.absolutePath,
                    "target" to File(dir, "bad.pdf").absolutePath,
                    "fields" to mapOf("unknown" to "x"),
                ),
            )
        assertEquals("BAD_ARGS", badField.errorCode)
        val noAction =
            call(
                "updateMetadata",
                mapOf(
                    "source" to source.absolutePath,
                    "target" to File(dir, "noop.pdf").absolutePath,
                ),
            )
        assertEquals("BAD_ARGS", noAction.errorCode)
        val sameTarget =
            call(
                "updateMetadata",
                mapOf(
                    "source" to source.absolutePath,
                    "target" to source.absolutePath,
                    "stripAll" to true,
                ),
            )
        assertEquals("BAD_ARGS", sameTarget.errorCode)
    }

    @Test
    fun flattenAnnotationsFormsAndRemoveAnnotations() {
        val annotated = File(dir, "flatten-annotations.pdf")
        val sourceDoc = PDDocument()
        try {
            val page = PDPage(PDRectangle(0f, 0f, 200f, 200f))
            sourceDoc.addPage(page)
            val square = PDAnnotationSquareCircle(PDAnnotationSquareCircle.SUB_TYPE_SQUARE)
            square.rectangle = PDRectangle(20f, 20f, 120f, 120f)
            page.annotations = listOf<PDAnnotation>(square)
            sourceDoc.save(annotated)
        } finally {
            sourceDoc.close()
        }
        val flat = File(dir, "flattened-annotations.pdf")
        val result =
            call(
                "flattenPdf",
                mapOf(
                    "source" to annotated.absolutePath,
                    "target" to flat.absolutePath,
                    "annotations" to true,
                    "forms" to false,
                ),
            )
        assertNull(result.errorMessage, result.errorCode)
        val doc = PDDocument.load(flat, "")
        try {
            assertEquals(1, doc.numberOfPages)
            val page = doc.getPage(0)
            assertTrue(page.annotations.isEmpty())
            assertTrue(page.hasContents())
            assertNotNull(page.resources)
        } finally {
            doc.close()
        }

        val mixed = File(dir, "flatten-mixed.pdf")
        val mixedDoc = PDDocument()
        try {
            val page = PDPage(PDRectangle(0f, 0f, 200f, 200f))
            mixedDoc.addPage(page)
            val square = PDAnnotationSquareCircle(PDAnnotationSquareCircle.SUB_TYPE_SQUARE)
            square.rectangle = PDRectangle(20f, 20f, 120f, 120f)
            val widget = PDAnnotationWidget()
            widget.rectangle = PDRectangle(20f, 140f, 120f, 160f)
            page.annotations = listOf<PDAnnotation>(square, widget)
            mixedDoc.save(mixed)
        } finally {
            mixedDoc.close()
        }
        val removed = File(dir, "flatten-removed.pdf")
        val removedResult =
            call(
                "flattenPdf",
                mapOf(
                    "source" to mixed.absolutePath,
                    "target" to removed.absolutePath,
                    "annotations" to false,
                    "forms" to false,
                    "removeAnnotations" to true,
                ),
            )
        assertNull(removedResult.errorMessage, removedResult.errorCode)
        val removedDoc = PDDocument.load(removed, "")
        try {
            val annotations = removedDoc.getPage(0).annotations
            assertEquals(1, annotations.size)
            assertEquals(PDAnnotationWidget.SUB_TYPE, annotations[0].subtype)
        } finally {
            removedDoc.close()
        }

        // Объединение AcroForm в JVM-тесте не проверяем: PDFBox-Android
        // подгружает Standard 14 AFM из Android assets, недоступных на JVM
        // (см. комментарий ниже). Оно покрыто тестами Windows/Android-канала.

        val none =
            call(
                "flattenPdf",
                mapOf(
                    "source" to annotated.absolutePath,
                    "target" to File(dir, "flatten-none.pdf").absolutePath,
                    "annotations" to false,
                    "forms" to false,
                ),
            )
        assertEquals("BAD_ARGS", none.errorCode)
        val same =
            call(
                "flattenPdf",
                mapOf(
                    "source" to annotated.absolutePath,
                    "target" to annotated.absolutePath,
                ),
            )
        assertEquals("BAD_ARGS", same.errorCode)
    }

    @Test
    fun linearizeRepairAndValidate() {
        val source = createPdf("repair-src.pdf", PageSpec(100f, 200f))
        val linearized = File(dir, "linearized.pdf")
        val linearizeResult =
            call("linearize", mapOf("source" to source.absolutePath, "target" to linearized.absolutePath))
        assertEquals("UNSUPPORTED", linearizeResult.errorCode)
        assertTrue(
            "Ожидалось понятное сообщение о неподдерживаемой линеаризации: ${linearizeResult.errorMessage}",
            linearizeResult.errorMessage.orEmpty().contains("Линеаризация PDF (Fast Web View) не поддерживается на Android"),
        )
        assertFalse("Линеаризация не должна создавать фиктивную копию", linearized.exists())
        val repaired = File(dir, "repaired.pdf")
        val repairResult =
            call("repair", mapOf("source" to source.absolutePath, "target" to repaired.absolutePath))
        assertNull(repairResult.errorMessage, repairResult.errorCode)
        val valid = call("validate", mapOf("path" to repaired.absolutePath))
        assertEquals(true, valid.successValue)
        val broken = File(dir, "broken.pdf")
        broken.writeText("это не PDF-документ")
        val invalid = call("validate", mapOf("path" to broken.absolutePath))
        assertEquals(false, invalid.successValue)
        val repairBroken =
            call("repair", mapOf("source" to broken.absolutePath, "target" to File(dir, "x.pdf").absolutePath))
        assertEquals("ENGINE_ERROR", repairBroken.errorCode)
    }

    @Test
    fun convertToPdfAAddsXmpAndOutputIntent() {
        val source = createPdf("pdfa-src.pdf", PageSpec(200f, 300f))
        val target = File(dir, "pdfa-out.pdf")
        val icc = ByteArray(64) { (it + 1).toByte() }
        val iccBase64 = Base64.getEncoder().encodeToString(icc)
        val result =
            call(
                "convertToPdfA",
                mapOf(
                    "source" to source.absolutePath,
                    "target" to target.absolutePath,
                    "conformance" to "2b",
                    "iccBytesBase64" to iccBase64,
                ),
            )
        assertNull(result.errorMessage, result.errorCode)
        val raw = String(target.readBytes(), Charsets.ISO_8859_1)
        assertTrue(raw.contains("/GTS_PDFA1"))
        assertTrue(raw.contains("/DestOutputProfile"))
        assertTrue(raw.contains("pdfaid:part"))
        assertTrue(raw.contains("pdfaid:conformance"))
        val doc = PDDocument.load(target, "")
        try {
            assertFalse(doc.isEncrypted)
            assertNotNull(doc.documentCatalog.metadata)
            assertEquals(1, doc.documentCatalog.outputIntents.size)
            assertEquals(
                3,
                doc.documentCatalog.outputIntents[0]
                    .destOutputIntent
                    .getInt(COSName.N),
            )
            assertNull(doc.documentInformation.title)
        } finally {
            doc.close()
        }
        val badConformance =
            call(
                "convertToPdfA",
                mapOf(
                    "source" to source.absolutePath,
                    "target" to File(dir, "pdfa-bad.pdf").absolutePath,
                    "conformance" to "9z",
                    "iccBytesBase64" to iccBase64,
                ),
            )
        assertEquals("BAD_ARGS", badConformance.errorCode)
        val missingIcc =
            call(
                "convertToPdfA",
                mapOf(
                    "source" to source.absolutePath,
                    "target" to File(dir, "pdfa-bad2.pdf").absolutePath,
                    "conformance" to "2b",
                ),
            )
        assertEquals("BAD_ARGS", missingIcc.errorCode)
    }

    private fun createMarkerPdf(
        name: String,
        markerSizes: List<Float>,
    ): File {
        val file = File(dir, name)
        val doc = PDDocument()
        try {
            for (size in markerSizes) {
                val page = PDPage(PDRectangle(0f, 0f, 100f, 100f))
                doc.addPage(page)
                PDPageContentStream(doc, page).use { stream ->
                    stream.setNonStrokingColor(1f, 0f, 0f)
                    stream.addRect(0f, 0f, size, size)
                    stream.fill()
                }
            }
            doc.save(file)
        } finally {
            doc.close()
        }
        return file
    }

    private fun pageFormContent(
        doc: PDDocument,
        pageIndex: Int,
    ): String {
        val resources = doc.getPage(pageIndex).resources ?: return ""
        val content = StringBuilder()
        for (name in resources.xObjectNames) {
            val xObject = resources.getXObject(name)
            if (xObject is PDFormXObject) {
                xObject.contentStream.createInputStream().use { stream ->
                    content.append(String(stream.readBytes(), Charsets.ISO_8859_1))
                }
            }
        }
        return content.toString()
    }

    @Test
    fun overlayCyclesMultiPageOverlayAcrossBasePages() {
        // Текст в JVM-тесте недоступен (шрифты PDFBox-Android берутся из assets),
        // поэтому страницы оверлея различаются векторными маркерами 11×11 и 22×22.
        val base = createPdf("ov-base.pdf", PageSpec(100f, 100f), PageSpec(100f, 100f), PageSpec(100f, 100f))
        val overlay = createMarkerPdf("ov-two.pdf", listOf(11f, 22f))
        val target = File(dir, "ov-cycled.pdf")
        val result =
            call(
                "overlay",
                mapOf(
                    "base" to base.absolutePath,
                    "overlay" to overlay.absolutePath,
                    "target" to target.absolutePath,
                    "underlay" to false,
                ),
            )
        assertNull(result.errorMessage, result.errorCode)
        val doc = PDDocument.load(target, "")
        try {
            assertEquals(3, doc.numberOfPages)
            val first = pageFormContent(doc, 0)
            val second = pageFormContent(doc, 1)
            val third = pageFormContent(doc, 2)
            assertTrue("Страница 1 должна получить overlay page 1: $first", first.contains("11 11 re"))
            assertTrue("Страница 2 должна получить overlay page 2: $second", second.contains("22 22 re"))
            assertTrue("Страница 3 должна получить overlay page 1 (цикл): $third", third.contains("11 11 re"))
            assertFalse(
                "Цикл не должен подставлять вторую страницу оверлея на страницу 3: $third",
                third.contains("22 22 re"),
            )
        } finally {
            doc.close()
        }
    }

    @Test
    fun overlayRepeatsSinglePageOnSelectedRange() {
        val base = createPdf("ov1-base.pdf", PageSpec(100f, 100f), PageSpec(100f, 100f), PageSpec(100f, 100f))
        val overlay = createMarkerPdf("ov1-single.pdf", listOf(33f))
        val target = File(dir, "ov1-range.pdf")
        val result =
            call(
                "overlay",
                mapOf(
                    "base" to base.absolutePath,
                    "overlay" to overlay.absolutePath,
                    "target" to target.absolutePath,
                    "fromPage" to 1,
                    "toPage" to 2,
                ),
            )
        assertNull(result.errorMessage, result.errorCode)
        val doc = PDDocument.load(target, "")
        try {
            assertEquals(3, doc.numberOfPages)
            assertFalse(
                "Страница вне диапазона не должна получать оверлей",
                pageFormContent(doc, 0).contains("33 33 re"),
            )
            assertTrue("Страница 2 диапазона должна получить оверлей", pageFormContent(doc, 1).contains("33 33 re"))
            assertTrue("Страница 3 диапазона должна получить оверлей", pageFormContent(doc, 2).contains("33 33 re"))
        } finally {
            doc.close()
        }
    }

    @Test
    fun overlayRangeStartsOverlayCycleFromFromPage() {
        val base = createPdf("ov2-base.pdf", PageSpec(100f, 100f), PageSpec(100f, 100f), PageSpec(100f, 100f))
        val overlay = createMarkerPdf("ov2-two.pdf", listOf(11f, 22f))
        val target = File(dir, "ov2-range.pdf")
        val result =
            call(
                "overlay",
                mapOf(
                    "base" to base.absolutePath,
                    "overlay" to overlay.absolutePath,
                    "target" to target.absolutePath,
                    "fromPage" to 1,
                    "toPage" to 2,
                ),
            )
        assertNull(result.errorMessage, result.errorCode)
        val doc = PDDocument.load(target, "")
        try {
            assertEquals(3, doc.numberOfPages)
            assertFalse(
                "Страница вне диапазона не должна получать оверлей",
                pageFormContent(doc, 0).contains("11 11 re"),
            )
            val second = pageFormContent(doc, 1)
            val third = pageFormContent(doc, 2)
            assertTrue("Первая страница диапазона получает overlay page 1: $second", second.contains("11 11 re"))
            assertTrue("Вторая страница диапазона получает overlay page 2: $third", third.contains("22 22 re"))
        } finally {
            doc.close()
        }
    }

    private fun addRawImage(
        doc: PDDocument,
        resources: PDResources,
        name: String,
        bytes: ByteArray,
        filter: COSName? = COSName.DCT_DECODE,
        imageMask: Boolean = false,
    ) {
        val stream = doc.document.createCOSStream()
        stream.setItem(COSName.TYPE, COSName.XOBJECT)
        stream.setItem(COSName.SUBTYPE, COSName.IMAGE)
        stream.setInt(COSName.WIDTH, 2)
        stream.setInt(COSName.HEIGHT, 2)
        stream.setInt(COSName.BITS_PER_COMPONENT, 8)
        if (imageMask) {
            stream.setBoolean(COSName.IMAGE_MASK, true)
        } else {
            stream.setItem(COSName.COLORSPACE, COSName.DEVICERGB)
        }
        if (filter != null) stream.setItem(COSName.FILTER, filter)
        stream.createRawOutputStream().use { it.write(bytes) }
        val xobjects =
            resources.cosObject.getDictionaryObject(COSName.XOBJECT) as? COSDictionary
                ?: COSDictionary().also { resources.cosObject.setItem(COSName.XOBJECT, it) }
        xobjects.setItem(COSName.getPDFName(name), stream)
    }

    private fun addFormWithImage(
        doc: PDDocument,
        pageResources: PDResources,
        formName: String,
        imageName: String,
        bytes: ByteArray,
    ) {
        val formCos = doc.document.createCOSStream()
        formCos.setItem(COSName.TYPE, COSName.XOBJECT)
        formCos.setItem(COSName.SUBTYPE, COSName.FORM)
        val form = PDFormXObject(formCos)
        form.setBBox(PDRectangle(0f, 0f, 10f, 10f))
        val innerResources = PDResources()
        addRawImage(doc, innerResources, imageName, bytes)
        form.setResources(innerResources)
        formCos.createRawOutputStream().use { it.write("q Q".toByteArray()) }
        pageResources.put(COSName.getPDFName(formName), form)
    }

    private fun addAttachment(
        doc: PDDocument,
        name: String,
        bytes: ByteArray,
    ): PDComplexFileSpecification {
        val spec = PDComplexFileSpecification()
        spec.setFile(name)
        spec.setFileUnicode(name)
        val embedded = PDEmbeddedFile(doc, ByteArrayInputStream(bytes))
        embedded.subtype = "application/octet-stream"
        spec.setEmbeddedFile(embedded)
        return spec
    }

    private fun createResourcesPdf(name: String): File {
        val file = File(dir, name)
        val doc = PDDocument()
        try {
            val page = PDPage(PDRectangle(0f, 0f, 100f, 100f))
            doc.addPage(page)
            val resources = PDResources()
            page.resources = resources
            val jpegA =
                byteArrayOf(
                    0xFF.toByte(),
                    0xD8.toByte(),
                    0xFF.toByte(),
                    0xE0.toByte(),
                    1,
                    2,
                    0xFF.toByte(),
                    0xD9.toByte(),
                )
            val jpegB =
                byteArrayOf(
                    0xFF.toByte(),
                    0xD8.toByte(),
                    0xFF.toByte(),
                    0xE0.toByte(),
                    3,
                    4,
                    0xFF.toByte(),
                    0xD9.toByte(),
                )
            // Один и тот же поток под двумя именами должен извлечься один раз.
            addRawImage(doc, resources, "ImA", jpegA)
            val xobjects = resources.cosObject.getDictionaryObject(COSName.XOBJECT) as COSDictionary
            val imageA = xobjects.getItem(COSName.getPDFName("ImA"))
            xobjects.setItem(COSName.getPDFName("ImADup"), imageA)
            addRawImage(doc, resources, "ImJpx", byteArrayOf(0, 1, 2), filter = COSName.JPX_DECODE)
            addRawImage(doc, resources, "ImMask", byteArrayOf(1), filter = COSName.DCT_DECODE, imageMask = true)
            addFormWithImage(doc, resources, "Fm1", "ImNested", jpegB)

            val catalog = doc.documentCatalog
            val names = PDDocumentNameDictionary(catalog)
            val root = PDEmbeddedFilesNameTreeNode()
            val child1 = PDEmbeddedFilesNameTreeNode()
            child1.setNames(
                mapOf("report 2026.bin" to addAttachment(doc, "report 2026.bin", byteArrayOf(1, 2, 3, 4, 5))),
            )
            val child2 = PDEmbeddedFilesNameTreeNode()
            child2.setNames(
                mapOf(
                    "вложение.txt" to addAttachment(doc, "вложение.txt", "текст вложения".toByteArray(Charsets.UTF_8)),
                ),
            )
            root.setKids(listOf(child1, child2))
            names.setEmbeddedFiles(root)
            catalog.setNames(names)
            doc.save(file)
        } finally {
            doc.close()
        }
        return file
    }

    @Test
    fun extractImagesWritesJpegSkipsMaskAndJpxAndDeduplicates() {
        val pdf = createResourcesPdf("resources.pdf")
        val outDir = File(dir, "images_out")
        val result =
            call(
                "extractImages",
                mapOf("path" to pdf.absolutePath, "outDir" to outDir.absolutePath),
            )
        assertNull(result.errorMessage, result.errorCode)
        val names = (result.successValue as List<*>).map { it as String }
        assertEquals(2, names.size)
        assertTrue(names.any { it == "image-0001.jpg" })
        assertTrue(names.any { it == "image-0002.jpg" })
        val bytes =
            names.map { fileName ->
                val output = File(outDir, fileName)
                assertTrue("Файл $fileName не создан", output.isFile)
                output.readBytes().map { it.toInt() and 0xFF }
            }
        val jpegA = listOf(0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 0xFF, 0xD9)
        val jpegB = listOf(0xFF, 0xD8, 0xFF, 0xE0, 3, 4, 0xFF, 0xD9)
        assertTrue("Ожидался JPEG из ресурсов страницы", bytes.contains(jpegA))
        assertTrue("Ожидался JPEG из вложенного Form XObject", bytes.contains(jpegB))
        assertFalse("JPX не должен извлекаться", bytes.any { it == listOf(0, 1, 2) })
    }

    @Test
    fun extractImagesOnlyJpxReturnsUnsupported() {
        val file = File(dir, "only-jpx.pdf")
        val doc = PDDocument()
        try {
            val resources = PDResources()
            addRawImage(doc, resources, "ImJpx", byteArrayOf(12, 34), filter = COSName.JPX_DECODE)
            val page = PDPage(PDRectangle(0f, 0f, 100f, 100f))
            page.resources = resources
            doc.addPage(page)
            doc.save(file)
        } finally {
            doc.close()
        }
        val result =
            call(
                "extractImages",
                mapOf("path" to file.absolutePath, "outDir" to File(dir, "jpx_out").absolutePath),
            )
        assertEquals("UNSUPPORTED", result.errorCode)
        assertTrue(result.errorMessage.orEmpty().contains("JPX"))
    }

    @Test
    fun attachmentsListAndExtractBytesAndValidateLimits() {
        val pdf = createResourcesPdf("attachments.pdf")
        val listed = call("listAttachments", mapOf("path" to pdf.absolutePath))
        assertNull(listed.errorMessage, listed.errorCode)
        val keys =
            (listed.successValue as List<*>).map { it as String }.toSet()
        assertEquals(setOf("report 2026.bin", "вложение.txt"), keys)

        val target = File(dir, "extracted/attachment.bin")
        val extracted =
            call(
                "extractAttachment",
                mapOf(
                    "path" to pdf.absolutePath,
                    "key" to "report 2026.bin",
                    "target" to target.absolutePath,
                ),
            )
        assertNull(extracted.errorMessage, extracted.errorCode)
        assertEquals(5, (extracted.successValue as Number).toInt())
        assertEquals(listOf<Byte>(1, 2, 3, 4, 5), target.readBytes().toList())

        val unicodeTarget = File(dir, "extracted/attachment2.txt")
        val unicodeResult =
            call(
                "extractAttachment",
                mapOf(
                    "path" to pdf.absolutePath,
                    "key" to "вложение.txt",
                    "target" to unicodeTarget.absolutePath,
                ),
            )
        assertNull(unicodeResult.errorMessage, unicodeResult.errorCode)
        assertEquals("текст вложения", unicodeTarget.readText(Charsets.UTF_8))

        val missing = File(dir, "extracted/missing.bin")
        val missingResult =
            call(
                "extractAttachment",
                mapOf(
                    "path" to pdf.absolutePath,
                    "key" to "no-such-key",
                    "target" to missing.absolutePath,
                ),
            )
        assertEquals("ENGINE_ERROR", missingResult.errorCode)
        assertFalse(missing.exists())

        val sameAsSource =
            call(
                "extractAttachment",
                mapOf(
                    "path" to pdf.absolutePath,
                    "key" to "report 2026.bin",
                    "target" to pdf.absolutePath,
                ),
            )
        assertEquals("BAD_ARGS", sameAsSource.errorCode)

        val emptyKey =
            call(
                "extractAttachment",
                mapOf(
                    "path" to pdf.absolutePath,
                    "key" to "   ",
                    "target" to File(dir, "extracted/empty.bin").absolutePath,
                ),
            )
        assertEquals("BAD_ARGS", emptyKey.errorCode)

        val limited = File(dir, "extracted/limited.bin")
        val limitResult =
            call(
                "extractAttachment",
                mapOf(
                    "path" to pdf.absolutePath,
                    "key" to "report 2026.bin",
                    "target" to limited.absolutePath,
                    "maxAttachmentBytes" to 2,
                ),
            )
        assertEquals("ENGINE_ERROR", limitResult.errorCode)
        assertFalse("Частично записанный файл должен удаляться", limited.exists())
    }

    @Test
    fun compressOncePreservesMetadataAndAttachments() {
        val xmpText =
            """
            <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>
            <x:xmpmeta xmlns:x="adobe:ns:meta/">
             <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
              <rdf:Description rdf:about="" xmlns:custom="https://example.org/ns/custom/">
               <custom:Marker>marker-keep</custom:Marker>
              </rdf:Description>
             </rdf:RDF>
            </x:xmpmeta>
            <?xpacket end="w"?>
            """.trimIndent()
        val source =
            createPdf("compress-meta-src.pdf", PageSpec(100f, 200f)) { doc ->
                val info = PDDocumentInformation()
                info.title = "Заголовок сжатия"
                info.author = "Автор сжатия"
                doc.documentInformation = info
                val metadata = PDMetadata(doc)
                metadata.importXMPMetadata(xmpText.toByteArray(Charsets.UTF_8))
                doc.documentCatalog.metadata = metadata
                val names = PDDocumentNameDictionary(doc.documentCatalog)
                val root = PDEmbeddedFilesNameTreeNode()
                root.setNames(
                    mapOf(
                        "doc.txt" to
                            addAttachment(doc, "doc.txt", "вложение".toByteArray(Charsets.UTF_8)),
                    ),
                )
                names.setEmbeddedFiles(root)
                doc.documentCatalog.setNames(names)
            }
        val target = File(dir, "compress-meta-out.pdf")
        val result =
            call(
                "compressOnce",
                mapOf(
                    "source" to source.absolutePath,
                    "target" to target.absolutePath,
                    "preset" to "office",
                ),
            )
        assertNull(result.errorMessage, result.errorCode)
        assertEquals(target.absolutePath, result.successValue)
        val doc = PDDocument.load(target, "")
        try {
            assertEquals("Заголовок сжатия", doc.documentInformation.title)
            assertEquals("Автор сжатия", doc.documentInformation.author)
            val metadata = doc.documentCatalog.metadata
            assertNotNull(metadata)
            val exported = metadata!!.exportXMPMetadata().use { it.readBytes().toString(Charsets.UTF_8) }
            assertTrue("XMP-метаданные должны сохраниться после сжатия", exported.contains("marker-keep"))
        } finally {
            doc.close()
        }
        val listed = call("listAttachments", mapOf("path" to target.absolutePath))
        assertNull(listed.errorMessage, listed.errorCode)
        assertEquals(listOf("doc.txt"), listed.successValue as List<*>)
    }

    @Test
    fun updateMetadataPreservesUnknownXmpProperties() {
        val sourceXmp =
            """
            <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>
            <x:xmpmeta xmlns:x="adobe:ns:meta/">
             <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
              <rdf:Description rdf:about=""
                xmlns:dc="http://purl.org/dc/elements/1.1/"
                xmlns:pdf="http://ns.adobe.com/pdf/1.3/"
                xmlns:xmp="http://ns.adobe.com/xap/1.0/"
                xmlns:pdfaid="http://www.aiim.org/pdfa/ns/id/"
                xmlns:custom="https://example.org/ns/custom/1.0/"
                xmp:CreatorTool="OldTool"
                custom:Flag="keep-attr">
               <dc:title><rdf:Alt><rdf:li xml:lang="x-default">Старый XMP заголовок</rdf:li></rdf:Alt></dc:title>
               <dc:creator><rdf:Seq><rdf:li>Старый XMP автор</rdf:li></rdf:Seq></dc:creator>
               <pdf:Producer>OldProducer</pdf:Producer>
               <pdfaid:part>2</pdfaid:part>
               <pdfaid:conformance>B</pdfaid:conformance>
               <custom:Marker>keep-element</custom:Marker>
               <xmp:CreateDate>D:20200101000000Z</xmp:CreateDate>
              </rdf:Description>
             </rdf:RDF>
            </x:xmpmeta>
            <?xpacket end="w"?>
            """.trimIndent()
        val source =
            createPdf("xmp-merge-src.pdf", PageSpec(100f, 200f)) { doc ->
                val info = PDDocumentInformation()
                info.title = "Старый заголовок"
                info.author = "Старый автор"
                info.producer = "OldProducer"
                doc.documentInformation = info
                val metadata = PDMetadata(doc)
                metadata.importXMPMetadata(sourceXmp.toByteArray(Charsets.UTF_8))
                doc.documentCatalog.metadata = metadata
            }
        val target = File(dir, "xmp-merge-out.pdf")
        val result =
            call(
                "updateMetadata",
                mapOf(
                    "source" to source.absolutePath,
                    "target" to target.absolutePath,
                    "fields" to
                        mapOf(
                            "title" to "Новый & <заголовок>",
                            "author" to "",
                            "creator" to "Новый инструмент",
                            "keywords" to "альфа, бета",
                        ),
                ),
            )
        assertNull(result.errorMessage, result.errorCode)
        val doc = PDDocument.load(target, "")
        try {
            assertEquals("Новый & <заголовок>", doc.documentInformation.title)
            assertNull(doc.documentInformation.author)
            assertEquals("Новый инструмент", doc.documentInformation.creator)
            val metadata = doc.documentCatalog.metadata
            assertNotNull(metadata)
            val xmp = metadata!!.exportXMPMetadata().use { it.readBytes().toString(Charsets.UTF_8) }
            assertTrue("XMP должен содержать экранированный заголовок: $xmp", xmp.contains("Новый &amp; &lt;заголовок&gt;"))
            assertTrue("XMP должен содержать ключевые слова: $xmp", xmp.contains("pdf:Keywords"))
            assertTrue(xmp.contains("альфа, бета"))
            assertTrue(xmp.contains("Новый инструмент"))
            assertFalse("Удалённый автор XMP не должен остаться", xmp.contains("Старый XMP автор"))
            assertFalse("Старый заголовок XMP должен быть заменён", xmp.contains("Старый XMP заголовок"))
            assertFalse("Старый CreatorTool-атрибут должен быть удалён", xmp.contains("OldTool"))
            assertTrue("pdfaid:part должен сохраниться", xmp.contains("pdfaid:part"))
            assertTrue(xmp.contains(">2<"))
            assertTrue("pdfaid:conformance должен сохраниться", xmp.contains("pdfaid:conformance"))
            assertTrue("Неизвестный элемент XMP должен сохраниться", xmp.contains("keep-element"))
            assertTrue("Неизвестный атрибут XMP должен сохраниться", xmp.contains("custom:Flag=\"keep-attr\""))
            assertTrue("Producer не запрашивался к изменению и должен остаться", xmp.contains("OldProducer"))
            assertTrue("CreateDate не запрашивался к изменению и должен остаться", xmp.contains("D:20200101000000Z"))
        } finally {
            doc.close()
        }
    }

    @Test
    fun fillFormSetsRadioByExportValueAndReportsUnknownValues() {
        val source = createRadioPdf("radio-src.pdf")
        val filled = File(dir, "radio-filled.pdf")
        val result =
            call(
                "fillForm",
                mapOf(
                    "source" to source.absolutePath,
                    "target" to filled.absolutePath,
                    "values" to mapOf("plan" to "Pro"),
                    "flatten" to false,
                ),
            )
        assertNull(result.errorMessage, result.errorCode)
        assertTrue(filled.isFile)
        val doc = PDDocument.load(filled, "")
        try {
            val form = doc.documentCatalog.acroForm
            assertNotNull(form)
            val field = form!!.getField("plan")
            assertTrue("Ожидался радиопереключатель, получен ${field?.javaClass?.simpleName}", field is PDRadioButton)
            val radio = field as PDRadioButton
            assertEquals("Pro", radio.valueAsString)
            assertEquals(listOf("Pro"), radio.selectedExportValues)
            assertEquals("Off", radio.widgets[0].appearanceState?.name)
            assertEquals("1", radio.widgets[1].appearanceState?.name)
        } finally {
            doc.close()
        }

        val caseInsensitive = File(dir, "radio-filled-ci.pdf")
        val ciResult =
            call(
                "fillForm",
                mapOf(
                    "source" to source.absolutePath,
                    "target" to caseInsensitive.absolutePath,
                    "values" to mapOf("plan" to "pro"),
                    "flatten" to false,
                ),
            )
        assertNull(ciResult.errorMessage, ciResult.errorCode)
        val ciDoc = PDDocument.load(caseInsensitive, "")
        try {
            val radio = ciDoc.documentCatalog.acroForm.getField("plan") as PDRadioButton
            assertEquals("Pro", radio.valueAsString)
        } finally {
            ciDoc.close()
        }

        val failed = File(dir, "radio-failed.pdf")
        val failResult =
            call(
                "fillForm",
                mapOf(
                    "source" to source.absolutePath,
                    "target" to failed.absolutePath,
                    "values" to mapOf("plan" to "Enterprise"),
                    "flatten" to false,
                ),
            )
        assertEquals("ENGINE_ERROR", failResult.errorCode)
        val message = failResult.errorMessage.orEmpty()
        assertTrue("В ошибке должно быть имя поля: $message", message.contains("plan"))
        assertTrue("В ошибке должно быть запрошенное значение: $message", message.contains("Enterprise"))
        assertTrue("В ошибке должны быть доступные значения: $message", message.contains("Basic"))
        assertTrue("В ошибке должны быть доступные значения: $message", message.contains("Pro"))
        assertFalse("Проваленная форма не должна сохраняться", failed.exists())
    }

    private fun type1FontDict(baseFont: String): COSDictionary =
        COSDictionary().apply {
            setItem(COSName.TYPE, COSName.FONT)
            setItem(COSName.SUBTYPE, COSName.TYPE1)
            setName(COSName.BASE_FONT, baseFont)
        }

    private fun createAppearanceStream(doc: PDDocument): COSStream {
        val stream = doc.document.createCOSStream()
        stream.setItem(COSName.TYPE, COSName.XOBJECT)
        stream.setItem(COSName.SUBTYPE, COSName.FORM)
        stream.createRawOutputStream().use { it.write("q Q".toByteArray()) }
        return stream
    }

    private fun createRadioPdf(name: String): File {
        val file = File(dir, name)
        val doc = PDDocument()
        try {
            val page = PDPage(PDRectangle(0f, 0f, 200f, 200f))
            doc.addPage(page)
            val form = PDAcroForm(doc)
            val resources = COSDictionary()
            val fonts = COSDictionary()
            fonts.setItem(COSName.HELV, type1FontDict("Helvetica"))
            fonts.setItem(COSName.ZA_DB, type1FontDict("ZapfDingbats"))
            resources.setItem(COSName.FONT, fonts)
            form.cosObject.setString(COSName.DA, "/Helv 0 Tf 0 g")
            form.cosObject.setItem(COSName.DR, resources)
            val radio = PDRadioButton(form)
            radio.partialName = "plan"
            radio.setExportValues(listOf("Basic", "Pro"))
            val widgets = mutableListOf<PDAnnotationWidget>()
            for (index in 0..1) {
                val widget = PDAnnotationWidget()
                widget.rectangle = PDRectangle(20f + index * 40f, 20f, 60f + index * 40f, 40f)
                widget.setPage(page)
                val states = COSDictionary()
                states.setItem(COSName.Off, createAppearanceStream(doc))
                states.setItem(COSName.getPDFName(index.toString()), createAppearanceStream(doc))
                val appearance = COSDictionary()
                appearance.setItem(COSName.N, states)
                widget.setAppearance(PDAppearanceDictionary(appearance))
                widget.setAppearanceState("Off")
                widgets.add(widget)
            }
            radio.setWidgets(widgets)
            form.setFields(listOf<PDField>(radio))
            doc.documentCatalog.setAcroForm(form)
            page.setAnnotations(ArrayList<PDAnnotation>(widgets))
            doc.save(file)
        } finally {
            doc.close()
        }
        return file
    }
}

private class FakeMessenger : BinaryMessenger {
    override fun send(
        channel: String,
        message: ByteBuffer?,
    ) = Unit

    override fun send(
        channel: String,
        message: ByteBuffer?,
        callback: BinaryMessenger.BinaryReply?,
    ) = Unit

    override fun setMessageHandler(
        channel: String,
        handler: BinaryMessenger.BinaryMessageHandler?,
    ) = Unit
}

private class CapturingResult : MethodChannel.Result {
    private val latch = CountDownLatch(1)
    var successValue: Any? = null
    var errorCode: String? = null
    var errorMessage: String? = null
    var notImplementedCalled: Boolean = false

    override fun success(result: Any?) {
        successValue = result
        latch.countDown()
    }

    override fun error(
        errorCode: String,
        errorMessage: String?,
        errorDetails: Any?,
    ) {
        this.errorCode = errorCode
        this.errorMessage = errorMessage
        latch.countDown()
    }

    override fun notImplemented() {
        notImplementedCalled = true
        latch.countDown()
    }

    fun await(): CapturingResult {
        assertTrue("Метод канала не ответил вовремя", latch.await(30, TimeUnit.SECONDS))
        return this
    }
}
