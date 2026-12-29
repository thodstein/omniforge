package com.thodstein.omniforge.pdf

import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.multipdf.Overlay
import com.tom_roush.pdfbox.multipdf.PDFMergerUtility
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
import com.tom_roush.pdfbox.pdmodel.encryption.AccessPermission
import com.tom_roush.pdfbox.pdmodel.encryption.InvalidPasswordException
import com.tom_roush.pdfbox.pdmodel.encryption.StandardProtectionPolicy
import com.tom_roush.pdfbox.pdmodel.graphics.color.PDOutputIntent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.File

/**
 * JVM-проверка поведения PDFBox-Android 2.0.27.0, на которое опирается
 * `PdfToolsController`: загрузка/сохранение, импорт страниц, склейка,
 * наложение, AES-256, метаданные и OutputIntent. Операции со шрифтами
 * (GlyphList/CMap из Android assets), Bitmap и PdfRenderer на JVM недоступны
 * и здесь не проверяются.
 */
class PdfBoxAndroidIntegrationTest {
    private fun tempDir(prefix: String): File {
        val dir = File(System.getProperty("java.io.tmpdir"), "$prefix-${System.nanoTime()}")
        dir.mkdirs()
        return dir
    }

    private fun createBlankPdf(
        file: File,
        vararg sizes: Pair<Float, Float>,
    ) {
        val doc = PDDocument()
        try {
            for ((width, height) in sizes) {
                doc.addPage(PDPage(PDRectangle(0f, 0f, width, height)))
            }
            doc.save(file)
        } finally {
            doc.close()
        }
    }

    @Test
    fun aes256EncryptionAndDecryptionWork() {
        val dir = tempDir("omniforge-pdf-enc")
        try {
            val plain = File(dir, "plain.pdf")
            val encrypted = File(dir, "encrypted.pdf")
            val decrypted = File(dir, "decrypted.pdf")
            createBlankPdf(plain, 300f to 400f)
            val permission = AccessPermission()
            permission.setCanPrint(false)
            permission.setCanPrintFaithful(false)
            permission.setCanExtractContent(false)
            permission.setCanModify(false)
            val policy = StandardProtectionPolicy("owner-secret", "user-secret", permission)
            policy.encryptionKeyLength = 256
            val toEncrypt = PDDocument.load(plain, "")
            try {
                toEncrypt.protect(policy)
                toEncrypt.save(encrypted)
            } finally {
                toEncrypt.close()
            }
            var wrongPassword = false
            try {
                PDDocument.load(encrypted, "").close()
            } catch (_: InvalidPasswordException) {
                wrongPassword = true
            }
            assertTrue("Загрузка без пароля должна требовать пароль", wrongPassword)
            val loaded = PDDocument.load(encrypted, "user-secret")
            try {
                assertTrue(loaded.isEncrypted)
                assertFalse(loaded.currentAccessPermission.canPrint())
                loaded.setAllSecurityToBeRemoved(true)
                loaded.save(decrypted)
            } finally {
                loaded.close()
            }
            val reloaded = PDDocument.load(decrypted, "")
            try {
                assertFalse(reloaded.isEncrypted)
                assertEquals(1, reloaded.numberOfPages)
            } finally {
                reloaded.close()
            }
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun pdfaStructuresSurviveSaveAndReload() {
        val dir = tempDir("omniforge-pdf-pdfa")
        try {
            val file = File(dir, "pdfa.pdf")
            val doc = PDDocument()
            try {
                doc.addPage(PDPage(PDRectangle(0f, 0f, 300f, 400f)))
                doc.setDocumentInformation(PDDocumentInformation())
                doc.document.trailer.removeItem(COSName.INFO)
                val xmp =
                    "<?xpacket begin=\"\uFEFF\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>" +
                        "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF " +
                        "xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">" +
                        "<rdf:Description rdf:about=\"\" xmlns:pdfaid=\"http://www.aiim.org/pdfa/ns/id/\">" +
                        "<pdfaid:part>2</pdfaid:part><pdfaid:conformance>B</pdfaid:conformance>" +
                        "</rdf:Description></rdf:RDF></x:xmpmeta><?xpacket end=\"w\"?>"
                val metadata = PDMetadata(doc)
                metadata.importXMPMetadata(xmp.toByteArray(Charsets.UTF_8))
                val catalog = doc.documentCatalog
                catalog.setMetadata(metadata)
                val icc = ByteArray(128) { (it + 1).toByte() }
                val intent = PDOutputIntent(doc, ByteArrayInputStream(icc))
                intent.info = "sRGB2014"
                intent.outputConditionIdentifier = "sRGB IEC61966-2.1"
                intent.registryName = "http://www.color.org"
                catalog.setOutputIntents(listOf(intent))
                doc.save(file)
            } finally {
                doc.close()
            }
            val reloaded = PDDocument.load(file, "")
            try {
                val catalog = reloaded.documentCatalog
                val metadata = catalog.metadata
                assertNotNull("XMP-метаданные должны сохраниться", metadata)
                val xmpText = metadata!!.exportXMPMetadata().use { String(it.readBytes(), Charsets.UTF_8) }
                assertTrue(xmpText.contains("pdfaid:part"))
                assertTrue(xmpText.contains("pdfaid:conformance"))
                val intents = catalog.outputIntents
                assertEquals(1, intents.size)
                val intentDictionary = intents[0].cosObject as COSDictionary
                assertEquals("GTS_PDFA1", intentDictionary.getNameAsString(COSName.S))
                assertEquals(3, intents[0].destOutputIntent.getInt(COSName.N))
                assertEquals("sRGB IEC61966-2.1", intents[0].outputConditionIdentifier)
            } finally {
                reloaded.close()
            }
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun importPageSupportsDuplicatesAndReordering() {
        val dir = tempDir("omniforge-pdf-import")
        try {
            val source = File(dir, "source.pdf")
            val target = File(dir, "target.pdf")
            createBlankPdf(source, 100f to 200f, 300f to 400f)
            val src = PDDocument.load(source, "")
            try {
                val out = PDDocument()
                try {
                    val first = out.importPage(src.getPage(1))
                    first.rotation = 90
                    val second = out.importPage(src.getPage(0))
                    second.rotation = 180
                    val third = out.importPage(src.getPage(1))
                    third.rotation = 270
                    out.save(target)
                } finally {
                    out.close()
                }
            } finally {
                src.close()
            }
            val reloaded = PDDocument.load(target, "")
            try {
                assertEquals(3, reloaded.numberOfPages)
                assertEquals(90, reloaded.getPage(0).rotation)
                assertEquals(180, reloaded.getPage(1).rotation)
                assertEquals(270, reloaded.getPage(2).rotation)
                assertEquals(300f, reloaded.getPage(0).mediaBox.width, 0.01f)
                assertEquals(100f, reloaded.getPage(1).mediaBox.width, 0.01f)
            } finally {
                reloaded.close()
            }
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun mergerAppendsDocuments() {
        val dir = tempDir("omniforge-pdf-merge")
        try {
            val first = File(dir, "first.pdf")
            val second = File(dir, "second.pdf")
            val merged = File(dir, "merged.pdf")
            createBlankPdf(first, 100f to 200f)
            createBlankPdf(second, 300f to 400f, 500f to 600f)
            val out = PDDocument()
            try {
                val merger = PDFMergerUtility()
                for (input in listOf(first, second)) {
                    val source = PDDocument.load(input, "")
                    try {
                        merger.appendDocument(out, source)
                    } finally {
                        source.close()
                    }
                }
                out.save(merged)
            } finally {
                out.close()
            }
            val reloaded = PDDocument.load(merged, "")
            try {
                assertEquals(3, reloaded.numberOfPages)
                assertEquals(100f, reloaded.getPage(0).mediaBox.width, 0.01f)
                assertEquals(300f, reloaded.getPage(1).mediaBox.width, 0.01f)
                assertEquals(500f, reloaded.getPage(2).mediaBox.width, 0.01f)
            } finally {
                reloaded.close()
            }
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun overlayAppliesOnlyToSelectedPages() {
        val dir = tempDir("omniforge-pdf-overlay")
        try {
            val baseFile = File(dir, "base.pdf")
            val overlayFile = File(dir, "overlay.pdf")
            val target = File(dir, "target.pdf")
            createBlankPdf(baseFile, 300f to 400f, 300f to 400f)
            createBlankPdf(overlayFile, 100f to 100f)
            val baseDoc = PDDocument.load(baseFile, "")
            try {
                val overlayDoc = PDDocument.load(overlayFile, "")
                try {
                    val overlay = ScaledOverlay()
                    try {
                        overlay.setInputPDF(baseDoc)
                        overlay.setOverlayPosition(Overlay.Position.FOREGROUND)
                        overlay.overlayDocuments(mapOf(1 to overlayDoc))
                    } finally {
                        overlay.close()
                    }
                    baseDoc.save(target)
                } finally {
                    overlayDoc.close()
                }
            } finally {
                baseDoc.close()
            }
            val reloaded = PDDocument.load(target, "")
            try {
                assertEquals(2, reloaded.numberOfPages)
                val firstXObjects =
                    reloaded
                        .getPage(0)
                        .resources.xObjectNames
                        .toList()
                val secondXObjects =
                    reloaded
                        .getPage(1)
                        .resources
                        ?.xObjectNames
                        ?.toList()
                        ?: emptyList()
                assertTrue("Первая страница должна получить XObject оверлея", firstXObjects.isNotEmpty())
                assertTrue("Вторая страница не должна получать оверлей", secondXObjects.isEmpty())
            } finally {
                reloaded.close()
            }
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun blankPageVectorDrawingSurvivesSave() {
        val dir = tempDir("omniforge-pdf-vector")
        try {
            val file = File(dir, "vector.pdf")
            val doc = PDDocument()
            try {
                val page = PDPage(PDRectangle(0f, 0f, 200f, 300f))
                doc.addPage(page)
                PDPageContentStream(doc, page).use { stream ->
                    stream.setNonStrokingColor(1f, 1f, 1f)
                    stream.addRect(0f, 0f, 200f, 300f)
                    stream.fill()
                    stream.setStrokingColor(0.6f, 0.7f, 0.9f)
                    stream.setLineWidth(0.5f)
                    stream.moveTo(0f, 100f)
                    stream.lineTo(200f, 100f)
                    stream.stroke()
                }
                doc.save(file)
            } finally {
                doc.close()
            }
            val reloaded = PDDocument.load(file, "")
            try {
                assertEquals(1, reloaded.numberOfPages)
                assertTrue(reloaded.getPage(0).hasContents())
            } finally {
                reloaded.close()
            }
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun reencryptingEncryptedDocumentWithNewPasswordWorks() {
        val dir = tempDir("omniforge-pdf-reenc")
        try {
            val plain = File(dir, "plain.pdf")
            val first = File(dir, "first.pdf")
            val second = File(dir, "second.pdf")
            createBlankPdf(plain, 200f to 300f)
            val firstPolicy =
                StandardProtectionPolicy("owner-old", "user-old", AccessPermission()).apply {
                    encryptionKeyLength = 256
                }
            val firstDoc = PDDocument.load(plain, "")
            try {
                firstDoc.protect(firstPolicy)
                firstDoc.save(first)
            } finally {
                firstDoc.close()
            }
            val secondPolicy =
                StandardProtectionPolicy("owner-new", "user-new", AccessPermission()).apply {
                    encryptionKeyLength = 256
                }
            val loaded = PDDocument.load(first, "user-old")
            try {
                assertTrue(loaded.isEncrypted)
                loaded.protect(secondPolicy)
                loaded.save(second)
            } finally {
                loaded.close()
            }
            val reloaded = PDDocument.load(second, "user-new")
            try {
                assertTrue(reloaded.isEncrypted)
                assertEquals(1, reloaded.numberOfPages)
            } finally {
                reloaded.close()
            }
            var oldPasswordRejected = false
            try {
                PDDocument.load(second, "user-old").close()
            } catch (_: InvalidPasswordException) {
                oldPasswordRejected = true
            }
            assertTrue("Старый пароль не должен подходить после перешифрования", oldPasswordRejected)
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun embeddedFilesAndRawImageStreamsSurviveRoundTrip() {
        val dir = tempDir("omniforge-pdf-extract")
        try {
            val file = File(dir, "resources.pdf")
            val jpeg = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xD9.toByte())
            val payload = "вложение".toByteArray(Charsets.UTF_8)
            val doc = PDDocument()
            try {
                val resources = PDResources()
                val imageStream = doc.document.createCOSStream()
                imageStream.setItem(COSName.TYPE, COSName.XOBJECT)
                imageStream.setItem(COSName.SUBTYPE, COSName.IMAGE)
                imageStream.setInt(COSName.WIDTH, 2)
                imageStream.setInt(COSName.HEIGHT, 2)
                imageStream.setInt(COSName.BITS_PER_COMPONENT, 8)
                imageStream.setItem(COSName.COLORSPACE, COSName.DEVICERGB)
                imageStream.setItem(COSName.FILTER, COSName.DCT_DECODE)
                imageStream.createRawOutputStream().use { it.write(jpeg) }
                val xobjects = COSDictionary()
                xobjects.setItem(COSName.getPDFName("Im1"), imageStream)
                resources.cosObject.setItem(COSName.XOBJECT, xobjects)
                val page = PDPage(PDRectangle(0f, 0f, 100f, 100f))
                page.resources = resources
                doc.addPage(page)

                val catalog = doc.documentCatalog
                val names = PDDocumentNameDictionary(catalog)
                val root = PDEmbeddedFilesNameTreeNode()
                val child = PDEmbeddedFilesNameTreeNode()
                val spec = PDComplexFileSpecification()
                spec.setFile("report.bin")
                spec.setFileUnicode("report.bin")
                val embedded = PDEmbeddedFile(doc, ByteArrayInputStream(payload))
                embedded.subtype = "application/octet-stream"
                spec.setEmbeddedFile(embedded)
                child.setNames(mapOf("report.bin" to spec))
                root.setKids(listOf(child))
                names.setEmbeddedFiles(root)
                catalog.setNames(names)
                doc.save(file)
            } finally {
                doc.close()
            }

            val reloaded = PDDocument.load(file, "")
            try {
                val page = reloaded.getPage(0)
                val image = page.resources.getXObject(COSName.getPDFName("Im1"))
                assertTrue(
                    "Ожидался PDImageXObject",
                    image is com.tom_roush.pdfbox.pdmodel.graphics.image.PDImageXObject,
                )
                val raw =
                    (image as com.tom_roush.pdfbox.pdmodel.graphics.image.PDImageXObject)
                        .cosObject
                        .createRawInputStream()
                        .use { it.readBytes() }
                assertTrue(jpeg.contentEquals(raw))

                val embeddedRoot = reloaded.documentCatalog.names?.embeddedFiles
                assertNotNull(embeddedRoot)
                val kids = embeddedRoot!!.kids
                assertEquals(1, kids.size)
                val stored = kids[0].names?.get("report.bin")
                assertNotNull(stored)
                val embedded = stored!!.embeddedFile
                assertNotNull(embedded)
                val bytes = embedded!!.createInputStream().use { it.readBytes() }
                assertTrue(payload.contentEquals(bytes))
            } finally {
                reloaded.close()
            }
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun metadataInfoAndXmpRoundTripSurviveSave() {
        val dir = tempDir("omniforge-pdf-metadata")
        try {
            val file = File(dir, "metadata.pdf")
            val doc = PDDocument()
            try {
                doc.addPage(PDPage(PDRectangle(0f, 0f, 100f, 100f)))
                val info = PDDocumentInformation()
                info.title = "Заголовок"
                info.author = "Автор"
                info.subject = "Тема"
                info.keywords = "альфа, бета"
                info.creator = "OmniForge"
                info.cosObject.setString(COSName.CREATION_DATE, "D:20261229120000Z")
                doc.documentInformation = info
                val metadata = PDMetadata(doc)
                metadata.importXMPMetadata(
                    (
                        "<x:xmpmeta><rdf:RDF><rdf:Description><dc:title>Заголовок</dc:title>" +
                            "</rdf:Description></rdf:RDF></x:xmpmeta>"
                    ).toByteArray(Charsets.UTF_8),
                )
                doc.documentCatalog.metadata = metadata
                doc.save(file)
            } finally {
                doc.close()
            }
            val reloaded = PDDocument.load(file, "")
            try {
                val info = reloaded.documentInformation
                assertEquals("Заголовок", info.title)
                assertEquals("Автор", info.author)
                assertEquals("Тема", info.subject)
                assertEquals("альфа, бета", info.keywords)
                assertEquals("OmniForge", info.creator)
                assertEquals("D:20261229120000Z", info.cosObject.getString(COSName.CREATION_DATE))
                val xmp = reloaded.documentCatalog.metadata
                assertNotNull(xmp)
                val xmpText = xmp!!.exportXMPMetadata().use { it.readBytes().toString(Charsets.UTF_8) }
                assertTrue(xmpText.contains("Заголовок"))
            } finally {
                reloaded.close()
            }

            val cleared = File(dir, "metadata-cleared.pdf")
            val clearDoc = PDDocument.load(file, "")
            try {
                clearDoc.documentInformation = PDDocumentInformation()
                clearDoc.document.trailer.removeItem(COSName.INFO)
                clearDoc.documentCatalog.metadata = null
                clearDoc.documentCatalog.cosObject.removeItem(COSName.METADATA)
                clearDoc.save(cleared)
            } finally {
                clearDoc.close()
            }
            val clearedDoc = PDDocument.load(cleared, "")
            try {
                assertNull(clearedDoc.documentInformation.title)
                assertNull(clearedDoc.documentCatalog.metadata)
            } finally {
                clearedDoc.close()
            }
        } finally {
            dir.deleteRecursively()
        }
    }
}
