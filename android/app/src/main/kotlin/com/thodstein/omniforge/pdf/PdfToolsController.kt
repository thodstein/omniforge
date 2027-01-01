package com.thodstein.omniforge.pdf

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PointF
import android.graphics.pdf.LoadParams
import android.graphics.pdf.PdfRenderer
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.util.Log
import com.tom_roush.harmony.awt.geom.AffineTransform
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.contentstream.PDFGraphicsStreamEngine
import com.tom_roush.pdfbox.cos.COSArray
import com.tom_roush.pdfbox.cos.COSBase
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSStream
import com.tom_roush.pdfbox.multipdf.Overlay
import com.tom_roush.pdfbox.multipdf.PDFMergerUtility
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDDocumentCatalog
import com.tom_roush.pdfbox.pdmodel.PDDocumentInformation
import com.tom_roush.pdfbox.pdmodel.PDEmbeddedFilesNameTreeNode
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.PDPageTree
import com.tom_roush.pdfbox.pdmodel.PDResources
import com.tom_roush.pdfbox.pdmodel.common.PDMetadata
import com.tom_roush.pdfbox.pdmodel.common.PDNameTreeNode
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.common.filespecification.PDComplexFileSpecification
import com.tom_roush.pdfbox.pdmodel.common.filespecification.PDEmbeddedFile
import com.tom_roush.pdfbox.pdmodel.encryption.InvalidPasswordException
import com.tom_roush.pdfbox.pdmodel.encryption.StandardProtectionPolicy
import com.tom_roush.pdfbox.pdmodel.font.PDFont
import com.tom_roush.pdfbox.pdmodel.font.PDType0Font
import com.tom_roush.pdfbox.pdmodel.font.PDType3Font
import com.tom_roush.pdfbox.pdmodel.graphics.PDXObject
import com.tom_roush.pdfbox.pdmodel.graphics.color.PDOutputIntent
import com.tom_roush.pdfbox.pdmodel.graphics.form.PDFormXObject
import com.tom_roush.pdfbox.pdmodel.graphics.image.CCITTFactory
import com.tom_roush.pdfbox.pdmodel.graphics.image.JPEGFactory
import com.tom_roush.pdfbox.pdmodel.graphics.image.PDImage
import com.tom_roush.pdfbox.pdmodel.graphics.image.PDImageXObject
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAnnotation
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAnnotationWidget
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAppearanceStream
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.outline.PDOutlineItem
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.outline.PDOutlineNode
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDAcroForm
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDCheckBox
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDChoice
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDComboBox
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDField
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDListBox
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDNonTerminalField
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDPushButton
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDRadioButton
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDSignatureField
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDTextField
import com.tom_roush.pdfbox.rendering.ImageType
import com.tom_roush.pdfbox.rendering.PDFRenderer
import com.tom_roush.pdfbox.text.PDFTextStripper
import com.tom_roush.pdfbox.text.TextPosition
import com.tom_roush.pdfbox.util.Version
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import javax.xml.parsers.DocumentBuilderFactory
import org.w3c.dom.Attr
import org.w3c.dom.Document
import org.w3c.dom.Element
import org.w3c.dom.Node
import org.w3c.dom.ProcessingInstruction
import org.xml.sax.InputSource
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.StringReader
import java.util.Base64
import java.util.Collections
import java.util.IdentityHashMap
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import com.tom_roush.pdfbox.util.Matrix as PdfMatrix

/**
 * Нативная реализация PDF-инструментов на Android (PDFBox-Android 2.0.27.0 +
 * android.graphics.pdf.PdfRenderer) для MethodChannel `com.thodstein.omniforge/pdf_tools`.
 *
 * Тяжёлые операции выполняются на пуле фоновых потоков; отмена — через флаг
 * по токену запроса (`cancel`). Исходные файлы только читаются, результат
 * пишется строго в `target`. Все ошибки возвращаются через `result.error`
 * с кодами `BAD_ARGS`, `CANCELLED`, `PASSWORD_REQUIRED`, `ENGINE_ERROR`,
 * `UNSUPPORTED`, `FONTS_NOT_EMBEDDED`.
 */
class PdfToolsController(
    messenger: io.flutter.plugin.common.BinaryMessenger,
    private val resultPoster: (() -> Unit) -> Unit = createMainThreadPoster(),
) : MethodChannel.MethodCallHandler {
    companion object {
        const val CHANNEL = "com.thodstein.omniforge/pdf_tools"

        private fun createMainThreadPoster(): (() -> Unit) -> Unit {
            val handler = Handler(Looper.getMainLooper())
            return { action -> handler.post(action) }
        }

        private const val TAG = "OmniForgePdf"
        private const val PDFBOX_FALLBACK_VERSION = "2.0.27.0"
        private const val LIBERATION_FONT_ASSET = "com/tom_roush/pdfbox/resources/ttf/LiberationSans-Regular.ttf"

        private const val AUTO_TRIM_DPI = 72
        private const val AUTO_TRIM_MAX_DIMENSION = 4000
        private const val REDACT_RENDER_DPI = 200
        private const val REDACT_JPEG_QUALITY = 0.92f

        private const val MAX_COMPRESS_IMAGE_PIXELS = 30_000_000L
        private const val MAX_COMPRESS_IMAGE_DIMENSION = 12_000
        private const val INK_ALPHA_PIXEL = 0xFF shl 24
        private const val OPAQUE_ALPHA_MASK = 0xFF shl 24

        private const val MAX_OUTLINE_DEPTH = 64

        private const val MAX_EXTRACT_IMAGES = 500
        private const val MAX_EXTRACT_IMAGE_PIXELS = 50_000_000L
        private const val MAX_EXTRACT_IMAGE_BYTES = 64L * 1024L * 1024L
        private const val MAX_EXTRACT_TOTAL_BYTES = 512L * 1024L * 1024L
        private const val MAX_ATTACHMENT_TREE_DEPTH = 32
        private const val DEFAULT_MAX_ATTACHMENT_BYTES = 128L * 1024L * 1024L
        private const val COPY_BUFFER_BYTES = 64 * 1024

        private const val GRID_STEP_PT = 18.0
        private const val RULED_STEP_PT = 24.0
        private const val RULED_MARGIN_X = 48.0
        private const val GRID_LINE_WIDTH = 0.4f
        private const val RULED_LINE_WIDTH = 0.5f
        private val GRID_COLOR = floatArrayOf(0.68f, 0.78f, 0.90f)
        private val RULED_COLOR = floatArrayOf(0.58f, 0.73f, 0.92f)
        private val RULED_MARGIN_COLOR = floatArrayOf(0.90f, 0.55f, 0.55f)

        private val BACKGROUND_STYLES = setOf("white", "grid", "ruled")

        private val SYSTEM_FONT_CANDIDATES =
            listOf(
                "/system/fonts/Roboto-Regular.ttf",
                "/system/fonts/NotoSans-Regular.ttf",
                "/system/fonts/DroidSans.ttf",
            )

        private val CHECKBOX_TRUE_VALUES =
            setOf("true", "1", "on", "yes", "да", "x", "/yes", "checked", "вкл")
        private val CHECKBOX_FALSE_VALUES =
            setOf("false", "0", "off", "no", "нет", "", "/off", "unchecked", "выкл")

        private val SUPPORTED_METHODS =
            setOf(
                "ping",
                "cancel",
                "info",
                "pageGeometries",
                "renderPage",
                "extractText",
                "extractStructured",
                "outlines",
                "merge",
                "extractPages",
                "applyPagePlan",
                "compressOnce",
                "encrypt",
                "decrypt",
                "redact",
                "overlay",
                "sanitizeMetadata",
                "linearize",
                "repair",
                "validate",
                "convertToPdfA",
                "formFields",
                "fillForm",
                "extractImages",
                "listAttachments",
                "extractAttachment",
                "readMetadata",
                "updateMetadata",
                "flattenPdf",
            )

        private val METADATA_FIELDS =
            setOf(
                "title",
                "author",
                "subject",
                "keywords",
                "creator",
                "producer",
                "creationDate",
                "modDate",
            )

        private val METADATA_COS_KEYS =
            mapOf(
                "title" to COSName.TITLE,
                "author" to COSName.AUTHOR,
                "subject" to COSName.SUBJECT,
                "keywords" to COSName.KEYWORDS,
                "creator" to COSName.CREATOR,
                "producer" to COSName.PRODUCER,
                "creationDate" to COSName.CREATION_DATE,
                "modDate" to COSName.MOD_DATE,
            )

        private const val XMP_RDF_NS = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
        private const val XMP_DC_NS = "http://purl.org/dc/elements/1.1/"
        private const val XMP_XMP_NS = "http://ns.adobe.com/xap/1.0/"
        private const val XMP_PDF_NS = "http://ns.adobe.com/pdf/1.3/"
        private const val XMP_X_NS = "adobe:ns:meta/"
        private const val XMP_XML_NS = "http://www.w3.org/XML/1998/namespace"

        private val METADATA_XMP_PROPERTIES =
            mapOf(
                "title" to XmpProperty("dc", XMP_DC_NS, "title", XmpValueKind.ALT),
                "author" to XmpProperty("dc", XMP_DC_NS, "creator", XmpValueKind.SEQ),
                "subject" to XmpProperty("dc", XMP_DC_NS, "description", XmpValueKind.ALT),
                "keywords" to XmpProperty("pdf", XMP_PDF_NS, "Keywords", XmpValueKind.TEXT),
                "creator" to XmpProperty("xmp", XMP_XMP_NS, "CreatorTool", XmpValueKind.TEXT),
                "producer" to XmpProperty("pdf", XMP_PDF_NS, "Producer", XmpValueKind.TEXT),
                "creationDate" to XmpProperty("xmp", XMP_XMP_NS, "CreateDate", XmpValueKind.TEXT),
                "modDate" to XmpProperty("xmp", XMP_XMP_NS, "ModifyDate", XmpValueKind.TEXT),
            )
    }

    private val channel = MethodChannel(messenger, CHANNEL)
    private val executor =
        Executors.newFixedThreadPool(max(2, min(4, Runtime.getRuntime().availableProcessors() - 1)))
    private val cancelFlags = ConcurrentHashMap<String, AtomicBoolean>()
    private var disposed = false

    init {
        channel.setMethodCallHandler(this)
    }

    fun dispose() {
        disposed = true
        channel.setMethodCallHandler(null)
        for (flag in cancelFlags.values) flag.set(true)
        cancelFlags.clear()
        executor.shutdownNow()
    }

    override fun onMethodCall(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        if (call.method !in SUPPORTED_METHODS) {
            result.error("UNSUPPORTED", "Метод ${call.method} не поддерживается PDF-движком", null)
            return
        }
        if (call.method == "ping") {
            result.success(pingPayload())
            return
        }
        val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any?>()
        val token = (args["token"] as? String)?.takeIf { it.isNotBlank() }
        if (call.method == "cancel") {
            if (token != null) cancelFlags[token]?.set(true)
            result.success(null)
            return
        }
        if (disposed) {
            result.error("ENGINE_ERROR", "PDF-сервис остановлен", null)
            return
        }
        val cancelFlag = if (token != null) AtomicBoolean(false) else null
        if (token != null && cancelFlag != null) cancelFlags[token] = cancelFlag
        val task =
            Runnable {
                try {
                    val value: Any? =
                        when (call.method) {
                            "info" -> info(args, cancelFlag)
                            "pageGeometries" -> pageGeometries(args, cancelFlag)
                            "renderPage" -> renderPage(args, cancelFlag)
                            "extractText" -> extractText(args, cancelFlag)
                            "extractStructured" -> extractStructured(args, cancelFlag)
                            "outlines" -> outlines(args, cancelFlag)
                            "merge" -> merge(args, cancelFlag)
                            "extractPages" -> extractPages(args, cancelFlag)
                            "applyPagePlan" -> applyPagePlan(args, cancelFlag)
                            "compressOnce" -> compressOnce(args, cancelFlag)
                            "encrypt" -> encrypt(args, cancelFlag)
                            "decrypt" -> decrypt(args, cancelFlag)
                            "redact" -> redact(args, cancelFlag)
                            "overlay" -> overlay(args, cancelFlag)
                            "sanitizeMetadata" -> sanitizeMetadata(args, cancelFlag)
                            "linearize" -> linearize(args, cancelFlag)
                            "repair" -> repair(args, cancelFlag)
                            "validate" -> validate(args, cancelFlag)
                            "convertToPdfA" -> convertToPdfA(args, cancelFlag)
                            "formFields" -> formFields(args, cancelFlag)
                            "fillForm" -> fillForm(args, cancelFlag)
                            "extractImages" -> extractImages(args, cancelFlag)
                            "listAttachments" -> listAttachments(args, cancelFlag)
                            "extractAttachment" -> extractAttachment(args, cancelFlag)
                            "readMetadata" -> readMetadata(args, cancelFlag)
                            "updateMetadata" -> updateMetadata(args, cancelFlag)
                            "flattenPdf" -> flattenPdf(args, cancelFlag)
                            else -> throw UnsupportedPdfFeatureException("Метод ${call.method} не поддерживается")
                        }
                    resultPoster { result.success(value) }
                } catch (error: CancelledByTokenException) {
                    resultPoster { result.error("CANCELLED", error.message ?: "Операция отменена", null) }
                } catch (error: InvalidPasswordException) {
                    resultPoster {
                        result.error("PASSWORD_REQUIRED", "Неверный или отсутствующий пароль PDF", null)
                    }
                } catch (error: PdfPasswordRequiredException) {
                    resultPoster {
                        result.error("PASSWORD_REQUIRED", error.message ?: "Требуется пароль PDF", null)
                    }
                } catch (error: FontsNotEmbeddedException) {
                    resultPoster {
                        result.error("FONTS_NOT_EMBEDDED", error.message ?: "Шрифты PDF не встроены", null)
                    }
                } catch (error: UnsupportedPdfFeatureException) {
                    resultPoster {
                        result.error("UNSUPPORTED", error.message ?: "Операция не поддерживается", null)
                    }
                } catch (error: IllegalArgumentException) {
                    resultPoster { result.error("BAD_ARGS", error.message ?: "Некорректные аргументы", null) }
                } catch (error: PdfEngineException) {
                    resultPoster { result.error("ENGINE_ERROR", error.message ?: "Ошибка PDF-движка", null) }
                } catch (error: IOException) {
                    resultPoster {
                        result.error("ENGINE_ERROR", error.message ?: "Ошибка ввода-вывода PDF", null)
                    }
                } catch (error: Exception) {
                    Log.w(TAG, "Непредвиденная ошибка PDF-движка (${call.method})", error)
                    resultPoster {
                        result.error("ENGINE_ERROR", error.message ?: error.javaClass.simpleName, null)
                    }
                } finally {
                    if (token != null) cancelFlags.remove(token)
                }
            }
        try {
            executor.execute(task)
        } catch (_: RejectedExecutionException) {
            if (token != null) cancelFlags.remove(token)
            result.error("ENGINE_ERROR", "PDF-сервис остановлен", null)
        }
    }

    // ------------------------------------------------------------ ping / info

    private fun pingPayload(): Map<String, Any?> {
        val version =
            try {
                Version.getVersion()
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось определить версию PDFBox: ${error.message}")
                null
            }?.takeIf { it.isNotBlank() } ?: PDFBOX_FALLBACK_VERSION
        return mapOf("version" to version, "engine" to "PDFBox-Android")
    }

    private fun info(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): Map<String, Any?> {
        val file = requirePdfFile(args.str("path"))
        val password = args.password()
        checkCancelFlag(cancel)
        val doc = loadDocument(file, password)
        try {
            checkCancelFlag(cancel)
            val metadata = readMetadataMap(doc)
            val version = readPdfHeaderVersion(file) ?: String.format(Locale.US, "%.1f", doc.version)
            return mapOf(
                "pageCount" to doc.numberOfPages,
                "encrypted" to doc.isEncrypted,
                "version" to version,
                "metadata" to metadata,
            )
        } finally {
            doc.close()
        }
    }

    private fun readMetadataMap(doc: PDDocument): Map<String, String> {
        val result = linkedMapOf<String, String>()
        val infoDict =
            doc.document.trailer.getDictionaryObject(COSName.INFO) as? COSDictionary ?: return result

        fun putIfNotEmpty(
            key: String,
            value: String?,
        ) {
            val trimmed = value?.trim()
            if (!trimmed.isNullOrEmpty()) result[key] = trimmed
        }
        putIfNotEmpty("title", infoDict.getString(COSName.TITLE))
        putIfNotEmpty("author", infoDict.getString(COSName.AUTHOR))
        putIfNotEmpty("subject", infoDict.getString(COSName.SUBJECT))
        putIfNotEmpty("keywords", infoDict.getString(COSName.KEYWORDS))
        putIfNotEmpty("creator", infoDict.getString(COSName.CREATOR))
        putIfNotEmpty("producer", infoDict.getString(COSName.PRODUCER))
        putIfNotEmpty("creationDate", infoDict.getString(COSName.CREATION_DATE))
        putIfNotEmpty("modDate", infoDict.getString(COSName.MOD_DATE))
        return result
    }

    private fun readPdfHeaderVersion(file: File): String? {
        val head = ByteArray(64)
        val read = FileInputStream(file).use { it.read(head) }
        if (read <= 0) return null
        val text = String(head, 0, read, Charsets.ISO_8859_1)
        return Regex("%PDF-(\\d+\\.\\d+)").find(text)?.groupValues?.get(1)
    }

    // ------------------------------------------------------------ page geometry

    private fun pageGeometries(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): List<Map<String, Any?>> {
        val file = requirePdfFile(args.str("path"))
        val password = args.password()
        checkCancelFlag(cancel)
        val doc = loadDocument(file, password)
        try {
            val result = ArrayList<Map<String, Any?>>(doc.numberOfPages)
            for (page in doc.pages) {
                checkCancelFlag(cancel)
                val geometry = pageGeometry(page)
                result.add(
                    mapOf(
                        "width" to geometry.displayWidth,
                        "height" to geometry.displayHeight,
                        "rotation" to geometry.rotation,
                        "mediaBox" to
                            listOf(
                                geometry.mediaBox.left,
                                geometry.mediaBox.bottom,
                                geometry.mediaBox.right,
                                geometry.mediaBox.top,
                            ),
                        "cropBox" to
                            geometry.cropBox?.let {
                                listOf(it.left, it.bottom, it.right, it.top)
                            },
                    ),
                )
            }
            return result
        } finally {
            doc.close()
        }
    }

    // ------------------------------------------------------------ render / text

    private fun renderPage(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val file = requirePdfFile(args.str("path"))
        val targetPath = args.str("target")
        val pageIndex = args.optInt("pageIndex") ?: throw IllegalArgumentException("Не передан параметр pageIndex")
        val dpi = args.optInt("dpi") ?: 96
        if (dpi < 12 || dpi > 600) {
            throw IllegalArgumentException("DPI рендера должен быть в диапазоне 12–600")
        }
        if (pageIndex < 0) throw IllegalArgumentException("Некорректный индекс страницы PDF")
        val password = args.password()
        val target = File(targetPath)
        ensureTargetNotSource(target, file)
        checkCancelFlag(cancel)
        val bitmap = renderPageBitmap(file, pageIndex, dpi, password, cancel, null)
        try {
            checkCancelFlag(cancel)
            writePng(bitmap, target)
            checkCancelFlag(cancel)
        } finally {
            if (!bitmap.isRecycled) bitmap.recycle()
        }
        return targetPath
    }

    private fun extractText(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val file = requirePdfFile(args.str("path"))
        val password = args.password()
        val pageIndex = args.optInt("pageIndex")
        checkCancelFlag(cancel)
        val doc = loadDocument(file, password)
        try {
            val count = doc.numberOfPages
            if (pageIndex != null && (pageIndex < 0 || pageIndex >= count)) {
                throw IllegalArgumentException("Страница ${pageIndex + 1} вне диапазона PDF ($count стр.)")
            }
            val stripper = CancellableTextStripper(cancel)
            stripper.sortByPosition = true
            if (pageIndex != null) {
                stripper.startPage = pageIndex + 1
                stripper.endPage = pageIndex + 1
            }
            checkCancelFlag(cancel)
            val text = stripper.getText(doc)
            checkCancelFlag(cancel)
            return text
        } finally {
            doc.close()
        }
    }

    private fun extractStructured(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val file = requirePdfFile(args.str("path"))
        val password = args.password()
        checkCancelFlag(cancel)
        val doc = loadDocument(file, password)
        try {
            val stripper = StructuredTextStripper(cancel)
            stripper.sortByPosition = true
            // currentPageNo у PDFTextStripper начинается с 0 и не инкрементируется
            // при прямом вызове processPage — startPage = 0 разрешает обработку.
            stripper.startPage = 0
            val pagesJson = mutableListOf<String>()
            val count = doc.numberOfPages
            for (index in 0 until count) {
                checkCancelFlag(cancel)
                val page = doc.getPage(index)
                val geometry = pageGeometry(page)
                stripper.preparePage(geometry)
                stripper.processPage(page)
                val lines = stripper.takeLines()
                val linesJson =
                    lines.map { line ->
                        PdfJson.obj(
                            listOf(
                                "text" to PdfJson.quote(line.text),
                                "x" to PdfJson.number(line.x),
                                "y" to PdfJson.number(line.y),
                                "width" to PdfJson.number(line.width),
                                "height" to PdfJson.number(line.height),
                                "fontSize" to PdfJson.numberOrNull(line.fontSize),
                            ),
                        )
                    }
                pagesJson.add(
                    PdfJson.obj(
                        listOf(
                            "width" to PdfJson.number(geometry.displayWidth),
                            "height" to PdfJson.number(geometry.displayHeight),
                            "lines" to PdfJson.array(linesJson),
                        ),
                    ),
                )
            }
            return PdfJson.obj(listOf("pages" to PdfJson.array(pagesJson)))
        } finally {
            doc.close()
        }
    }

    private fun outlines(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val file = requirePdfFile(args.str("path"))
        val password = args.password()
        checkCancelFlag(cancel)
        val doc = loadDocument(file, password)
        try {
            val outline = doc.documentCatalog.documentOutline ?: return "[]"
            val visited = Collections.newSetFromMap(IdentityHashMap<COSBase, Boolean>())
            val nodes = collectOutlineItems(doc, outline, visited, 0, cancel)
            return PdfJson.array(nodes)
        } finally {
            doc.close()
        }
    }

    private fun collectOutlineItems(
        doc: PDDocument,
        parent: PDOutlineNode,
        visited: MutableSet<COSBase>,
        depth: Int,
        cancel: AtomicBoolean?,
    ): List<String> {
        if (depth > MAX_OUTLINE_DEPTH) return emptyList()
        val result = mutableListOf<String>()
        for (item in parent.children()) {
            checkCancelFlag(cancel)
            val cos = item.cosObject
            if (!visited.add(cos)) continue
            val title = item.title?.trim().orEmpty()
            val pageIndex = resolveOutlinePageIndex(doc, item)
            val children = collectOutlineItems(doc, item, visited, depth + 1, cancel)
            if (title.isEmpty() && children.isEmpty()) continue
            result.add(
                PdfJson.obj(
                    listOf(
                        "title" to PdfJson.quote(title),
                        "pageIndex" to PdfJson.intOrNull(pageIndex),
                        "children" to PdfJson.array(children),
                    ),
                ),
            )
        }
        return result
    }

    private fun resolveOutlinePageIndex(
        doc: PDDocument,
        item: PDOutlineItem,
    ): Int? {
        val page =
            try {
                item.findDestinationPage(doc)
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось определить страницу закладки «${item.title}»: ${error.message}")
                null
            } ?: return null
        val index =
            try {
                doc.pages.indexOf(page)
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось вычислить индекс страницы закладки: ${error.message}")
                -1
            }
        return index.takeIf { it >= 0 }
    }

    // ------------------------------------------------------------ merge / split

    private fun merge(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val rawInputs =
            args["inputs"] as? List<*>
                ?: throw IllegalArgumentException("Не передан список PDF-файлов для объединения")
        val inputs = rawInputs.mapNotNull { (it as? String)?.takeIf { path -> path.isNotBlank() } }
        if (inputs.isEmpty()) throw IllegalArgumentException("Не переданы PDF-файлы для объединения")
        val targetPath = args.str("target")
        val target = File(targetPath)
        val inputFiles = inputs.map { requirePdfFile(it) }
        ensureTargetNotSource(target, *inputFiles.toTypedArray())
        checkCancelFlag(cancel)
        val out = PDDocument()
        try {
            val merger = PDFMergerUtility()
            for (input in inputFiles) {
                checkCancelFlag(cancel)
                val source = loadDocument(input, null)
                try {
                    merger.appendDocument(out, source)
                } finally {
                    source.close()
                }
            }
            checkCancelFlag(cancel)
            saveDocument(out, target)
        } finally {
            out.close()
        }
        return targetPath
    }

    private fun extractPages(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourceFile = requirePdfFile(args.str("source"))
        val targetPath = args.str("target")
        val target = File(targetPath)
        ensureTargetNotSource(target, sourceFile)
        val rawPages =
            args["pages"] as? List<*> ?: throw IllegalArgumentException("Не передан список страниц PDF")
        val pages =
            rawPages.map {
                (it as? Number)?.toInt()
                    ?: throw IllegalArgumentException("Некорректный индекс страницы PDF")
            }
        if (pages.isEmpty()) throw IllegalArgumentException("Не выбран ни один раздел/страница PDF")
        val password = args.password()
        checkCancelFlag(cancel)
        val source = loadDocument(sourceFile, password)
        try {
            val count = source.numberOfPages
            for (index in pages) {
                if (index < 0 || index >= count) {
                    throw IllegalArgumentException("Страница ${index + 1} вне диапазона PDF ($count стр.)")
                }
            }
            val out = PDDocument()
            try {
                for (index in pages) {
                    checkCancelFlag(cancel)
                    val sourcePage = source.getPage(index)
                    val imported = out.importPage(sourcePage)
                    ensureImportedResources(imported, sourcePage)
                }
                checkCancelFlag(cancel)
                saveDocument(out, target)
            } finally {
                out.close()
            }
        } finally {
            source.close()
        }
        return targetPath
    }

    // ------------------------------------------------------------ page plan

    private fun applyPagePlan(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourceFile = requirePdfFile(args.str("source"))
        val targetPath = args.str("target")
        val target = File(targetPath)
        ensureTargetNotSource(target, sourceFile)
        val rawPlan = args["plan"] as? List<*> ?: throw IllegalArgumentException("Не передан план страниц")
        if (rawPlan.isEmpty()) throw IllegalArgumentException("План страниц пуст")
        val password = args.password()
        checkCancelFlag(cancel)
        val source = loadDocument(sourceFile, password)
        try {
            val sourceCount = source.numberOfPages
            val geometries = ArrayList<PageGeometry>(sourceCount)
            for (index in 0 until sourceCount) geometries.add(pageGeometry(source.getPage(index)))
            val autoTrimCache = HashMap<Int, NormalizedRect>()
            val ops = ArrayList<PlanOp>(rawPlan.size)
            for (rawItem in rawPlan) {
                checkCancelFlag(cancel)
                val item =
                    rawItem as? Map<*, *>
                        ?: throw IllegalArgumentException("Некорректный элемент плана страниц")
                val rotation =
                    PdfGeometryMath.validateRotation((item["rotation"] as? Number)?.toInt() ?: 0)
                val sourcePageIndex = (item["sourcePage"] as? Number)?.toInt()
                if (sourcePageIndex == null) {
                    val blankSize = item["blankSize"] as? Map<*, *>
                    val width =
                        (blankSize?.get("width") as? Number)?.toDouble()
                            ?: PdfGeometryMath.DEFAULT_A4_WIDTH
                    val height =
                        (blankSize?.get("height") as? Number)?.toDouble()
                            ?: PdfGeometryMath.DEFAULT_A4_HEIGHT
                    if (width <= 0.0 || height <= 0.0 || !width.isFinite() || !height.isFinite()) {
                        throw IllegalArgumentException("Некорректный размер пустой страницы")
                    }
                    val background =
                        ((item["background"] as? String)?.trim()?.lowercase(Locale.ROOT) ?: "white")
                            .ifEmpty { "white" }
                    if (background !in BACKGROUND_STYLES) {
                        throw IllegalArgumentException("Неизвестный стиль подложки: $background")
                    }
                    ops.add(PlanOp.Blank(width, height, background, rotation))
                    continue
                }
                if (sourcePageIndex < 0 || sourcePageIndex >= sourceCount) {
                    throw IllegalArgumentException(
                        "Страница ${sourcePageIndex + 1} вне диапазона PDF ($sourceCount стр.)",
                    )
                }
                val geometry = geometries[sourcePageIndex]
                val finalRotation = (geometry.rotation + rotation) % 360
                val swapExtra = rotation == 90 || rotation == 270
                val finalWidth = if (swapExtra) geometry.displayHeight else geometry.displayWidth
                val finalHeight = if (swapExtra) geometry.displayWidth else geometry.displayHeight
                var cropDisplay = NormalizedRect(0.0, 0.0, 1.0, 1.0)
                if (item["autoTrim"] as? Boolean == true) {
                    val bbox =
                        autoTrimCache[sourcePageIndex]
                            ?: computeAutoTrim(sourceFile, sourcePageIndex, password, cancel, source)
                                .also { autoTrimCache[sourcePageIndex] = it }
                    cropDisplay =
                        PdfGeometryMath.intersectNormalized(
                            cropDisplay,
                            PdfGeometryMath.rotateNormalizedRect(bbox, rotation),
                        )
                }
                val cropMap = item["crop"] as? Map<*, *>
                if (cropMap != null) {
                    val left = (cropMap["left"] as? Number)?.toDouble() ?: 0.0
                    val top = (cropMap["top"] as? Number)?.toDouble() ?: 0.0
                    val right = (cropMap["right"] as? Number)?.toDouble() ?: 0.0
                    val bottom = (cropMap["bottom"] as? Number)?.toDouble() ?: 0.0
                    val marginsRect =
                        PdfGeometryMath.marginsToNormalized(
                            left,
                            top,
                            right,
                            bottom,
                            finalWidth,
                            finalHeight,
                        )
                    cropDisplay = PdfGeometryMath.intersectNormalized(cropDisplay, marginsRect)
                }
                val cropped =
                    cropDisplay.left > 1e-6 ||
                        cropDisplay.top > 1e-6 ||
                        cropDisplay.right < 1.0 - 1e-6 ||
                        cropDisplay.bottom < 1.0 - 1e-6
                val sourceBox = geometry.effectiveBox
                var cropPdf: PdfBox? = null
                if (cropped) {
                    cropPdf =
                        PdfGeometryMath.displayNormalizedRectToPdfBox(
                            cropDisplay,
                            sourceBox,
                            finalRotation,
                        )
                    if (cropPdf.width < 2.0 || cropPdf.height < 2.0) {
                        throw IllegalArgumentException("Обрезка оставляет слишком маленькую область страницы")
                    }
                }
                val effectiveBox =
                    if (cropPdf == null) {
                        sourceBox
                    } else {
                        PdfGeometryMath.intersectBoxes(sourceBox, cropPdf)
                    }
                val normalizeMap = item["normalize"] as? Map<*, *>
                var normalizeWidth: Double? = null
                var normalizeHeight: Double? = null
                if (normalizeMap != null) {
                    val width =
                        (normalizeMap["width"] as? Number)?.toDouble()
                            ?: throw IllegalArgumentException("Некорректный целевой формат нормализации")
                    val height =
                        (normalizeMap["height"] as? Number)?.toDouble()
                            ?: throw IllegalArgumentException("Некорректный целевой формат нормализации")
                    if (width <= 0.0 || height <= 0.0 || !width.isFinite() || !height.isFinite()) {
                        throw IllegalArgumentException("Некорректный целевой формат нормализации")
                    }
                    normalizeWidth = width
                    normalizeHeight = height
                }
                ops.add(
                    PlanOp.Source(
                        sourceIndex = sourcePageIndex,
                        finalRotation = finalRotation,
                        cropPdf = cropPdf,
                        normalizeWidth = normalizeWidth,
                        normalizeHeight = normalizeHeight,
                        effectiveBox = effectiveBox,
                    ),
                )
            }
            checkCancelFlag(cancel)
            val out = PDDocument()
            try {
                for (op in ops) {
                    checkCancelFlag(cancel)
                    when (op) {
                        is PlanOp.Blank -> addBlankPage(out, op)
                        is PlanOp.Source -> {
                            val sourcePage = source.getPage(op.sourceIndex)
                            val imported = out.importPage(sourcePage)
                            ensureImportedResources(imported, sourcePage)
                            applySourceOp(out, imported, op)
                        }
                    }
                }
                checkCancelFlag(cancel)
                saveDocument(out, target)
            } finally {
                out.close()
            }
        } finally {
            source.close()
        }
        return targetPath
    }

    private fun applySourceOp(
        out: PDDocument,
        page: PDPage,
        op: PlanOp.Source,
    ) {
        val normalizeWidth = op.normalizeWidth
        val normalizeHeight = op.normalizeHeight
        if (normalizeWidth != null && normalizeHeight != null) {
            val transform =
                PdfGeometryMath.wrapTransform(
                    op.effectiveBox,
                    op.finalRotation,
                    normalizeWidth,
                    normalizeHeight,
                )
            val box = op.effectiveBox
            PDPageContentStream(out, page, PDPageContentStream.AppendMode.PREPEND, true, false).use { stream ->
                stream.saveGraphicsState()
                stream.transform(
                    PdfMatrix(
                        transform.a.toFloat(),
                        transform.b.toFloat(),
                        transform.c.toFloat(),
                        transform.d.toFloat(),
                        transform.e.toFloat(),
                        transform.f.toFloat(),
                    ),
                )
                stream.addRect(
                    box.left.toFloat(),
                    box.bottom.toFloat(),
                    box.width.toFloat(),
                    box.height.toFloat(),
                )
                stream.clip()
            }
            PDPageContentStream(out, page, PDPageContentStream.AppendMode.APPEND, true, false).use { stream ->
                stream.restoreGraphicsState()
            }
            page.setMediaBox(PDRectangle(0f, 0f, normalizeWidth.toFloat(), normalizeHeight.toFloat()))
            page.setCropBox(null)
            page.cosObject.removeItem(COSName.ROTATE)
            page.cosObject.removeItem(COSName.BLEED_BOX)
            page.cosObject.removeItem(COSName.TRIM_BOX)
            page.cosObject.removeItem(COSName.ART_BOX)
        } else {
            page.rotation = op.finalRotation
            val crop = op.cropPdf
            if (crop != null) {
                page.setCropBox(
                    PDRectangle(
                        crop.left.toFloat(),
                        crop.bottom.toFloat(),
                        crop.width.toFloat(),
                        crop.height.toFloat(),
                    ),
                )
            }
        }
    }

    private fun addBlankPage(
        out: PDDocument,
        op: PlanOp.Blank,
    ) {
        val box = PdfBox(0.0, 0.0, op.width, op.height)
        val page = PDPage(PDRectangle(0f, 0f, op.width.toFloat(), op.height.toFloat()))
        out.addPage(page)
        val rotation = op.rotation
        if (rotation != 0) page.rotation = rotation
        val displayed = PdfGeometryMath.displaySize(box, rotation)
        PDPageContentStream(out, page).use { stream ->
            stream.setNonStrokingColor(1f, 1f, 1f)
            stream.addRect(0f, 0f, op.width.toFloat(), op.height.toFloat())
            stream.fill()
            when (op.background) {
                "grid" -> drawGridBackground(stream, box, displayed, rotation)
                "ruled" -> drawRuledBackground(stream, box, displayed, rotation)
            }
        }
    }

    private fun drawGridBackground(
        stream: PDPageContentStream,
        box: PdfBox,
        displayed: PageSize,
        rotation: Int,
    ) {
        stream.setStrokingColor(GRID_COLOR[0], GRID_COLOR[1], GRID_COLOR[2])
        stream.setLineWidth(GRID_LINE_WIDTH)
        var x = GRID_STEP_PT
        while (x < displayed.width - 0.01) {
            val segment = PdfGeometryMath.displayLineToPdf(x, 0.0, x, displayed.height, box, rotation)
            stream.moveTo(segment.x0.toFloat(), segment.y0.toFloat())
            stream.lineTo(segment.x1.toFloat(), segment.y1.toFloat())
            x += GRID_STEP_PT
        }
        var y = GRID_STEP_PT
        while (y < displayed.height - 0.01) {
            val segment = PdfGeometryMath.displayLineToPdf(0.0, y, displayed.width, y, box, rotation)
            stream.moveTo(segment.x0.toFloat(), segment.y0.toFloat())
            stream.lineTo(segment.x1.toFloat(), segment.y1.toFloat())
            y += GRID_STEP_PT
        }
        stream.stroke()
    }

    private fun drawRuledBackground(
        stream: PDPageContentStream,
        box: PdfBox,
        displayed: PageSize,
        rotation: Int,
    ) {
        stream.setLineWidth(RULED_LINE_WIDTH)
        stream.setStrokingColor(RULED_COLOR[0], RULED_COLOR[1], RULED_COLOR[2])
        var y = RULED_STEP_PT
        while (y < displayed.height - 0.01) {
            val segment = PdfGeometryMath.displayLineToPdf(0.0, y, displayed.width, y, box, rotation)
            stream.moveTo(segment.x0.toFloat(), segment.y0.toFloat())
            stream.lineTo(segment.x1.toFloat(), segment.y1.toFloat())
            y += RULED_STEP_PT
        }
        stream.stroke()
        if (displayed.width > RULED_MARGIN_X + 12.0) {
            stream.setStrokingColor(
                RULED_MARGIN_COLOR[0],
                RULED_MARGIN_COLOR[1],
                RULED_MARGIN_COLOR[2],
            )
            val margin =
                PdfGeometryMath.displayLineToPdf(
                    RULED_MARGIN_X,
                    0.0,
                    RULED_MARGIN_X,
                    displayed.height,
                    box,
                    rotation,
                )
            stream.moveTo(margin.x0.toFloat(), margin.y0.toFloat())
            stream.lineTo(margin.x1.toFloat(), margin.y1.toFloat())
            stream.stroke()
        }
    }

    private fun computeAutoTrim(
        file: File,
        pageIndex: Int,
        password: String?,
        cancel: AtomicBoolean?,
        loadedDoc: PDDocument?,
    ): NormalizedRect {
        val bitmap =
            renderPageBitmap(
                file,
                pageIndex,
                AUTO_TRIM_DPI,
                password,
                cancel,
                loadedDoc,
                AUTO_TRIM_MAX_DIMENSION,
            )
        try {
            val width = bitmap.width
            val height = bitmap.height
            if (width < 4 || height < 4) return NormalizedRect(0.0, 0.0, 1.0, 1.0)
            val pixels = IntArray(width * height)
            bitmap.getPixels(pixels, 0, width, 0, 0, width, height)
            return PdfGeometryMath.autoTrimBoundingBox(pixels, width, height)
        } finally {
            if (!bitmap.isRecycled) bitmap.recycle()
        }
    }

    // ------------------------------------------------------------ compression

    private fun compressOnce(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourceFile = requirePdfFile(args.str("source"))
        val targetPath = args.str("target")
        val target = File(targetPath)
        ensureTargetNotSource(target, sourceFile)
        val password = args.password()
        val preset = (args.optStr("preset") ?: "office").lowercase(Locale.ROOT)
        val presetQuality =
            when (preset) {
                "screen" -> 55
                "office" -> 75
                "print" -> 88
                else -> throw IllegalArgumentException("Неизвестный пресет сжатия: $preset")
            }
        val presetDpi =
            when (preset) {
                "screen" -> 72
                "office" -> 150
                "print" -> 300
                else -> 150
            }
        val quality = (args.optInt("quality") ?: presetQuality).coerceIn(20, 95)
        val dpi = (args.optInt("dpi") ?: presetDpi).coerceIn(24, 600)
        val bitonalOptimize = args.optBool("bitonalOptimize", false)
        checkCancelFlag(cancel)
        val doc = loadDocument(sourceFile, password)
        try {
            doc.setAllSecurityToBeRemoved(true)
            val processed = Collections.newSetFromMap(IdentityHashMap<COSStream, Boolean>())
            val pageCount = doc.numberOfPages
            for (pageIndex in 0 until pageCount) {
                checkCancelFlag(cancel)
                val page = doc.getPage(pageIndex)
                val geometry = pageGeometry(page)
                val usage = scanImageUsage(page)
                val images = mutableListOf<PDImageXObject>()
                collectImageXObjects(
                    page.resources,
                    images,
                    Collections.newSetFromMap(IdentityHashMap<COSBase, Boolean>()),
                )
                for (image in images) {
                    checkCancelFlag(cancel)
                    val stream = image.cosObject
                    if (!processed.add(stream)) continue
                    val drawn = usage[stream]
                    val drawnWidth = drawn?.get(0)?.takeIf { it > 0.0 } ?: geometry.displayWidth
                    val drawnHeight = drawn?.get(1)?.takeIf { it > 0.0 } ?: geometry.displayHeight
                    try {
                        recompressImage(
                            doc,
                            image,
                            drawnWidth,
                            drawnHeight,
                            quality,
                            dpi,
                            bitonalOptimize,
                            cancel,
                        )
                    } catch (error: CancelledByTokenException) {
                        throw error
                    } catch (error: Exception) {
                        Log.w(TAG, "Изображение пропущено при сжатии: ${error.message}")
                    }
                }
            }
            checkCancelFlag(cancel)
            saveDocument(doc, target)
        } finally {
            doc.close()
        }
        return targetPath
    }

    private fun collectImageXObjects(
        resources: PDResources?,
        out: MutableList<PDImageXObject>,
        visitedResources: MutableSet<COSBase>,
    ) {
        if (resources == null) return
        if (!visitedResources.add(resources.cosObject)) return
        for (name in resources.xObjectNames) {
            val xObject: PDXObject? =
                try {
                    resources.getXObject(name)
                } catch (error: Exception) {
                    Log.w(TAG, "Не удалось прочитать XObject «${name.name}»: ${error.message}")
                    null
                }
            if (xObject == null) continue
            when (xObject) {
                is PDImageXObject -> out.add(xObject)
                is PDFormXObject -> collectImageXObjects(xObject.resources, out, visitedResources)
            }
        }
    }

    private fun scanImageUsage(page: PDPage): IdentityHashMap<COSStream, DoubleArray> =
        try {
            val scanner = ImageUsageScanner(page)
            scanner.processPage(page)
            scanner.drawnSizes
        } catch (error: Exception) {
            Log.w(TAG, "Не удалось проанализировать размещение изображений: ${error.message}")
            IdentityHashMap()
        }

    private fun recompressImage(
        doc: PDDocument,
        image: PDImageXObject,
        drawnWidthPt: Double,
        drawnHeightPt: Double,
        quality: Int,
        dpi: Int,
        bitonalOptimize: Boolean,
        cancel: AtomicBoolean?,
    ) {
        val cos = image.cosObject
        val width = image.width
        val height = image.height
        if (width <= 0 || height <= 0) return
        if (cos.getBoolean(COSName.IMAGE_MASK, false)) return
        if (cos.containsKey(COSName.SMASK) || cos.containsKey(COSName.MASK)) return
        if (width.toLong() * height.toLong() > MAX_COMPRESS_IMAGE_PIXELS) return
        if (max(width, height) > MAX_COMPRESS_IMAGE_DIMENSION) return
        val filters =
            try {
                image.stream.filters
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось прочитать фильтры изображения: ${error.message}")
                null
            }
        val alreadyBitonalCoded =
            filters?.any { it == COSName.CCITTFAX_DECODE || it == COSName.JBIG2_DECODE } == true
        val effectiveDpi = PdfImageMath.effectiveDpi(width, height, drawnWidthPt, drawnHeightPt)
        val targetSize = PdfImageMath.scaledImageSize(width, height, effectiveDpi, dpi)
        val targetWidth = targetSize.first
        val targetHeight = targetSize.second
        checkCancelFlag(cancel)
        val decoded =
            try {
                image.image
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось декодировать изображение $width×$height: ${error.message}")
                null
            } ?: return
        var working: Bitmap = decoded
        var workingOwned = false
        try {
            if (targetWidth != decoded.width || targetHeight != decoded.height) {
                val scaled = Bitmap.createScaledBitmap(decoded, targetWidth, targetHeight, true)
                if (scaled !== decoded) {
                    working = scaled
                    workingOwned = true
                }
            }
            // Изображения с SMask/Mask пропущены выше, поэтому альфа-канал не нужен:
            // без этого JPEGFactory создал бы лишний /SMask на каждый кадр.
            working.setHasAlpha(false)
            val sameDimensions = working.width == width && working.height == height
            if (bitonalOptimize && !alreadyBitonalCoded && isGrayOrBilevel(image)) {
                val converted = tryEncodeBitonal(doc, image, working, sameDimensions, cancel)
                if (converted) return
            }
            checkCancelFlag(cancel)
            val newImage =
                try {
                    JPEGFactory.createFromImage(doc, working, quality / 100f, dpi)
                } catch (error: Exception) {
                    Log.w(TAG, "Не удалось перекодировать изображение в JPEG: ${error.message}")
                    null
                } ?: return
            val newCos = newImage.cosObject
            val raw = newCos.createRawInputStream().use { it.readBytes() }
            if (raw.isEmpty()) return
            val oldLength = cos.length
            if (sameDimensions && oldLength > 0 && raw.size.toLong() >= oldLength) return
            replaceImageStream(cos, newCos, raw)
        } finally {
            if (workingOwned && !working.isRecycled) working.recycle()
            if (!decoded.isRecycled) decoded.recycle()
        }
    }

    private fun isGrayOrBilevel(image: PDImageXObject): Boolean {
        if (image.bitsPerComponent == 1) return true
        val colorSpace =
            try {
                image.colorSpace
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось определить цветовое пространство изображения: ${error.message}")
                null
            } ?: return false
        val name = colorSpace.name ?: ""
        if (name.equals("DeviceGray", ignoreCase = true) || name.equals("CalGray", ignoreCase = true)) {
            return true
        }
        return colorSpace.numberOfComponents == 1
    }

    private fun tryEncodeBitonal(
        doc: PDDocument,
        image: PDImageXObject,
        bitmap: Bitmap,
        sameDimensions: Boolean,
        cancel: AtomicBoolean?,
    ): Boolean {
        val width = bitmap.width
        val height = bitmap.height
        if (width <= 0 || height <= 0) return false
        if (width.toLong() * height.toLong() > MAX_COMPRESS_IMAGE_PIXELS) return false
        val histogram = IntArray(256)
        val row = IntArray(width)
        for (y in 0 until height) {
            checkCancelFlag(cancel)
            bitmap.getPixels(row, 0, width, 0, y, width, 1)
            for (x in 0 until width) histogram[PdfImageMath.luma(row[x])]++
        }
        val threshold = PdfImageMath.otsuThreshold(histogram).coerceIn(1, 254)
        val alpha = Bitmap.createBitmap(width, height, Bitmap.Config.ALPHA_8)
        try {
            val alphaRow = IntArray(width)
            for (y in 0 until height) {
                checkCancelFlag(cancel)
                bitmap.getPixels(row, 0, width, 0, y, width, 1)
                for (x in 0 until width) {
                    val ink = PdfImageMath.luma(row[x]) <= threshold
                    alphaRow[x] = if (ink) INK_ALPHA_PIXEL else 0
                }
                alpha.setPixels(alphaRow, 0, width, 0, y, width, 1)
            }
            checkCancelFlag(cancel)
            val ccitt = CCITTFactory.createFromImage(doc, alpha)
            val newCos = ccitt.cosObject
            val raw = newCos.createRawInputStream().use { it.readBytes() }
            if (raw.isEmpty()) return false
            val oldLength = image.cosObject.length
            if (sameDimensions && oldLength > 0 && raw.size.toLong() >= oldLength) return false
            replaceImageStream(image.cosObject, newCos, raw)
            return true
        } catch (error: CancelledByTokenException) {
            throw error
        } catch (error: Exception) {
            Log.w(TAG, "Не удалось перекодировать изображение в CCITT G4: ${error.message}")
            return false
        } finally {
            if (!alpha.isRecycled) alpha.recycle()
        }
    }

    private fun replaceImageStream(
        target: COSStream,
        source: COSStream,
        raw: ByteArray,
    ) {
        // Сначала открываем поток (проверка isWriting/closed), затем подменяем словарь,
        // чтобы при ошибке открытия исходный XObject остался нетронутым.
        val output = target.createRawOutputStream()
        try {
            for (key in target.keySet().toList()) {
                target.removeItem(key)
            }
            for (entry in source.entrySet()) {
                if (entry.key == COSName.LENGTH) continue
                target.setItem(entry.key, entry.value)
            }
            output.write(raw)
        } finally {
            output.close()
        }
        target.setInt(COSName.LENGTH, raw.size)
    }

    // ------------------------------------------------------------ encryption

    private fun encrypt(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourceFile = requirePdfFile(args.str("source"))
        val targetPath = args.str("target")
        val target = File(targetPath)
        ensureTargetNotSource(target, sourceFile)
        val password = args.password()
        val userPassword = (args["userPassword"] as? String) ?: ""
        val ownerPassword =
            (args["ownerPassword"] as? String)?.takeIf { it.isNotBlank() }
                ?: UUID.randomUUID().toString().replace("-", "")
        val permissions = args["permissions"] as? Map<*, *>
        val accessPermission = PdfEncryptionMapping.buildAccessPermission(permissions)
        checkCancelFlag(cancel)
        val doc = loadDocument(sourceFile, password)
        try {
            val policy = StandardProtectionPolicy(ownerPassword, userPassword, accessPermission)
            policy.encryptionKeyLength = 256
            doc.protect(policy)
            checkCancelFlag(cancel)
            saveDocument(doc, target)
        } finally {
            doc.close()
        }
        return targetPath
    }

    private fun decrypt(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourceFile = requirePdfFile(args.str("source"))
        val targetPath = args.str("target")
        val target = File(targetPath)
        ensureTargetNotSource(target, sourceFile)
        val password = args.password()
        checkCancelFlag(cancel)
        val doc = loadDocument(sourceFile, password)
        try {
            doc.setAllSecurityToBeRemoved(true)
            checkCancelFlag(cancel)
            saveDocument(doc, target)
        } finally {
            doc.close()
        }
        return targetPath
    }

    // ------------------------------------------------------------ redaction

    private fun redact(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourceFile = requirePdfFile(args.str("source"))
        val targetPath = args.str("target")
        val target = File(targetPath)
        ensureTargetNotSource(target, sourceFile)
        val password = args.password()
        val rawRegions = args["regions"] as? List<*> ?: emptyList<Any?>()
        checkCancelFlag(cancel)
        val source = loadDocument(sourceFile, password)
        try {
            val pageCount = source.numberOfPages
            val byPage = LinkedHashMap<Int, MutableList<RedactionRegion>>()
            for (raw in rawRegions) {
                val map =
                    raw as? Map<*, *>
                        ?: throw IllegalArgumentException("Некорректная область редакции")
                val pageIndex =
                    (map["pageIndex"] as? Number)?.toInt()
                        ?: throw IllegalArgumentException("Не указан pageIndex области редакции")
                if (pageIndex < 0 || pageIndex >= pageCount) {
                    throw IllegalArgumentException("Страница редакции вне диапазона PDF: ${pageIndex + 1}")
                }
                val left = PdfGeometryMath.clamp01((map["left"] as? Number)?.toDouble() ?: 0.0)
                val top = PdfGeometryMath.clamp01((map["top"] as? Number)?.toDouble() ?: 0.0)
                val right = PdfGeometryMath.clamp01((map["right"] as? Number)?.toDouble() ?: 0.0)
                val bottom = PdfGeometryMath.clamp01((map["bottom"] as? Number)?.toDouble() ?: 0.0)
                val fillArgb =
                    ((map["fillArgb"] as? Number)?.toInt() ?: Color.BLACK) or OPAQUE_ALPHA_MASK
                val l = min(left, right)
                val r = max(left, right)
                val t = min(top, bottom)
                val b = max(top, bottom)
                if (r - l < 0.0005 || b - t < 0.0005) continue
                byPage
                    .getOrPut(pageIndex) { mutableListOf() }
                    .add(RedactionRegion(pageIndex, l, t, r, b, fillArgb))
            }
            if (byPage.isEmpty()) {
                source.setAllSecurityToBeRemoved(true)
                clearMetadata(source, removeAttachments = true, removeJavaScript = true)
                checkCancelFlag(cancel)
                saveDocument(source, target)
                return targetPath
            }
            // Правка конфиденциальных областей намеренно выполняется растровой
            // перерисовкой страниц с плашками (200 DPI, JPEG): это физически удаляет
            // скрытый текст и объекты под плашками. Страницы без областей переносятся
            // как есть; метаданные и вложения очищаются, чтобы не перенести секреты.
            val out = PDDocument()
            try {
                for (pageIndex in 0 until pageCount) {
                    checkCancelFlag(cancel)
                    val regions = byPage[pageIndex]
                    if (regions.isNullOrEmpty()) {
                        val sourcePage = source.getPage(pageIndex)
                        val imported = out.importPage(sourcePage)
                        ensureImportedResources(imported, sourcePage)
                        continue
                    }
                    val geometry = pageGeometry(source.getPage(pageIndex))
                    val bitmap =
                        renderPageBitmap(
                            sourceFile,
                            pageIndex,
                            REDACT_RENDER_DPI,
                            password,
                            cancel,
                            source,
                        )
                    try {
                        val canvas = Canvas(bitmap)
                        val paint =
                            Paint().apply {
                                color = Color.BLACK
                                style = Paint.Style.FILL
                            }
                        val width = bitmap.width.toFloat()
                        val height = bitmap.height.toFloat()
                        for (region in regions) {
                            val left = (region.left * width).toFloat().coerceIn(0f, width)
                            val top = (region.top * height).toFloat().coerceIn(0f, height)
                            val right = (region.right * width).toFloat().coerceIn(0f, width)
                            val bottom = (region.bottom * height).toFloat().coerceIn(0f, height)
                            if (right > left && bottom > top) {
                                paint.color = region.fillArgb
                                canvas.drawRect(left, top, right, bottom, paint)
                            }
                        }
                        checkCancelFlag(cancel)
                        val pageWidth = geometry.displayWidth.toFloat().coerceAtLeast(1f)
                        val pageHeight = geometry.displayHeight.toFloat().coerceAtLeast(1f)
                        val newPage = PDPage(PDRectangle(0f, 0f, pageWidth, pageHeight))
                        out.addPage(newPage)
                        bitmap.setHasAlpha(false)
                        val image =
                            JPEGFactory.createFromImage(out, bitmap, REDACT_JPEG_QUALITY, REDACT_RENDER_DPI)
                        PDPageContentStream(out, newPage).use { stream ->
                            stream.drawImage(image, 0f, 0f, pageWidth, pageHeight)
                        }
                    } finally {
                        if (!bitmap.isRecycled) bitmap.recycle()
                    }
                }
                checkCancelFlag(cancel)
                clearMetadata(out, removeAttachments = true, removeJavaScript = true)
                saveDocument(out, target)
            } finally {
                out.close()
            }
        } finally {
            source.close()
        }
        return targetPath
    }

    // ------------------------------------------------------------ overlay

    private fun overlay(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val baseFile = requirePdfFile(args.str("base"), "Основной PDF")
        val overlayFile = requirePdfFile(args.str("overlay"), "PDF-оверлей")
        val targetPath = args.str("target")
        val target = File(targetPath)
        ensureTargetNotSource(target, baseFile, overlayFile)
        val underlay = args.optBool("underlay", false)
        val fromPageArg = args.optInt("fromPage")
        val toPageArg = args.optInt("toPage")
        if (fromPageArg != null && fromPageArg < 0) {
            throw IllegalArgumentException("Начальная страница диапазона не может быть отрицательной")
        }
        if (toPageArg != null && toPageArg < 0) {
            throw IllegalArgumentException("Конечная страница диапазона не может быть отрицательной")
        }
        val password = args.password()
        checkCancelFlag(cancel)
        val baseDoc = loadDocument(baseFile, password)
        try {
            val overlayDoc = loadDocument(overlayFile, null)
            try {
                val baseCount = baseDoc.numberOfPages
                if (baseCount <= 0) throw IllegalArgumentException("Основной PDF не содержит страниц")
                if (overlayDoc.numberOfPages <= 0) {
                    throw IllegalArgumentException("PDF-оверлей не содержит страниц")
                }
                val from = fromPageArg ?: 0
                if (from >= baseCount) {
                    throw IllegalArgumentException("Начальная страница диапазона вне PDF ($baseCount стр.)")
                }
                val to = min(toPageArg ?: (baseCount - 1), baseCount - 1)
                if (from > to) throw IllegalArgumentException("Диапазон страниц для наложения пуст")
                val overlayCount = overlayDoc.numberOfPages
                val specific = HashMap<Int, PDDocument>()
                val overlayPageDocs = HashMap<Int, PDDocument>()
                try {
                    for (index in from..to) {
                        checkCancelFlag(cancel)
                        // Страницы оверлея накладываются последовательно и циклично:
                        // destination from → overlay 0, from+1 → overlay 1, ... по кругу.
                        val overlayPageIndex = (index - from) % overlayCount
                        val pageDoc =
                            overlayPageDocs.getOrPut(overlayPageIndex) {
                                createOverlayPageDocument(overlayDoc, overlayPageIndex)
                            }
                        specific[index + 1] = pageDoc
                    }
                    val overlay = ScaledOverlay()
                    try {
                        overlay.setInputPDF(baseDoc)
                        overlay.setOverlayPosition(
                            if (underlay) Overlay.Position.BACKGROUND else Overlay.Position.FOREGROUND,
                        )
                        overlay.overlayDocuments(specific)
                    } finally {
                        overlay.close()
                    }
                } finally {
                    for (pageDoc in overlayPageDocs.values) {
                        try {
                            pageDoc.close()
                        } catch (error: IOException) {
                            Log.w(TAG, "Не удалось закрыть временный документ оверлея: ${error.message}")
                        }
                    }
                    overlayPageDocs.clear()
                }
                checkCancelFlag(cancel)
                baseDoc.setAllSecurityToBeRemoved(true)
                saveDocument(baseDoc, target)
            } finally {
                overlayDoc.close()
            }
        } finally {
            baseDoc.close()
        }
        return targetPath
    }

    /**
     * Временный документ с одной страницей оверлея: PDFBox `Overlay` для каждой
     * страницы назначения берёт только первую страницу переданного документа,
     * поэтому для циклического наложения нужен отдельный документ на каждую
     * используемую страницу оверлея.
     */
    private fun createOverlayPageDocument(
        overlayDoc: PDDocument,
        pageIndex: Int,
    ): PDDocument {
        val temp = PDDocument()
        try {
            val sourcePage = overlayDoc.getPage(pageIndex)
            val imported = temp.importPage(sourcePage)
            ensureImportedResources(imported, sourcePage)
            return temp
        } catch (error: Exception) {
            try {
                temp.close()
            } catch (closeError: IOException) {
                Log.w(TAG, "Не удалось закрыть временный документ оверлея: ${closeError.message}")
            }
            throw error
        }
    }

    // ------------------------------------------------------------ metadata / repair

    private fun sanitizeMetadata(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourceFile = requirePdfFile(args.str("source"))
        val targetPath = args.str("target")
        val target = File(targetPath)
        ensureTargetNotSource(target, sourceFile)
        val password = args.password()
        checkCancelFlag(cancel)
        val doc = loadDocument(sourceFile, password)
        try {
            doc.setAllSecurityToBeRemoved(true)
            clearMetadata(doc, removeAttachments = true, removeJavaScript = true)
            checkCancelFlag(cancel)
            saveDocument(doc, target)
        } finally {
            doc.close()
        }
        return targetPath
    }

    private fun readMetadata(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): Map<String, Any?> {
        val file = requirePdfFile(args.str("path"))
        val password = args.password()
        checkCancelFlag(cancel)
        val doc = loadDocument(file, password)
        try {
            checkCancelFlag(cancel)
            return mapOf(
                "metadata" to readMetadataMap(doc),
                "hasXmp" to doc.documentCatalog.cosObject.containsKey(COSName.METADATA),
            )
        } finally {
            doc.close()
        }
    }

    private fun updateMetadata(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourceFile = requirePdfFile(args.str("source"))
        val targetPath = args.str("target")
        val target = File(targetPath)
        ensureTargetNotSource(target, sourceFile)
        val password = args.password()
        val stripAll = args.optBool("stripAll", false)
        val removeAtt = args.optBool("removeAttachments", false)
        val fields = linkedMapOf<String, String>()
        val rawFields = args["fields"]
        if (rawFields != null) {
            if (rawFields !is Map<*, *>) {
                throw IllegalArgumentException("Поле fields должно быть объектом метаданных PDF")
            }
            for ((key, value) in rawFields) {
                val name =
                    key as? String
                        ?: throw IllegalArgumentException("Некорректное имя поля метаданных")
                if (name !in METADATA_FIELDS) {
                    throw IllegalArgumentException("Неизвестное поле метаданных: $name")
                }
                val text =
                    value as? String
                        ?: throw IllegalArgumentException("Значение поля метаданных «$name» должно быть строкой")
                if (text.length > 4096) {
                    throw IllegalArgumentException(
                        "Значение поля метаданных «$name» слишком длинное (максимум 4096 символов)",
                    )
                }
                fields[name] = text
            }
        }
        if (!stripAll && !removeAtt && fields.isEmpty()) {
            throw IllegalArgumentException("Не заданы изменения метаданных PDF")
        }
        checkCancelFlag(cancel)
        val doc = loadDocument(sourceFile, password)
        try {
            doc.setAllSecurityToBeRemoved(true)
            val touchesMetadata = stripAll || fields.isNotEmpty()
            val info: PDDocumentInformation
            if (stripAll) {
                clearMetadata(doc, removeAttachments = removeAtt, removeJavaScript = false)
                info = PDDocumentInformation()
            } else {
                if (removeAtt) removeAttachmentsOnly(doc)
                info = doc.documentInformation
            }
            if (touchesMetadata) {
                val normalizedFields = linkedMapOf<String, String>()
                val infoDict = info.cosObject
                for ((name, rawValue) in fields) {
                    val cosKey = METADATA_COS_KEYS.getValue(name)
                    val value = rawValue.trim()
                    normalizedFields[name] = value
                    if (value.isEmpty()) {
                        infoDict.removeItem(cosKey)
                    } else {
                        infoDict.setString(cosKey, value)
                    }
                }
                if (infoDict.size() > 0) {
                    doc.documentInformation = info
                } else {
                    doc.document.trailer.removeItem(COSName.INFO)
                }
                if (stripAll) {
                    // Метаданные очищены, поэтому XMP собирается заново из итоговых Info-полей.
                    writeMetadataFromInfo(doc)
                } else {
                    updateXmpMetadata(doc, normalizedFields)
                }
            }
            checkCancelFlag(cancel)
            saveDocument(doc, target)
        } finally {
            doc.close()
        }
        return targetPath
    }

    private fun writeMetadataFromInfo(doc: PDDocument) {
        val merged = readMetadataMap(doc)
        if (merged.isEmpty()) {
            removeCatalogMetadata(doc.documentCatalog)
        } else {
            writeCatalogMetadata(doc, buildMetadataXmp(merged).toByteArray(Charsets.UTF_8))
        }
    }

    private fun removeCatalogMetadata(catalog: PDDocumentCatalog) {
        catalog.setMetadata(null)
        catalog.cosObject.removeItem(COSName.METADATA)
    }

    private fun writeCatalogMetadata(
        doc: PDDocument,
        xmpBytes: ByteArray,
    ) {
        val metadata = PDMetadata(doc)
        metadata.importXMPMetadata(xmpBytes)
        val catalog = doc.documentCatalog
        catalog.setMetadata(metadata)
        catalog.cosObject.setItem(COSName.METADATA, metadata.cosObject)
    }

    private fun readExistingXmpMetadata(catalog: PDDocumentCatalog): ByteArray? {
        val metadata = catalog.metadata ?: return null
        val bytes =
            try {
                metadata.exportXMPMetadata().use { it.readBytes() }
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось прочитать XMP-метаданные: ${error.message}")
                return null
            }
        return bytes.takeIf { it.isNotEmpty() }
    }

    private fun updateXmpMetadata(
        doc: PDDocument,
        fields: Map<String, String>,
    ) {
        val catalog = doc.documentCatalog
        val existing = readExistingXmpMetadata(catalog)
        if (existing == null) {
            writeMetadataFromInfo(doc)
            return
        }
        val document =
            try {
                parseXmpDocument(existing)
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось разобрать существующие XMP-метаданные: ${error.message}")
                writeMetadataFromInfo(doc)
                return
            }
        applyXmpFieldUpdates(document, fields)
        writeCatalogMetadata(doc, serializeXmlDocument(document).toByteArray(Charsets.UTF_8))
    }

    private fun parseXmpDocument(bytes: ByteArray): Document {
        val factory = DocumentBuilderFactory.newInstance()
        factory.isNamespaceAware = true
        factory.isExpandEntityReferences = false
        setXmlFeature(factory, "http://apache.org/xml/features/disallow-doctype-decl", true)
        setXmlFeature(factory, "http://xml.org/sax/features/external-general-entities", false)
        setXmlFeature(factory, "http://xml.org/sax/features/external-parameter-entities", false)
        val builder = factory.newDocumentBuilder()
        builder.setEntityResolver { _, _ -> InputSource(StringReader("")) }
        return builder.parse(ByteArrayInputStream(bytes))
    }

    private fun setXmlFeature(
        factory: DocumentBuilderFactory,
        feature: String,
        value: Boolean,
    ) {
        try {
            factory.setFeature(feature, value)
        } catch (error: Exception) {
            Log.d(TAG, "XML-функция $feature недоступна: ${error.message}")
        }
    }

    private fun applyXmpFieldUpdates(
        document: Document,
        fields: Map<String, String>,
    ) {
        val rdf = findOrCreateRdfElement(document)
        val description = findOrCreateRdfDescription(document, rdf)
        for ((name, rawValue) in fields) {
            val property = METADATA_XMP_PROPERTIES[name] ?: continue
            removeXmpProperty(document, property)
            val value = rawValue.trim()
            if (value.isNotEmpty()) {
                description.appendChild(createXmpPropertyElement(document, property, value))
            }
        }
    }

    private fun findOrCreateRdfElement(document: Document): Element {
        val existing = document.getElementsByTagNameNS(XMP_RDF_NS, "RDF")
        if (existing.length > 0) return existing.item(0) as Element
        val root = document.documentElement
        val parent: Element
        if (root == null) {
            val xmpmeta = document.createElementNS(XMP_X_NS, "x:xmpmeta")
            xmpmeta.setAttribute("xmlns:x", XMP_X_NS)
            document.appendChild(xmpmeta)
            parent = xmpmeta
        } else {
            parent = root
        }
        val rdf = document.createElementNS(XMP_RDF_NS, "rdf:RDF")
        ensureNamespaceDeclaration(rdf, "rdf", XMP_RDF_NS)
        parent.appendChild(rdf)
        return rdf
    }

    private fun findOrCreateRdfDescription(
        document: Document,
        rdf: Element,
    ): Element {
        val existing = document.getElementsByTagNameNS(XMP_RDF_NS, "Description")
        if (existing.length > 0) return existing.item(0) as Element
        val description = document.createElementNS(XMP_RDF_NS, "rdf:Description")
        ensureNamespaceDeclaration(description, "rdf", XMP_RDF_NS)
        description.setAttributeNS(XMP_RDF_NS, "rdf:about", "")
        rdf.appendChild(description)
        return description
    }

    private fun removeXmpProperty(
        document: Document,
        property: XmpProperty,
    ) {
        val elements = document.getElementsByTagNameNS(property.namespaceUri, property.localName)
        val elementsToRemove = ArrayList<Node>(elements.length)
        for (index in 0 until elements.length) {
            elements.item(index)?.let { elementsToRemove.add(it) }
        }
        for (node in elementsToRemove) {
            node.parentNode?.removeChild(node)
        }
        val descriptions = document.getElementsByTagNameNS(XMP_RDF_NS, "Description")
        val descriptionElements = ArrayList<Element>(descriptions.length)
        for (index in 0 until descriptions.length) {
            (descriptions.item(index) as? Element)?.let { descriptionElements.add(it) }
        }
        for (description in descriptionElements) {
            val attributes = description.attributes
            val attributesToRemove = ArrayList<Attr>()
            for (index in 0 until attributes.length) {
                val attribute = attributes.item(index) as? Attr ?: continue
                if (attribute.namespaceURI == property.namespaceUri &&
                    attribute.localName == property.localName
                ) {
                    attributesToRemove.add(attribute)
                }
            }
            for (attribute in attributesToRemove) {
                description.removeAttributeNode(attribute)
            }
        }
    }

    private fun createXmpPropertyElement(
        document: Document,
        property: XmpProperty,
        value: String,
    ): Element {
        val element =
            document.createElementNS(property.namespaceUri, "${property.prefix}:${property.localName}")
        ensureNamespaceDeclaration(element, property.prefix, property.namespaceUri)
        when (property.kind) {
            XmpValueKind.TEXT -> element.appendChild(document.createTextNode(value))
            XmpValueKind.ALT -> {
                val alt = createRdfElement(document, "Alt")
                val li = createRdfElement(document, "li")
                li.setAttributeNS(XMP_XML_NS, "xml:lang", "x-default")
                li.appendChild(document.createTextNode(value))
                alt.appendChild(li)
                element.appendChild(alt)
            }
            XmpValueKind.SEQ -> {
                val seq = createRdfElement(document, "Seq")
                val li = createRdfElement(document, "li")
                li.appendChild(document.createTextNode(value))
                seq.appendChild(li)
                element.appendChild(seq)
            }
        }
        return element
    }

    private fun createRdfElement(
        document: Document,
        localName: String,
    ): Element {
        val element = document.createElementNS(XMP_RDF_NS, "rdf:$localName")
        ensureNamespaceDeclaration(element, "rdf", XMP_RDF_NS)
        return element
    }

    private fun ensureNamespaceDeclaration(
        element: Element,
        prefix: String,
        namespaceUri: String,
    ) {
        var current: Node? = element
        while (current != null) {
            if (current.nodeType == Node.ELEMENT_NODE) {
                val currentElement = current as Element
                val declared = currentElement.getAttribute("xmlns:$prefix")
                if (declared == namespaceUri) return
                if (declared.isNotEmpty()) break
            }
            current = current.parentNode
        }
        element.setAttribute("xmlns:$prefix", namespaceUri)
    }

    private fun serializeXmlDocument(document: Document): String {
        val out = StringBuilder()
        var child: Node? = document.firstChild
        while (child != null) {
            appendXmlNode(out, child)
            child = child.nextSibling
        }
        return out.toString()
    }

    private fun appendXmlNode(
        out: StringBuilder,
        node: Node,
    ) {
        when (node.nodeType) {
            Node.ELEMENT_NODE -> appendXmlElement(out, node as Element)
            Node.TEXT_NODE, Node.CDATA_SECTION_NODE -> out.append(xmlEscape(node.nodeValue ?: ""))
            Node.PROCESSING_INSTRUCTION_NODE -> {
                val instruction = node as ProcessingInstruction
                out.append("<?").append(instruction.target)
                val data = instruction.data
                if (!data.isNullOrEmpty()) out.append(' ').append(data)
                out.append("?>")
            }
            Node.COMMENT_NODE -> out.append("<!--").append(node.nodeValue ?: "").append("-->")
            else -> Unit
        }
    }

    private fun appendXmlElement(
        out: StringBuilder,
        element: Element,
    ) {
        out.append('<').append(element.tagName)
        val attributes = element.attributes
        for (index in 0 until attributes.length) {
            val attribute = attributes.item(index) as? Attr ?: continue
            out.append(' ').append(attribute.nodeName).append("=\"")
            out.append(xmlEscape(attribute.value))
            out.append('"')
        }
        if (!element.hasChildNodes()) {
            out.append("/>")
            return
        }
        out.append('>')
        var child: Node? = element.firstChild
        while (child != null) {
            appendXmlNode(out, child)
            child = child.nextSibling
        }
        out.append("</").append(element.tagName).append('>')
    }

    private fun removeAttachmentsOnly(doc: PDDocument) {
        val catalog = doc.documentCatalog
        val names = catalog.names
        if (names != null) {
            names.cosObject.removeItem(COSName.EMBEDDED_FILES)
            if (names.cosObject.size() == 0) catalog.cosObject.removeItem(COSName.NAMES)
        }
        catalog.cosObject.removeItem(COSName.getPDFName("AF"))
        for (page in doc.pages) {
            page.cosObject.removeItem(COSName.getPDFName("AF"))
        }
    }

    private fun xmlEscape(value: String): String {
        val cleaned = StringBuilder(value.length)
        for (ch in value) {
            val code = ch.code
            if (code < 0x20 && code != 0x09 && code != 0x0A && code != 0x0D) continue
            if (code == 0xFFFE || code == 0xFFFF) continue
            cleaned.append(ch)
        }
        return cleaned
            .toString()
            .replace("&", "&amp;")
            .replace("<", "&lt;")
            .replace(">", "&gt;")
            .replace("\"", "&quot;")
            .replace("'", "&apos;")
    }

    private fun buildMetadataXmp(metadata: Map<String, String>): String {
        fun value(key: String): String? = metadata[key]?.trim()?.takeIf { it.isNotEmpty() }
        val title = value("title")
        val author = value("author")
        val subject = value("subject")
        val keywords = value("keywords")
        val creator = value("creator")
        val producer = value("producer")
        val creationDate = value("creationDate")
        val modDate = value("modDate")
        val xml = StringBuilder()
        xml.append("<?xpacket begin=\"\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>")
        xml.append("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\">")
        xml.append("<rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">")
        xml.append(
            "<rdf:Description rdf:about=\"\" " +
                "xmlns:dc=\"http://purl.org/dc/elements/1.1/\" " +
                "xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\" " +
                "xmlns:pdf=\"http://ns.adobe.com/pdf/1.3/\">",
        )
        if (title != null) {
            xml.append("<dc:title><rdf:Alt><rdf:li xml:lang=\"x-default\">")
            xml.append(xmlEscape(title))
            xml.append("</rdf:li></rdf:Alt></dc:title>")
        }
        if (author != null) {
            xml.append("<dc:creator><rdf:Seq><rdf:li>")
            xml.append(xmlEscape(author))
            xml.append("</rdf:li></rdf:Seq></dc:creator>")
        }
        if (subject != null) {
            xml.append("<dc:description><rdf:Alt><rdf:li xml:lang=\"x-default\">")
            xml.append(xmlEscape(subject))
            xml.append("</rdf:li></rdf:Alt></dc:description>")
        }
        if (keywords != null) {
            xml.append("<pdf:Keywords>")
            xml.append(xmlEscape(keywords))
            xml.append("</pdf:Keywords>")
        }
        if (creator != null) {
            xml.append("<xmp:CreatorTool>")
            xml.append(xmlEscape(creator))
            xml.append("</xmp:CreatorTool>")
        }
        if (producer != null) {
            xml.append("<pdf:Producer>")
            xml.append(xmlEscape(producer))
            xml.append("</pdf:Producer>")
        }
        if (creationDate != null) {
            xml.append("<xmp:CreateDate>")
            xml.append(xmlEscape(creationDate))
            xml.append("</xmp:CreateDate>")
        }
        if (modDate != null) {
            xml.append("<xmp:ModifyDate>")
            xml.append(xmlEscape(modDate))
            xml.append("</xmp:ModifyDate>")
        }
        xml.append("</rdf:Description></rdf:RDF></x:xmpmeta><?xpacket end=\"w\"?>")
        return xml.toString()
    }

    private fun linearize(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourceFile = requirePdfFile(args.str("source"))
        val targetPath = args.str("target")
        val target = File(targetPath)
        ensureTargetNotSource(target, sourceFile)
        checkCancelFlag(cancel)
        throw UnsupportedPdfFeatureException(
            "Линеаризация PDF (Fast Web View) не поддерживается на Android: " +
                "PDFBox не выполняет линеаризацию. Используйте Windows-версию или qpdf.",
        )
    }

    private fun repair(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourceFile = requirePdfFile(args.str("source"))
        val targetPath = args.str("target")
        val target = File(targetPath)
        ensureTargetNotSource(target, sourceFile)
        checkCancelFlag(cancel)
        val doc =
            try {
                PDDocument.load(sourceFile)
            } catch (error: InvalidPasswordException) {
                throw PdfPasswordRequiredException("PDF защищён паролем: восстановление без пароля невозможно")
            } catch (error: IOException) {
                throw PdfEngineException(
                    "Не удалось восстановить PDF: ${error.message ?: "повреждённый файл"}",
                    error,
                )
            }
        try {
            val count = doc.numberOfPages
            for (index in 0 until count) {
                checkCancelFlag(cancel)
                val page = doc.getPage(index)
                page.mediaBox
                page.cropBox
                page.rotation
            }
            doc.setAllSecurityToBeRemoved(true)
            checkCancelFlag(cancel)
            saveDocument(doc, target)
        } catch (error: CancelledByTokenException) {
            throw error
        } catch (error: IOException) {
            throw PdfEngineException(
                "Не удалось восстановить PDF: ${error.message ?: "ошибка чтения"}",
                error,
            )
        } finally {
            doc.close()
        }
        return targetPath
    }

    private fun validate(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): Boolean {
        val path = args.str("path")
        val password = args.password()
        checkCancelFlag(cancel)
        val file = File(path)
        if (!file.isFile) return false
        return try {
            val doc = PDDocument.load(file, password ?: "")
            try {
                val count = doc.numberOfPages
                if (count < 0) return false
                doc.documentCatalog
                if (count > 0) {
                    val page = doc.getPage(0)
                    page.mediaBox
                }
                checkCancelFlag(cancel)
                true
            } finally {
                doc.close()
            }
        } catch (error: CancelledByTokenException) {
            throw error
        } catch (error: Exception) {
            Log.d(TAG, "PDF не прошёл проверку: ${error.message}")
            false
        }
    }

    // ------------------------------------------------------------ PDF/A

    private fun convertToPdfA(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourceFile = requirePdfFile(args.str("source"))
        val targetPath = args.str("target")
        val target = File(targetPath)
        ensureTargetNotSource(target, sourceFile)
        val password = args.password()
        val conformance = (args.optStr("conformance") ?: "2b").trim().lowercase(Locale.ROOT)
        if (!Regex("^[123][bu]$").matches(conformance)) {
            throw IllegalArgumentException(
                "Некорректный профиль PDF/A: «$conformance» (ожидается 1b/2b/2u/3b)",
            )
        }
        val iccBase64 =
            args.optStr("iccBytesBase64")
                ?: throw IllegalArgumentException(
                    "Для экспорта PDF/A не передан ICC-профиль sRGB (iccBytesBase64)",
                )
        val iccBytes =
            try {
                Base64.getMimeDecoder().decode(iccBase64)
            } catch (error: IllegalArgumentException) {
                throw IllegalArgumentException("Некорректный ICC-профиль в iccBytesBase64: ${error.message}")
            }
        if (iccBytes.isEmpty()) throw IllegalArgumentException("Пустой ICC-профиль в iccBytesBase64")
        checkCancelFlag(cancel)
        val doc = loadDocument(sourceFile, password)
        try {
            doc.setAllSecurityToBeRemoved(true)
            checkCancelFlag(cancel)
            ensureFontsEmbedded(doc, cancel)
            checkCancelFlag(cancel)
            val part = conformance[0] - '0'
            val level = conformance[1].uppercaseChar()
            val xmp = buildPdfaXmp(part, level)
            val metadata = PDMetadata(doc)
            metadata.importXMPMetadata(xmp.toByteArray(Charsets.UTF_8))
            val catalog = doc.documentCatalog
            val outputIntent = PDOutputIntent(doc, ByteArrayInputStream(iccBytes))
            outputIntent.info = "sRGB2014"
            outputIntent.outputConditionIdentifier = "sRGB IEC61966-2.1"
            outputIntent.registryName = "http://www.color.org"
            catalog.setOutputIntents(listOf(outputIntent))
            clearMetadata(doc, removeAttachments = part < 3, removeJavaScript = true)
            // clearMetadata сбрасывает /Metadata каталога — возвращаем XMP PDF/A после очистки.
            catalog.setMetadata(metadata)
            checkCancelFlag(cancel)
            saveDocument(doc, target)
        } finally {
            doc.close()
        }
        return targetPath
    }

    private fun ensureFontsEmbedded(
        doc: PDDocument,
        cancel: AtomicBoolean?,
    ) {
        val nonEmbedded = linkedSetOf<String>()
        val visitedResources = Collections.newSetFromMap(IdentityHashMap<COSBase, Boolean>())
        for (page in doc.pages) {
            checkCancelFlag(cancel)
            collectNonEmbeddedFonts(page.resources, nonEmbedded, visitedResources)
        }
        if (nonEmbedded.isNotEmpty()) {
            val names = nonEmbedded.take(5).joinToString(", ") { "«$it»" }
            throw FontsNotEmbeddedException(
                "PDF/A: шрифты $names не встроены в документ — экспорт PDF/A требует " +
                    "внедрённых шрифтов (пересоберите PDF из исходного документа)",
            )
        }
    }

    private fun collectNonEmbeddedFonts(
        resources: PDResources?,
        nonEmbedded: MutableSet<String>,
        visitedResources: MutableSet<COSBase>,
    ) {
        if (resources == null) return
        if (!visitedResources.add(resources.cosObject)) return
        for (fontName in resources.fontNames) {
            val font: PDFont? =
                try {
                    resources.getFont(fontName)
                } catch (error: Exception) {
                    Log.w(TAG, "Не удалось разобрать шрифт «${fontName.name}»: ${error.message}")
                    null
                }
            if (font == null) {
                nonEmbedded.add(fontName.name)
                continue
            }
            if (!isFontEmbedded(font)) {
                nonEmbedded.add(font.name ?: fontName.name)
            }
        }
        for (xObjectName in resources.xObjectNames) {
            val xObject: PDXObject? =
                try {
                    resources.getXObject(xObjectName)
                } catch (error: Exception) {
                    Log.w(TAG, "Не удалось разобрать XObject «${xObjectName.name}»: ${error.message}")
                    null
                }
            if (xObject is PDFormXObject) {
                collectNonEmbeddedFonts(xObject.resources, nonEmbedded, visitedResources)
            }
        }
    }

    private fun isFontEmbedded(font: PDFont): Boolean {
        if (font is PDType3Font) {
            val charProcs = font.charProcs
            return charProcs != null && charProcs.size() > 0
        }
        if (font.isEmbedded) return true
        val descriptor = font.fontDescriptor ?: return false
        return descriptor.fontFile != null || descriptor.fontFile2 != null || descriptor.fontFile3 != null
    }

    private fun buildPdfaXmp(
        part: Int,
        level: Char,
    ): String =
        "<?xpacket begin=\"\uFEFF\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>" +
            "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\">" +
            "<rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">" +
            "<rdf:Description rdf:about=\"\" xmlns:pdfaid=\"http://www.aiim.org/pdfa/ns/id/\">" +
            "<pdfaid:part>$part</pdfaid:part>" +
            "<pdfaid:conformance>$level</pdfaid:conformance>" +
            "</rdf:Description></rdf:RDF></x:xmpmeta>" +
            "<?xpacket end=\"w\"?>"

    // ------------------------------------------------------------ forms

    private fun formFields(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val file = requirePdfFile(args.str("source"))
        val password = args.password()
        checkCancelFlag(cancel)
        val doc = loadDocument(file, password)
        try {
            val form = doc.documentCatalog.acroForm ?: return "[]"
            val pageIndexByAnnotation = IdentityHashMap<COSDictionary, Int>()
            val entries = mutableListOf<FormFieldEntry>()
            for (field in form.fieldTree) {
                checkCancelFlag(cancel)
                if (field is PDNonTerminalField) continue
                val entry =
                    try {
                        describeField(doc, field, pageIndexByAnnotation)
                    } catch (error: CancelledByTokenException) {
                        throw error
                    } catch (error: Exception) {
                        Log.w(TAG, "Поле формы пропущено: ${error.message}")
                        null
                    } ?: continue
                entries.add(entry)
            }
            entries.sortWith(
                compareBy<FormFieldEntry>(
                    { it.pageIndex ?: Int.MAX_VALUE },
                    { it.rectTop },
                    { it.name },
                ),
            )
            val json =
                entries.map { entry ->
                    PdfJson.obj(
                        listOf(
                            "name" to PdfJson.quote(entry.name),
                            "type" to PdfJson.quote(entry.type),
                            "value" to PdfJson.stringOrNull(entry.value),
                            "pageIndex" to PdfJson.intOrNull(entry.pageIndex),
                            "rect" to
                                (
                                    entry.rect?.let { rect ->
                                        PdfJson.array(rect.map { PdfJson.number(it) })
                                    } ?: "null"
                                ),
                            "options" to PdfJson.array(entry.options.map { PdfJson.quote(it) }),
                            "readOnly" to PdfJson.bool(entry.readOnly),
                        ),
                    )
                }
            return PdfJson.array(json)
        } finally {
            doc.close()
        }
    }

    private fun describeField(
        doc: PDDocument,
        field: PDField,
        pageIndexByAnnotation: IdentityHashMap<COSDictionary, Int>,
    ): FormFieldEntry? {
        val name =
            field.fullyQualifiedName?.takeIf { it.isNotBlank() }
                ?: field.partialName?.takeIf { it.isNotBlank() }
                ?: return null
        val type =
            when (field) {
                is PDTextField -> "text"
                is PDCheckBox -> "checkbox"
                is PDRadioButton -> "radio"
                is PDComboBox, is PDListBox -> "choice"
                is PDPushButton -> "button"
                is PDSignatureField -> "signature"
                else -> "unknown"
            }
        val value: String? =
            when (field) {
                is PDCheckBox -> if (field.isChecked) "true" else "false"
                is PDTextField -> field.value?.takeIf { it.isNotEmpty() }
                is PDRadioButton -> field.valueAsString?.takeIf { it.isNotBlank() && it != "Off" }
                is PDChoice -> field.valueAsString?.takeIf { it.isNotEmpty() }
                is PDSignatureField ->
                    runCatching { field.valueAsString }.getOrNull()?.takeIf { it.isNotBlank() }
                is PDPushButton -> field.valueAsString?.takeIf { it.isNotBlank() }
                else -> runCatching { field.valueAsString }.getOrNull()?.takeIf { it.isNotBlank() }
            }
        val options: List<String> =
            when (field) {
                is PDChoice -> field.options ?: emptyList()
                is PDRadioButton -> field.exportValues?.takeIf { it.isNotEmpty() } ?: field.onValues.toList()
                else -> emptyList()
            }
        val widget = field.widgets.firstOrNull { it.rectangle != null }
        var pageIndex: Int? = null
        var rect: List<Double>? = null
        if (widget != null) {
            val page = resolveWidgetPage(doc, widget, pageIndexByAnnotation)
            if (page != null) {
                pageIndex = doc.pages.indexOf(page).takeIf { it >= 0 }
                val geometry = pageGeometry(page)
                val rectangle = widget.rectangle
                if (rectangle != null) {
                    val box = rectangle.toPdfBox()
                    val display =
                        PdfGeometryMath.pdfRectToDisplayRect(
                            box.left,
                            box.bottom,
                            box.right,
                            box.top,
                            geometry.effectiveBox,
                            geometry.rotation,
                        )
                    rect = listOf(display.left, display.top, display.right, display.bottom)
                }
            }
        }
        return FormFieldEntry(name, type, value, pageIndex, rect, options, field.isReadOnly)
    }

    private fun resolveWidgetPage(
        doc: PDDocument,
        widget: PDAnnotationWidget,
        pageIndexByAnnotation: IdentityHashMap<COSDictionary, Int>,
    ): PDPage? {
        val direct =
            try {
                widget.page
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось определить страницу виджета: ${error.message}")
                null
            }
        if (direct != null) return direct
        val key = widget.cosObject
        pageIndexByAnnotation[key]?.let { index ->
            if (index in 0 until doc.numberOfPages) return doc.getPage(index)
        }
        for (index in 0 until doc.numberOfPages) {
            val page = doc.getPage(index)
            val annotations =
                try {
                    page.annotations
                } catch (error: Exception) {
                    Log.w(TAG, "Не удалось прочитать аннотации страницы ${index + 1}: ${error.message}")
                    null
                } ?: continue
            for (annotation in annotations) {
                pageIndexByAnnotation[annotation.cosObject] = index
            }
            if (annotations.any { it.cosObject === key || it.cosObject == key }) {
                return page
            }
        }
        return null
    }

    private fun fillForm(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourceFile = requirePdfFile(args.str("source"))
        val targetPath = args.str("target")
        val target = File(targetPath)
        ensureTargetNotSource(target, sourceFile)
        val password = args.password()
        val rawValues = args["values"] as? Map<*, *> ?: emptyMap<Any?, Any?>()
        val values = LinkedHashMap<String, String>()
        for ((key, value) in rawValues) {
            val name = key as? String ?: continue
            if (name.isBlank()) continue
            values[name] = value?.toString() ?: ""
        }
        val flatten = args.optBool("flatten", true)
        checkCancelFlag(cancel)
        val doc = loadDocument(sourceFile, password)
        try {
            val form =
                doc.documentCatalog.acroForm
                    ?: throw PdfEngineException("В PDF-документе нет формы AcroForm")
            form.setNeedAppearances(false)
            val unicodeFontName = if (values.isEmpty()) null else ensureUnicodeFont(doc, form)
            val fields = mutableListOf<PDField>()
            for (field in form.fieldTree) {
                if (field !is PDNonTerminalField) fields.add(field)
            }
            val radioFailures = mutableListOf<String>()
            for ((name, value) in values) {
                checkCancelFlag(cancel)
                val matched = matchFields(form, fields, name)
                if (matched.isEmpty()) {
                    Log.w(TAG, "Поле формы «$name» не найдено")
                    continue
                }
                for (field in matched) {
                    checkCancelFlag(cancel)
                    if (field.isReadOnly) {
                        Log.w(TAG, "Поле формы «${field.fullyQualifiedName}» только для чтения — пропущено")
                        continue
                    }
                    val failure = applyFieldValue(field, value, unicodeFontName)
                    if (failure != null) radioFailures.add(failure)
                }
            }
            if (radioFailures.isNotEmpty()) {
                throw PdfEngineException(
                    "Не удалось применить значения радиопереключателей PDF: " +
                        radioFailures.joinToString("; "),
                )
            }
            if (flatten) {
                checkCancelFlag(cancel)
                try {
                    form.flatten()
                } catch (error: IOException) {
                    throw PdfEngineException(
                        "Не удалось сгладить PDF-форму: ${error.message ?: "ошибка PDFBox"}",
                        error,
                    )
                }
                if (form.fields.isEmpty()) {
                    doc.documentCatalog.acroForm = null
                }
            }
            doc.setAllSecurityToBeRemoved(true)
            checkCancelFlag(cancel)
            saveDocument(doc, target)
        } finally {
            doc.close()
        }
        return targetPath
    }

    private fun matchFields(
        form: PDAcroForm,
        fields: List<PDField>,
        key: String,
    ): List<PDField> {
        val exact = form.getField(key)
        if (exact != null && exact !is PDNonTerminalField) return listOf(exact)
        val lowerKey = key.lowercase(Locale.ROOT)
        val suffix = ".$lowerKey"
        return fields.filter { field ->
            val full = field.fullyQualifiedName?.lowercase(Locale.ROOT) ?: ""
            val partial = field.partialName?.lowercase(Locale.ROOT) ?: ""
            full == lowerKey || partial == lowerKey || full.endsWith(suffix)
        }
    }

    private fun applyFieldValue(
        field: PDField,
        value: String,
        unicodeFontName: String?,
    ): String? {
        when (field) {
            is PDTextField -> {
                if (unicodeFontName != null && needsUnicodeFont(value)) {
                    field.defaultAppearance = "/$unicodeFontName 0 Tf 0 g"
                }
                try {
                    field.setValue(value)
                } catch (error: Exception) {
                    if (unicodeFontName != null) {
                        field.defaultAppearance = "/$unicodeFontName 0 Tf 0 g"
                        try {
                            field.setValue(value)
                        } catch (retryError: Exception) {
                            throw PdfEngineException(
                                "Не удалось заполнить текстовое поле «${field.fullyQualifiedName}»: " +
                                    (retryError.message ?: retryError.javaClass.simpleName),
                                retryError,
                            )
                        }
                    } else {
                        throw PdfEngineException(
                            "Не удалось заполнить текстовое поле «${field.fullyQualifiedName}»: " +
                                (error.message ?: error.javaClass.simpleName),
                            error,
                        )
                    }
                }
            }
            is PDCheckBox -> {
                val want = parseCheckboxValue(value, field.onValue)
                try {
                    if (want != field.isChecked) {
                        if (want) field.check() else field.unCheck()
                    }
                } catch (error: Exception) {
                    throw PdfEngineException(
                        "Не удалось изменить флажок «${field.fullyQualifiedName}»: " +
                            (error.message ?: error.javaClass.simpleName),
                        error,
                    )
                }
            }
            is PDRadioButton -> return applyRadioValue(field, value)
            is PDChoice -> {
                if (value.isNotEmpty()) {
                    try {
                        field.setValue(value)
                    } catch (error: Exception) {
                        throw PdfEngineException(
                            "Не удалось выбрать значение «$value» в поле «${field.fullyQualifiedName}»: " +
                                (error.message ?: error.javaClass.simpleName),
                            error,
                        )
                    }
                }
            }
            is PDPushButton, is PDSignatureField -> {
                Log.d(TAG, "Поле «${field.fullyQualifiedName}» не заполняется")
            }
            else -> Log.w(TAG, "Неподдерживаемый тип поля формы: ${field.javaClass.simpleName}")
        }
        return null
    }

    private fun applyRadioValue(
        field: PDRadioButton,
        rawValue: String,
    ): String? {
        val fieldName = field.fullyQualifiedName?.takeIf { it.isNotBlank() } ?: field.partialName ?: "?"
        val requested = rawValue.trim()
        val exportValues = field.exportValues.orEmpty().filter { it.isNotBlank() }
        val onValues = field.onValues.filter { it.isNotBlank() && !it.equals("Off", ignoreCase = true) }
        val available = (if (exportValues.isNotEmpty()) exportValues else onValues).distinct()
        val target = resolveRadioTarget(field, requested, exportValues, onValues)
        if (target == null) {
            val options =
                if (available.isEmpty()) {
                    "доступные значения не заданы"
                } else {
                    "доступно: ${available.joinToString(", ")}"
                }
            return "поле «$fieldName»: значение «$rawValue» не найдено ($options)"
        }
        try {
            field.setValue(target)
        } catch (error: Exception) {
            return "поле «$fieldName»: не удалось установить значение «$rawValue» " +
                "(${error.message ?: error.javaClass.simpleName})"
        }
        if (!isRadioTargetApplied(field, target)) {
            return "поле «$fieldName»: значение «$rawValue» не применено"
        }
        return null
    }

    private fun resolveRadioTarget(
        field: PDRadioButton,
        requested: String,
        exportValues: List<String>,
        onValues: List<String>,
    ): String? {
        if (requested.isEmpty() || requested.equals("Off", ignoreCase = true)) return "Off"
        exportValues.firstOrNull { it == requested }?.let { return it }
        onValues.firstOrNull { it == requested }?.let { return it }
        val ciExport = exportValues.filter { it.equals(requested, ignoreCase = true) }
        if (ciExport.size == 1) return ciExport.single()
        if (ciExport.size > 1) return null
        val ciOn = onValues.filter { it.equals(requested, ignoreCase = true) }
        if (ciOn.size == 1) return ciOn.single()
        if (ciOn.size > 1) return null
        if (exportValues.isNotEmpty()) {
            val widgets = field.widgets
            if (widgets.size == exportValues.size) {
                val matchedIndexes = ArrayList<Int>()
                for ((index, widget) in widgets.withIndex()) {
                    if (widgetAppearanceStates(widget).any { it.equals(requested, ignoreCase = true) }) {
                        matchedIndexes.add(index)
                    }
                }
                if (matchedIndexes.size == 1) return exportValues[matchedIndexes.single()]
            }
        }
        return null
    }

    private fun widgetAppearanceStates(widget: PDAnnotationWidget): List<String> =
        runCatching {
            widget.appearance
                ?.normalAppearance
                ?.subDictionary
                ?.keys
                ?.mapNotNull { name -> name.name?.takeIf { it.isNotBlank() && it != "Off" } }
                ?: emptyList()
        }.getOrDefault(emptyList())

    private fun isRadioTargetApplied(
        field: PDRadioButton,
        target: String,
    ): Boolean {
        val value = runCatching { field.valueAsString }.getOrNull()?.trim().orEmpty()
        if (target == "Off") return value == "Off" || value.isEmpty()
        if (value == target) return true
        val stored = field.cosObject.getNameAsString(COSName.V)?.trim().orEmpty()
        if (stored == target) return true
        val exportValues = field.exportValues.orEmpty()
        if (exportValues.isNotEmpty() && stored.isNotEmpty()) {
            val index = exportValues.indexOf(target)
            if (index >= 0) {
                val state = field.widgets.getOrNull(index)?.appearanceState?.name
                if (state == stored && state != "Off") return true
            }
        }
        return false
    }

    private fun needsUnicodeFont(value: String): Boolean = value.any { it.code > 0x7E }

    private fun parseCheckboxValue(
        raw: String,
        onValue: String?,
    ): Boolean {
        val value = raw.trim().lowercase(Locale.ROOT)
        if (value in CHECKBOX_TRUE_VALUES) return true
        if (value in CHECKBOX_FALSE_VALUES) return false
        if (!onValue.isNullOrBlank() && value == onValue.lowercase(Locale.ROOT)) return true
        return false
    }

    private fun ensureUnicodeFont(
        doc: PDDocument,
        form: PDAcroForm,
    ): String? {
        val font = loadUnicodeFont(doc) ?: return null
        val resources = form.defaultResources ?: PDResources().also { form.defaultResources = it }
        val name = resources.add(font)
        form.defaultResources = resources
        return name.name
    }

    private fun loadUnicodeFont(doc: PDDocument): PDFont? {
        if (PDFBoxResourceLoader.isReady()) {
            try {
                PDFBoxResourceLoader.getStream(LIBERATION_FONT_ASSET).use { stream ->
                    return PDType0Font.load(doc, stream, true)
                }
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось загрузить встроенный шрифт LiberationSans: ${error.message}")
            }
        }
        for (path in SYSTEM_FONT_CANDIDATES) {
            val file = File(path)
            if (!file.isFile) continue
            try {
                FileInputStream(file).use { stream ->
                    return PDType0Font.load(doc, stream, true)
                }
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось загрузить системный шрифт $path: ${error.message}")
            }
        }
        return null
    }

    // ------------------------------------------------------------ rendering

    private fun renderPageBitmap(
        file: File,
        pageIndex: Int,
        dpi: Int,
        password: String?,
        cancel: AtomicBoolean?,
        loadedDoc: PDDocument?,
        maxDimension: Int = PdfGeometryMath.MAX_RENDER_DIMENSION,
    ): Bitmap {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM || password.isNullOrEmpty()) {
            try {
                return renderWithAndroidPdfRenderer(file, pageIndex, dpi, password, cancel, maxDimension)
            } catch (error: CancelledByTokenException) {
                throw error
            } catch (error: IllegalArgumentException) {
                throw error
            } catch (error: Exception) {
                Log.w(
                    TAG,
                    "Android PdfRenderer не смог отрисовать страницу ${pageIndex + 1} " +
                        "(${error.message}); используется PDFBox",
                )
            }
        }
        val doc = loadedDoc ?: loadDocument(file, password)
        try {
            return renderWithPdfBox(doc, pageIndex, dpi, cancel, maxDimension)
        } finally {
            if (loadedDoc == null) doc.close()
        }
    }

    private fun renderWithAndroidPdfRenderer(
        file: File,
        pageIndex: Int,
        dpi: Int,
        password: String?,
        cancel: AtomicBoolean?,
        maxDimension: Int,
    ): Bitmap {
        val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        try {
            val renderer =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM) {
                    val params = LoadParams.Builder().setPassword(password ?: "").build()
                    PdfRenderer(descriptor, params)
                } else {
                    PdfRenderer(descriptor)
                }
            try {
                val count = renderer.pageCount
                if (pageIndex < 0 || pageIndex >= count) {
                    throw IllegalArgumentException("Страница ${pageIndex + 1} вне диапазона PDF ($count стр.)")
                }
                checkCancelFlag(cancel)
                val page = renderer.openPage(pageIndex)
                try {
                    val pageWidth = page.width.toDouble()
                    val pageHeight = page.height.toDouble()
                    if (pageWidth <= 0.0 || pageHeight <= 0.0) {
                        throw PdfEngineException("Android PdfRenderer вернул некорректный размер страницы")
                    }
                    val size = PdfGeometryMath.scaledRenderSize(pageWidth, pageHeight, dpi, maxDimension)
                    val width = size.width.roundToInt().coerceAtLeast(1)
                    val height = size.height.roundToInt().coerceAtLeast(1)
                    val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                    try {
                        bitmap.eraseColor(Color.WHITE)
                        val matrix = Matrix()
                        matrix.setScale(width / page.width.toFloat(), height / page.height.toFloat())
                        page.render(bitmap, null, matrix, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                        checkCancelFlag(cancel)
                        return bitmap
                    } catch (error: Exception) {
                        bitmap.recycle()
                        throw error
                    }
                } finally {
                    page.close()
                }
            } finally {
                renderer.close()
            }
        } finally {
            descriptor.close()
        }
    }

    private fun renderWithPdfBox(
        doc: PDDocument,
        pageIndex: Int,
        dpi: Int,
        cancel: AtomicBoolean?,
        maxDimension: Int,
    ): Bitmap {
        val count = doc.numberOfPages
        if (pageIndex < 0 || pageIndex >= count) {
            throw IllegalArgumentException("Страница ${pageIndex + 1} вне диапазона PDF ($count стр.)")
        }
        checkCancelFlag(cancel)
        val geometry = pageGeometry(doc.getPage(pageIndex))
        val scale =
            PdfGeometryMath.renderScale(geometry.displayWidth, geometry.displayHeight, dpi, maxDimension)
        val renderer = PDFRenderer(doc)
        val bitmap = renderer.renderImage(pageIndex, scale.toFloat(), ImageType.RGB)
        checkCancelFlag(cancel)
        return bitmap
    }

    private fun writePng(
        bitmap: Bitmap,
        target: File,
    ) {
        target.parentFile?.mkdirs()
        if (target.isDirectory) {
            throw IllegalArgumentException("Целевой путь указывает на каталог: ${target.name}")
        }
        val ok = FileOutputStream(target).use { out -> bitmap.compress(Bitmap.CompressFormat.PNG, 100, out) }
        if (!ok) {
            target.delete()
            throw PdfEngineException("Не удалось сохранить PNG: ${target.name}")
        }
    }

    // ------------------------------------------------------------ metadata helpers

    private fun clearMetadata(
        doc: PDDocument,
        removeAttachments: Boolean,
        removeJavaScript: Boolean,
    ) {
        val catalog = doc.documentCatalog
        doc.setDocumentInformation(PDDocumentInformation())
        doc.document.trailer.removeItem(COSName.INFO)
        catalog.setMetadata(null)
        catalog.cosObject.removeItem(COSName.METADATA)
        val names = catalog.names
        if (names != null) {
            if (removeAttachments) names.cosObject.removeItem(COSName.EMBEDDED_FILES)
            if (removeJavaScript) names.cosObject.removeItem(COSName.JAVA_SCRIPT)
            if (names.cosObject.size() == 0) catalog.cosObject.removeItem(COSName.NAMES)
        }
        if (removeAttachments) {
            catalog.cosObject.removeItem(COSName.getPDFName("AF"))
        }
        if (removeAttachments || removeJavaScript) {
            for (page in doc.pages) {
                if (removeAttachments) page.cosObject.removeItem(COSName.getPDFName("AF"))
                page.cosObject.removeItem(COSName.METADATA)
            }
        }
    }

    // ------------------------------------------------------------ flatten

    private fun flattenPdf(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourceFile = requirePdfFile(args.str("source"))
        val targetPath = args.str("target")
        val target = File(targetPath)
        ensureTargetNotSource(target, sourceFile)
        val password = args.password()
        val annotations = args.optBool("annotations", true)
        val forms = args.optBool("forms", true)
        val removeAnnotations = args.optBool("removeAnnotations", false)
        val flattenAnnotations = annotations && !removeAnnotations
        if (!flattenAnnotations && !forms && !removeAnnotations) {
            throw IllegalArgumentException(
                "Не выбрано действие: включите объединение аннотаций/форм или удаление аннотаций",
            )
        }
        checkCancelFlag(cancel)
        val doc = loadDocument(sourceFile, password)
        try {
            doc.setAllSecurityToBeRemoved(true)
            for (page in doc.pages) {
                checkCancelFlag(cancel)
                if (removeAnnotations) {
                    deleteNonWidgetAnnotations(page, cancel)
                } else if (flattenAnnotations) {
                    flattenPageAnnotations(doc, page, cancel)
                }
            }
            if (forms) flattenFormFields(doc, cancel)
            checkCancelFlag(cancel)
            saveDocument(doc, target)
        } finally {
            doc.close()
        }
        return targetPath
    }

    private fun deleteNonWidgetAnnotations(
        page: PDPage,
        cancel: AtomicBoolean?,
    ) {
        val annotations = page.annotations
        if (annotations.isEmpty()) return
        val kept = ArrayList<PDAnnotation>(annotations.size)
        var changed = false
        for (annotation in annotations) {
            checkCancelFlag(cancel)
            if (annotation is PDAnnotationWidget) kept.add(annotation) else changed = true
        }
        if (changed) page.setAnnotations(kept)
    }

    private fun flattenPageAnnotations(
        doc: PDDocument,
        page: PDPage,
        cancel: AtomicBoolean?,
    ) {
        val annotations = page.annotations
        if (annotations.isEmpty()) return
        val remaining = ArrayList<PDAnnotation>(annotations.size)
        var contentStream: PDPageContentStream? = null
        try {
            for (annotation in annotations) {
                checkCancelFlag(cancel)
                if (annotation is PDAnnotationWidget) {
                    remaining.add(annotation)
                    continue
                }
                if (annotation.subtype == "Popup") continue
                var appearance = safeNormalAppearanceStream(annotation)
                if (appearance == null) {
                    try {
                        annotation.constructAppearances(doc)
                    } catch (error: Exception) {
                        Log.w(TAG, "Не удалось построить внешний вид аннотации: ${error.message}")
                    }
                    appearance = safeNormalAppearanceStream(annotation)
                }
                if (appearance == null) continue
                val bounds = transformedAppearanceBounds(appearance)
                val rect = annotation.rectangle
                if (bounds == null || rect == null || rect.width <= 0f || rect.height <= 0f) {
                    continue
                }
                try {
                    val stream =
                        contentStream
                            ?: PDPageContentStream(
                                doc,
                                page,
                                PDPageContentStream.AppendMode.APPEND,
                                true,
                                true,
                            ).also { contentStream = it }
                    val form = PDFormXObject(appearance.cosObject)
                    stream.saveGraphicsState()
                    stream.transform(annotationAppearanceMatrix(rect, bounds))
                    stream.drawForm(form)
                    stream.restoreGraphicsState()
                } catch (error: IOException) {
                    throw PdfEngineException(
                        "Не удалось объединить аннотацию PDF: ${error.message ?: "ошибка PDFBox"}",
                        error,
                    )
                }
            }
        } finally {
            if (contentStream != null) {
                try {
                    contentStream.close()
                } catch (error: IOException) {
                    Log.w(TAG, "Не удалось закрыть поток содержимого страницы: ${error.message}")
                }
            }
        }
        page.setAnnotations(remaining)
    }

    private fun safeNormalAppearanceStream(annotation: PDAnnotation): PDAppearanceStream? =
        try {
            annotation.normalAppearanceStream
        } catch (error: Exception) {
            Log.w(TAG, "Внешний вид аннотации недоступен: ${error.message}")
            null
        }

    private fun transformedAppearanceBounds(appearance: PDAppearanceStream): AppearanceBounds? {
        val bbox = appearance.getBBox() ?: return null
        val matrix = appearance.matrix
        val a = matrix?.scaleX ?: 1f
        val b = matrix?.shearY ?: 0f
        val c = matrix?.shearX ?: 0f
        val d = matrix?.scaleY ?: 1f
        val e = matrix?.translateX ?: 0f
        val f = matrix?.translateY ?: 0f
        val xs = floatArrayOf(bbox.lowerLeftX, bbox.upperRightX, bbox.lowerLeftX, bbox.upperRightX)
        val ys = floatArrayOf(bbox.lowerLeftY, bbox.lowerLeftY, bbox.upperRightY, bbox.upperRightY)
        var minX = Float.MAX_VALUE
        var minY = Float.MAX_VALUE
        var maxX = -Float.MAX_VALUE
        var maxY = -Float.MAX_VALUE
        for (index in 0 until 4) {
            val x = xs[index] * a + ys[index] * c + e
            val y = xs[index] * b + ys[index] * d + f
            if (x < minX) minX = x
            if (x > maxX) maxX = x
            if (y < minY) minY = y
            if (y > maxY) maxY = y
        }
        val width = maxX - minX
        val height = maxY - minY
        if (!(width > 0f) || !(height > 0f) || !width.isFinite() || !height.isFinite()) return null
        return AppearanceBounds(minX, minY, width, height)
    }

    private fun annotationAppearanceMatrix(
        rect: PDRectangle,
        bounds: AppearanceBounds,
    ): PdfMatrix {
        val matrix = PdfMatrix()
        matrix.translate(rect.lowerLeftX, rect.lowerLeftY)
        matrix.scale(rect.width / bounds.width, rect.height / bounds.height)
        matrix.translate(-bounds.left, -bounds.bottom)
        return matrix
    }

    private fun flattenFormFields(
        doc: PDDocument,
        cancel: AtomicBoolean?,
    ) {
        val form = doc.documentCatalog.acroForm ?: return
        if (form.xfaIsDynamic()) {
            throw UnsupportedPdfFeatureException(
                "Динамические XFA-формы не поддерживаются объединением (flatten)",
            )
        }
        val fields = form.fieldTree.toList()
        if (fields.isEmpty()) {
            doc.documentCatalog.acroForm = null
            return
        }
        for (field in fields) {
            checkCancelFlag(cancel)
            try {
                form.refreshAppearances(listOf(field))
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось обновить внешний вид поля формы: ${error.message}")
            }
        }
        checkCancelFlag(cancel)
        try {
            form.flatten(fields, false)
        } catch (error: IOException) {
            throw PdfEngineException(
                "Не удалось объединить поля формы PDF: ${error.message ?: "ошибка PDFBox"}",
                error,
            )
        }
        if (form.fields.isEmpty()) {
            doc.documentCatalog.acroForm = null
        }
    }

    // -------------------------------------------------- resource extraction

    /**
     * Извлекает внедрённые изображения PDF в [outDir] (имена `image-0001.jpg|png`).
     *
     * Обход страниц и вложенных Form XObject, дедупликация по ссылке на
     * поток. Изображения с фильтром `DCTDecode` сохраняются байт-в-байт как
     * JPEG; остальные декодируются через `PDImageXObject.image` и пишутся в
     * PNG. ImageMask и SMask не извлекаются; JPX/JPEG2000 пропускается
     * (известное ограничение PDFBox-Android), при отсутствии других
     * изображений возвращается понятная ошибка UNSUPPORTED.
     */
    private fun extractImages(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): List<String> {
        val sourceFile = requirePdfFile(args.str("path"))
        val outDir = File(args.str("outDir"))
        if (outDir.exists() && !outDir.isDirectory) {
            throw IllegalArgumentException("Каталог для изображений указывает на файл: ${outDir.name}")
        }
        if (!outDir.exists() && !outDir.mkdirs() && !outDir.isDirectory) {
            throw IOException("Не удалось создать каталог для изображений: ${outDir.name}")
        }
        val outRoot = canonicalPath(outDir)
        val password = args.password()
        checkCancelFlag(cancel)
        val doc = loadDocument(sourceFile, password)
        try {
            val images = mutableListOf<PDImageXObject>()
            val visitedResources = Collections.newSetFromMap(IdentityHashMap<COSBase, Boolean>())
            for (page in doc.pages) {
                checkCancelFlag(cancel)
                collectImageXObjects(page.resources, images, visitedResources)
            }
            val seenStreams = Collections.newSetFromMap(IdentityHashMap<COSStream, Boolean>())
            val names = ArrayList<String>()
            var totalBytes = 0L
            var jpxSkipped = 0
            var nextNumber = 1
            for (image in images) {
                checkCancelFlag(cancel)
                val stream = image.cosObject
                if (!seenStreams.add(stream)) continue
                if (image.isStencil || stream.getBoolean(COSName.IMAGE_MASK, false)) continue
                val filterNames = imageFilterNames(stream)
                if (filterNames.any { it.equals("JPXDecode", ignoreCase = true) }) {
                    jpxSkipped++
                    Log.w(TAG, "Изображение JPX/JPEG2000 пропущено: формат не поддерживается на Android")
                    continue
                }
                if (names.size >= MAX_EXTRACT_IMAGES) {
                    Log.w(TAG, "Достигнут лимит извлекаемых изображений ($MAX_EXTRACT_IMAGES)")
                    break
                }
                val jpeg =
                    filterNames.size == 1 &&
                        (
                            filterNames[0].equals("DCTDecode", ignoreCase = true) ||
                                filterNames[0].equals("DCT", ignoreCase = true)
                        )
                val suffix = if (jpeg) "jpg" else "png"
                val fileName = "image-${nextNumber.toString().padStart(4, '0')}.$suffix"
                val target = File(outDir, fileName)
                val canonicalTarget = canonicalPath(target)
                if (!canonicalTarget.startsWith(outRoot + File.separator)) {
                    throw IllegalArgumentException("Недопустимый путь изображения: $fileName")
                }
                if (target.exists()) target.delete()
                var written = 0L
                try {
                    if (jpeg) {
                        stream.createRawInputStream().use { input ->
                            written = copyStreamLimited(input, target, cancel, MAX_EXTRACT_IMAGE_BYTES)
                        }
                    } else {
                        val width = image.width
                        val height = image.height
                        if (width <= 0 || height <= 0) continue
                        if (width.toLong() * height.toLong() > MAX_EXTRACT_IMAGE_PIXELS) {
                            Log.w(TAG, "Изображение $width×$height превышает лимит пикселей — пропущено")
                            continue
                        }
                        val bitmap =
                            try {
                                image.image
                            } catch (error: Exception) {
                                Log.w(
                                    TAG,
                                    "Не удалось декодировать изображение $width×$height: ${error.message}",
                                )
                                null
                            } ?: continue
                        try {
                            val ok =
                                FileOutputStream(target).use { output ->
                                    bitmap.compress(Bitmap.CompressFormat.PNG, 100, output)
                                }
                            if (!ok) throw IOException("Не удалось сохранить PNG: $fileName")
                            written = target.length()
                        } finally {
                            if (!bitmap.isRecycled) bitmap.recycle()
                        }
                    }
                } catch (error: CancelledByTokenException) {
                    target.delete()
                    throw error
                } catch (error: PdfEngineException) {
                    target.delete()
                    Log.w(TAG, "Изображение $fileName пропущено: ${error.message}")
                    continue
                } catch (error: IOException) {
                    target.delete()
                    Log.w(TAG, "Изображение $fileName пропущено: ${error.message}")
                    continue
                } catch (error: Exception) {
                    target.delete()
                    Log.w(TAG, "Изображение $fileName пропущено: ${error.message ?: error.javaClass.simpleName}")
                    continue
                }
                if (written <= 0L) {
                    target.delete()
                    continue
                }
                if (written > MAX_EXTRACT_IMAGE_BYTES || totalBytes + written > MAX_EXTRACT_TOTAL_BYTES) {
                    target.delete()
                    Log.w(TAG, "Изображение $fileName превышает общий лимит размера — пропущено")
                    continue
                }
                totalBytes += written
                names.add(fileName)
                nextNumber++
            }
            if (names.isEmpty() && jpxSkipped > 0) {
                throw UnsupportedPdfFeatureException(
                    "В PDF найдены только изображения JPEG2000 (JPX), которые не поддерживаются на Android.",
                )
            }
            return names
        } finally {
            doc.close()
        }
    }

    private fun copyStreamLimited(
        input: InputStream,
        target: File,
        cancel: AtomicBoolean?,
        limit: Long,
    ): Long {
        val buffer = ByteArray(COPY_BUFFER_BYTES)
        var total = 0L
        FileOutputStream(target).use { output ->
            while (true) {
                checkCancelFlag(cancel)
                val read = input.read(buffer)
                if (read < 0) break
                if (read == 0) continue
                total += read
                if (total > limit) {
                    throw PdfEngineException(
                        "Размер изображения превышает лимит ${limit / (1024 * 1024)} МБ",
                    )
                }
                output.write(buffer, 0, read)
            }
        }
        return total
    }

    private fun listAttachments(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): List<String> {
        val sourceFile = requirePdfFile(args.str("path"))
        val password = args.password()
        checkCancelFlag(cancel)
        val doc = loadDocument(sourceFile, password)
        try {
            return collectAttachmentEntries(doc, cancel).map { it.key }
        } finally {
            doc.close()
        }
    }

    private fun extractAttachment(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): Int {
        val sourceFile = requirePdfFile(args.str("path"))
        val key = (args["key"] as? String)?.trim().orEmpty()
        if (key.isEmpty() || key.contains('\u0000')) {
            throw IllegalArgumentException("Некорректный ключ вложения PDF")
        }
        val target = File(args.str("target"))
        ensureTargetNotSource(target, sourceFile)
        if (target.isDirectory) {
            throw IllegalArgumentException("Целевой путь указывает на каталог: ${target.name}")
        }
        val maxBytes =
            (args["maxAttachmentBytes"] as? Number)?.toLong()?.takeIf { it > 0L }
                ?: DEFAULT_MAX_ATTACHMENT_BYTES
        val password = args.password()
        checkCancelFlag(cancel)
        val doc = loadDocument(sourceFile, password)
        try {
            val entries = collectAttachmentEntries(doc, cancel)
            val entry =
                entries.firstOrNull { it.key == key }
                    ?: entries.firstOrNull { attachmentFileName(it.specification) == key }
                    ?: throw PdfEngineException("Вложение «$key» не найдено в PDF")
            val embedded =
                embeddedFileFor(entry.specification)
                    ?: throw PdfEngineException("Вложение «$key» не содержит данных")
            val declaredSize =
                try {
                    embedded.size.toLong()
                } catch (error: Exception) {
                    0L
                }
            if (declaredSize > maxBytes) {
                throw PdfEngineException("Вложение «$key» превышает лимит $maxBytes байт")
            }
            target.parentFile?.mkdirs()
            var copied = 0L
            try {
                embedded.createInputStream().use { input ->
                    FileOutputStream(target).use { output ->
                        val buffer = ByteArray(COPY_BUFFER_BYTES)
                        while (true) {
                            checkCancelFlag(cancel)
                            val read = input.read(buffer)
                            if (read < 0) break
                            if (read == 0) continue
                            copied += read
                            if (copied > maxBytes) {
                                throw PdfEngineException("Вложение «$key» превышает лимит $maxBytes байт")
                            }
                            if (copied > Int.MAX_VALUE) {
                                throw PdfEngineException(
                                    "Размер вложения «$key» превышает поддерживаемый предел",
                                )
                            }
                            output.write(buffer, 0, read)
                        }
                    }
                }
            } catch (error: Throwable) {
                target.delete()
                throw error
            }
            return copied.toInt()
        } finally {
            doc.close()
        }
    }

    private fun imageFilterNames(stream: COSStream): List<String> {
        val raw =
            try {
                stream.getDictionaryObject(COSName.FILTER)
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось прочитать фильтры изображения: ${error.message}")
                null
            } ?: return emptyList()
        return when (raw) {
            is COSName -> listOf(raw.name)
            is COSArray -> {
                val names = ArrayList<String>(raw.size())
                for (index in 0 until raw.size()) {
                    val item = raw.getObject(index)
                    if (item is COSName) names.add(item.name)
                }
                names
            }
            else -> emptyList()
        }
    }

    private fun collectAttachmentEntries(
        doc: PDDocument,
        cancel: AtomicBoolean?,
    ): List<AttachmentEntry> {
        val names = doc.documentCatalog.names ?: return emptyList()
        val root: PDEmbeddedFilesNameTreeNode = names.embeddedFiles ?: return emptyList()
        val raw = ArrayList<Pair<String, PDComplexFileSpecification>>()
        val visited = Collections.newSetFromMap(IdentityHashMap<COSBase, Boolean>())

        fun walk(
            node: PDNameTreeNode<PDComplexFileSpecification>,
            depth: Int,
        ) {
            if (depth > MAX_ATTACHMENT_TREE_DEPTH) return
            if (!visited.add(node.cosObject)) return
            checkCancelFlag(cancel)
            val direct =
                try {
                    node.names
                } catch (error: IOException) {
                    Log.w(TAG, "Не удалось прочитать имена вложений: ${error.message}")
                    null
                }
            if (direct != null) {
                for ((name, spec) in direct) {
                    raw.add(name to spec)
                }
            }
            val kids =
                try {
                    node.kids
                } catch (error: IOException) {
                    Log.w(TAG, "Не удалось прочитать дочерние узлы вложений: ${error.message}")
                    null
                }
            if (kids != null) {
                for (kid in kids) walk(kid, depth + 1)
            }
        }
        walk(root, 0)
        val result = ArrayList<AttachmentEntry>(raw.size)
        val seen = HashSet<String>()
        for ((rawKey, spec) in raw) {
            val explicitKey = rawKey.trim()
            val fileName = attachmentFileName(spec)?.trim().orEmpty()
            val key = explicitKey.ifEmpty { fileName }
            if (key.isEmpty() || key.contains('\u0000')) continue
            if (!seen.add(key)) continue
            result.add(AttachmentEntry(key, spec))
        }
        return result
    }

    private fun attachmentFileName(spec: PDComplexFileSpecification): String? {
        val candidates =
            listOf(
                runCatching { spec.getFileUnicode() }.getOrNull(),
                runCatching { spec.getFilename() }.getOrNull(),
                runCatching { spec.getFile() }.getOrNull(),
            )
        return candidates.firstOrNull { !it.isNullOrBlank() }
    }

    private fun embeddedFileFor(spec: PDComplexFileSpecification): PDEmbeddedFile? {
        val candidates =
            listOf(
                runCatching { spec.getEmbeddedFileUnicode() }.getOrNull(),
                runCatching { spec.getEmbeddedFile() }.getOrNull(),
                runCatching { spec.getEmbeddedFileDos() }.getOrNull(),
                runCatching { spec.getEmbeddedFileMac() }.getOrNull(),
                runCatching { spec.getEmbeddedFileUnix() }.getOrNull(),
            )
        return candidates.firstOrNull { it != null }
    }

    // ------------------------------------------------------------ document helpers

    private fun loadDocument(
        file: File,
        password: String?,
    ): PDDocument =
        try {
            PDDocument.load(file, password ?: "")
        } catch (error: InvalidPasswordException) {
            throw PdfPasswordRequiredException("PDF защищён паролем: требуется корректный пароль")
        }

    private fun saveDocument(
        doc: PDDocument,
        target: File,
    ) {
        target.parentFile?.mkdirs()
        if (target.isDirectory) {
            throw IllegalArgumentException("Целевой путь указывает на каталог: ${target.name}")
        }
        doc.save(target)
    }

    private fun requirePdfFile(
        path: String,
        label: String = "PDF-файл",
    ): File {
        val file = File(path)
        if (!file.isFile) throw IllegalArgumentException("$label не найден: ${file.name}")
        return file
    }

    private fun ensureTargetNotSource(
        target: File,
        vararg sources: File,
    ) {
        val targetPath = canonicalPath(target)
        for (source in sources) {
            if (canonicalPath(source) == targetPath) {
                throw IllegalArgumentException(
                    "Целевой файл совпадает с исходным — перезапись исходников запрещена",
                )
            }
        }
    }

    private fun canonicalPath(file: File): String =
        try {
            file.canonicalPath
        } catch (error: IOException) {
            Log.w(TAG, "Не удалось канонизировать путь ${file.name}: ${error.message}")
            file.absolutePath
        }

    private fun ensureImportedResources(
        imported: PDPage,
        sourcePage: PDPage,
    ) {
        if (!imported.cosObject.containsKey(COSName.RESOURCES)) {
            val resources = sourcePage.resources
            if (resources != null) imported.resources = resources
        }
    }

    private fun pageGeometry(page: PDPage): PageGeometry {
        val media = page.mediaBox.toPdfBox()
        val cropBase = PDPageTree.getInheritableAttribute(page.cosObject, COSName.CROP_BOX)
        val crop = if (cropBase is COSArray) page.cropBox.toPdfBox() else null
        val effective = PdfGeometryMath.effectiveBox(media, crop)
        val rotation = PdfGeometryMath.normalizeRotation(page.rotation)
        val size = PdfGeometryMath.displaySize(effective, rotation)
        return PageGeometry(media, crop, effective, rotation, size.width, size.height)
    }

    private fun PDRectangle.toPdfBox(): PdfBox {
        val x0 = min(lowerLeftX, upperRightX).toDouble()
        val y0 = min(lowerLeftY, upperRightY).toDouble()
        val x1 = max(lowerLeftX, upperRightX).toDouble()
        val y1 = max(lowerLeftY, upperRightY).toDouble()
        return PdfBox(x0, y0, x1, y1)
    }

    private fun Map<*, *>.str(key: String): String =
        (this[key] as? String)?.takeIf { it.isNotBlank() }
            ?: throw IllegalArgumentException("Не передан параметр $key")

    private fun Map<*, *>.optStr(key: String): String? = (this[key] as? String)?.takeIf { it.isNotBlank() }

    private fun Map<*, *>.optInt(key: String): Int? = (this[key] as? Number)?.toInt()

    private fun Map<*, *>.optBool(
        key: String,
        default: Boolean,
    ): Boolean = this[key] as? Boolean ?: default

    private fun Map<*, *>.password(): String? = (this["password"] as? String)?.takeIf { it.isNotEmpty() }
}

// ---------------------------------------------------------------- file-level types

private class CancelledByTokenException : RuntimeException("Операция отменена")

private class PdfPasswordRequiredException(
    message: String,
) : RuntimeException(message)

private class PdfEngineException(
    message: String,
    cause: Throwable? = null,
) : RuntimeException(message, cause)

private class UnsupportedPdfFeatureException(
    message: String,
) : RuntimeException(message)

private class FontsNotEmbeddedException(
    message: String,
) : RuntimeException(message)

private fun checkCancelFlag(cancel: AtomicBoolean?) {
    if (cancel?.get() == true) throw CancelledByTokenException()
}

private data class PageGeometry(
    val mediaBox: PdfBox,
    val cropBox: PdfBox?,
    val effectiveBox: PdfBox,
    val rotation: Int,
    val displayWidth: Double,
    val displayHeight: Double,
)

private data class AppearanceBounds(
    val left: Float,
    val bottom: Float,
    val width: Float,
    val height: Float,
)

private data class AttachmentEntry(
    val key: String,
    val specification: PDComplexFileSpecification,
)

private data class RedactionRegion(
    val pageIndex: Int,
    val left: Double,
    val top: Double,
    val right: Double,
    val bottom: Double,
    val fillArgb: Int,
)

private enum class XmpValueKind {
    TEXT,
    ALT,
    SEQ,
}

private data class XmpProperty(
    val prefix: String,
    val namespaceUri: String,
    val localName: String,
    val kind: XmpValueKind,
)

private data class FormFieldEntry(
    val name: String,
    val type: String,
    val value: String?,
    val pageIndex: Int?,
    val rect: List<Double>?,
    val options: List<String>,
    val readOnly: Boolean,
) {
    val rectTop: Double get() = rect?.getOrNull(1) ?: 0.0
}

private data class StructuredLine(
    val text: String,
    val x: Double,
    val y: Double,
    val width: Double,
    val height: Double,
    val fontSize: Double?,
)

private sealed class PlanOp {
    data class Source(
        val sourceIndex: Int,
        val finalRotation: Int,
        val cropPdf: PdfBox?,
        val normalizeWidth: Double?,
        val normalizeHeight: Double?,
        val effectiveBox: PdfBox,
    ) : PlanOp()

    data class Blank(
        val width: Double,
        val height: Double,
        val background: String,
        val rotation: Int,
    ) : PlanOp()
}

private class CancellableTextStripper(
    private val cancel: AtomicBoolean?,
) : PDFTextStripper() {
    override fun processPage(page: PDPage) {
        checkCancelFlag(cancel)
        super.processPage(page)
        checkCancelFlag(cancel)
    }
}

private class StructuredTextStripper(
    private val cancel: AtomicBoolean?,
) : PDFTextStripper() {
    private var pageRotation: Int = 0
    private var pageWidth: Double = 0.0
    private var pageHeight: Double = 0.0
    private var lines = mutableListOf<StructuredLine>()
    private val lineText = StringBuilder()
    private val linePositions = mutableListOf<TextPosition>()

    fun preparePage(geometry: PageGeometry) {
        pageRotation = geometry.rotation
        pageWidth = geometry.effectiveBox.width
        pageHeight = geometry.effectiveBox.height
        lines = mutableListOf()
        lineText.setLength(0)
        linePositions.clear()
    }

    fun takeLines(): List<StructuredLine> {
        finishLine()
        return lines
    }

    // PDFTextStripper вызывает writeString для каждого слова строки; слова
    // накапливаются до writeLineSeparator/writeParagraphEnd и собираются в строку.
    override fun writeString(
        text: String,
        textPositions: MutableList<TextPosition>,
    ) {
        checkCancelFlag(cancel)
        if (textPositions.isNotEmpty()) {
            lineText.append(text)
            linePositions.addAll(textPositions)
        }
    }

    override fun writeWordSeparator() {
        if (linePositions.isNotEmpty()) lineText.append(' ')
    }

    override fun writeLineSeparator() {
        finishLine()
    }

    override fun writeParagraphEnd() {
        finishLine()
        super.writeParagraphEnd()
    }

    override fun writePageEnd() {
        finishLine()
        super.writePageEnd()
    }

    private fun finishLine() {
        if (linePositions.isEmpty()) {
            lineText.setLength(0)
            return
        }
        val trimmed = lineText.toString().trim()
        if (trimmed.isEmpty()) {
            lineText.setLength(0)
            linePositions.clear()
            return
        }
        val box = PdfBox(0.0, 0.0, pageWidth, pageHeight)
        var left = Double.MAX_VALUE
        var right = -Double.MAX_VALUE
        var top = Double.MAX_VALUE
        var bottom = -Double.MAX_VALUE
        var fontSizeSum = 0.0
        var fontSizeCount = 0
        for (position in linePositions) {
            val matrix = position.textMatrix
            val display =
                PdfGeometryMath.pdfPointToDisplay(
                    PdfPoint(matrix.translateX.toDouble(), matrix.translateY.toDouble()),
                    box,
                    pageRotation,
                )
            val glyphWidth = position.width.toDouble()
            val glyphHeight = position.height.toDouble()
            val glyphTop = display.y - glyphHeight
            left = min(left, display.x)
            right = max(right, display.x + glyphWidth)
            top = min(top, glyphTop)
            bottom = max(bottom, display.y)
            val displayedFontSize = position.fontSize * abs(position.yScale)
            if (displayedFontSize.isFinite() && displayedFontSize > 0f) {
                fontSizeSum += displayedFontSize.toDouble()
                fontSizeCount++
            }
        }
        if (left != Double.MAX_VALUE) {
            val width = max(0.0, right - left)
            val height = max(0.0, bottom - top)
            val fontSize =
                if (fontSizeCount > 0) {
                    fontSizeSum / fontSizeCount
                } else {
                    height.takeIf { it > 0.0 }
                }
            lines.add(StructuredLine(trimmed, left, top, width, height, fontSize))
        }
        lineText.setLength(0)
        linePositions.clear()
    }
}

/**
 * Сканер размещения изображений на странице: перехватывает `Do` для картинок
 * и запоминает максимальный отображаемый размер (в пунктах) каждого XObject,
 * чтобы оценить эффективное DPI при сжатии.
 */
private class ImageUsageScanner(
    page: PDPage,
) : PDFGraphicsStreamEngine(page) {
    val drawnSizes: IdentityHashMap<COSStream, DoubleArray> = IdentityHashMap()

    override fun drawImage(pdImage: PDImage) {
        val stream = pdImage.cosObject as? COSStream ?: return
        val ctm = graphicsState.currentTransformationMatrix
        val p0 = ctm.transformPoint(0f, 0f)
        val p1 = ctm.transformPoint(1f, 0f)
        val p2 = ctm.transformPoint(1f, 1f)
        val p3 = ctm.transformPoint(0f, 1f)
        val minX = minOf(p0.x, p1.x, p2.x, p3.x)
        val maxX = maxOf(p0.x, p1.x, p2.x, p3.x)
        val minY = minOf(p0.y, p1.y, p2.y, p3.y)
        val maxY = maxOf(p0.y, p1.y, p2.y, p3.y)
        val width = (maxX - minX).toDouble()
        val height = (maxY - minY).toDouble()
        if (width <= 0.0 || height <= 0.0) return
        val existing = drawnSizes[stream]
        if (existing == null) {
            drawnSizes[stream] = doubleArrayOf(width, height)
        } else {
            existing[0] = max(existing[0], width)
            existing[1] = max(existing[1], height)
        }
    }

    override fun appendRectangle(
        p0: PointF,
        p1: PointF,
        p2: PointF,
        p3: PointF,
    ) = Unit

    override fun clip(windingRule: Path.FillType) = Unit

    override fun moveTo(
        x: Float,
        y: Float,
    ) = Unit

    override fun lineTo(
        x: Float,
        y: Float,
    ) = Unit

    override fun curveTo(
        x1: Float,
        y1: Float,
        x2: Float,
        y2: Float,
        x3: Float,
        y3: Float,
    ) = Unit

    override fun getCurrentPoint(): PointF = PointF(0f, 0f)

    override fun closePath() = Unit

    override fun endPath() = Unit

    override fun strokePath() = Unit

    override fun fillPath(windingRule: Path.FillType) = Unit

    override fun fillAndStrokePath(windingRule: Path.FillType) = Unit

    override fun shadingFill(shadingName: COSName) = Unit
}

/** Оверлей с масштабированием и центрированием первой страницы оверлея на странице основы. */
internal class ScaledOverlay : Overlay() {
    public override fun calculateAffineTransform(
        page: PDPage,
        overlayMediaBox: PDRectangle,
    ): AffineTransform {
        val transform = AffineTransform()
        val pageBox = page.mediaBox
        val fit =
            PdfGeometryMath.overlayFit(
                pageBox.width.toDouble(),
                pageBox.height.toDouble(),
                overlayMediaBox.width.toDouble(),
                overlayMediaBox.height.toDouble(),
            )
        transform.translate(fit.translateX, fit.translateY)
        transform.scale(fit.scale, fit.scale)
        return transform
    }
}
