package com.thodstein.omniforge.ocr

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtException
import ai.onnxruntime.OrtSession
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.util.Log
import androidx.exifinterface.media.ExifInterface
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.nio.channels.ClosedByInterruptException
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max
import kotlin.math.roundToInt

/** Параметры распознавания (`recognize` MethodChannel `com.thodstein.omniforge/ocr`). */
data class OcrOptions(
    val language: OcrLanguage = OcrLanguage.CYRILLIC,
    val maxSideLen: Int = OcrPreprocessMath.DEFAULT_MAX_SIDE_LEN,
    val numThread: Int = OcrPreprocessMath.DEFAULT_NUM_THREADS_CAP,
    val doAngle: Boolean = false,
    val boxThresh: Double = OcrPreprocessMath.DEFAULT_BOX_THRESH,
    val boxScoreThresh: Double = OcrPreprocessMath.DEFAULT_BOX_SCORE_THRESH,
    val unclipRatio: Double = OcrPreprocessMath.DEFAULT_UNCLIP_RATIO,
    val customModelPath: String? = null,
    val customKeysPath: String? = null,
)

/**
 * Нативный OCR-пайплайн Android на ONNX Runtime (PP-OCRv4 DBNet + классификатор 0°/180° +
 * rec-модели cyrillic PP-OCRv3 / en PP-OCRv4):
 * декодирование с EXIF → детекция DBNet (препроцессинг BGR/ImageNet, постобработка pure Kotlin) →
 * перспективная вырезка строк → (опционально) классификатор → CTC-распознавание →
 * координаты исходного изображения.
 */
class OcrPipeline(
    private val store: OcrModelStore,
) : AutoCloseable {
    private companion object {
        const val TAG = "OmniForgeOcr"
    }

    private val engine = OcrEngine(store)

    private data class DecodedImage(
        val bitmap: Bitmap,
        val originalWidth: Int,
        val originalHeight: Int,
    )

    private data class DetectionOutput(
        val probabilities: FloatArray,
        val width: Int,
        val height: Int,
    )

    private data class TensorRunResult(
        val values: FloatArray,
        val shape: LongArray,
    )

    fun recognize(
        path: String,
        options: OcrOptions,
        cancel: AtomicBoolean?,
    ): OcrResult {
        val startedAt = System.nanoTime()
        checkOcrCancel(cancel)
        validateImagePath(path)
        val manifest = store.manifest
        val detFile: File
        val recFile: File
        val clsFile: File?
        val tokens: List<String>
        if (options.language == OcrLanguage.CUSTOM) {
            val modelPath = options.customModelPath?.trim().orEmpty()
            val keysPath = options.customKeysPath?.trim().orEmpty()
            if (modelPath.isEmpty() || keysPath.isEmpty()) {
                throw OcrBadArgsException(
                    "Для пользовательской OCR-модели нужны customModel и customKeys",
                )
            }
            recFile = File(modelPath)
            val keysFile = File(keysPath)
            if (!recFile.isFile || recFile.length() <= 0L) {
                throw OcrModelsMissingException(
                    "Файл пользовательской OCR-модели не найден или пуст: ${recFile.name}",
                )
            }
            if (!keysFile.isFile || keysFile.length() <= 0L) {
                throw OcrModelsMissingException(
                    "Файл словаря пользовательской OCR-модели не найден или пуст: ${keysFile.name}",
                )
            }
            detFile = store.ensureLocalFile(manifest.detectionModel, cancel)
            clsFile =
                if (options.doAngle) {
                    store.ensureLocalFile(manifest.classifierModel, cancel)
                } else {
                    null
                }
            tokens = store.loadDictionaryFile(keysFile, cancel)
        } else {
            val spec = manifest.languageSpec(options.language)
            val files = store.ensureRequiredFiles(options.language, options.doAngle, cancel)
            detFile =
                files[manifest.detectionModel]
                    ?: throw OcrModelsMissingException(
                        "Не найден детектор OCR ${manifest.detectionModel}",
                    )
            recFile =
                files[spec.model]
                    ?: throw OcrModelsMissingException(
                        "Не найдена модель распознавания ${spec.model}",
                    )
            if (spec.dictionary !in files) {
                throw OcrModelsMissingException(
                    "Не найден словарь распознавания ${spec.dictionary}",
                )
            }
            clsFile =
                if (options.doAngle) {
                    files[manifest.classifierModel]
                        ?: throw OcrModelsMissingException(
                            "Не найден классификатор ориентации ${manifest.classifierModel}",
                        )
                } else {
                    null
                }
            tokens = store.loadDictionary(spec.dictionary, cancel)
        }
        val decoded = decodeImage(path, cancel)
        try {
            val working = decoded.bitmap
            val detSession = engine.detSession(detFile, options.numThread, cancel)
            val recSession = engine.recSession(options.language, recFile, options.numThread, cancel)
            val clsSession =
                if (clsFile != null) {
                    engine.clsSession(clsFile, options.numThread, cancel)
                } else {
                    null
                }
            checkOcrCancel(cancel)
            val detection = runDetection(working, detSession, options, cancel)
            checkOcrCancel(cancel)
            val probabilityBoxes =
                OcrGeometry.extractDetections(
                    probabilities = detection.probabilities,
                    width = detection.width,
                    height = detection.height,
                    boxThresh = options.boxThresh,
                    boxScoreThresh = options.boxScoreThresh,
                    unclipRatio = options.unclipRatio,
                )
            if (probabilityBoxes.isEmpty()) {
                return OcrResult(
                    width = decoded.originalWidth,
                    height = decoded.originalHeight,
                    durationMs = elapsedMs(startedAt),
                    blocks = emptyList(),
                )
            }
            val scaleToWorkingX = working.width.toDouble() / detection.width.toDouble()
            val scaleToWorkingY = working.height.toDouble() / detection.height.toDouble()
            val workingDetections =
                probabilityBoxes.map { box ->
                    DetBox(
                        quad = OcrGeometry.transformQuad(box.quad, scaleToWorkingX, scaleToWorkingY),
                        score = box.score,
                    )
                }
            val workingBlocks =
                recognizeLines(
                    working = working,
                    detections = workingDetections,
                    recSession = recSession,
                    clsSession = clsSession,
                    tokens = tokens,
                    cancel = cancel,
                )
            checkOcrCancel(cancel)
            val sorted = OcrGeometry.sortByReadingOrder(workingBlocks) { it.box }
            val scaleToOriginalX = decoded.originalWidth.toDouble() / working.width.toDouble()
            val scaleToOriginalY = decoded.originalHeight.toDouble() / working.height.toDouble()
            val maxX = decoded.originalWidth.toDouble()
            val maxY = decoded.originalHeight.toDouble()
            val mapped =
                sorted.map { block ->
                    OcrBlock(
                        text = block.text,
                        score = block.score,
                        box =
                            OcrGeometry.transformQuad(
                                quad = block.box,
                                scaleX = scaleToOriginalX,
                                scaleY = scaleToOriginalY,
                                clampWidth = maxX,
                                clampHeight = maxY,
                            ),
                    )
                }
            return OcrResult(
                width = decoded.originalWidth,
                height = decoded.originalHeight,
                durationMs = elapsedMs(startedAt),
                blocks = mapped,
            )
        } finally {
            if (!decoded.bitmap.isRecycled) decoded.bitmap.recycle()
        }
    }

    override fun close() {
        try {
            engine.close()
        } catch (error: Exception) {
            Log.w(TAG, "Ошибка закрытия OCR-движка: ${error.message}")
        }
    }

    // ------------------------------------------------------------ декодирование

    private fun validateImagePath(path: String) {
        if (path.isBlank()) throw OcrBadArgsException("Не передан путь к изображению")
        val file = File(path)
        if (!file.isAbsolute) {
            throw OcrBadArgsException("Путь к изображению должен быть абсолютным")
        }
        if (!file.isFile) {
            throw OcrBadArgsException("Файл изображения не найден: ${file.name.ifBlank { file.path }}")
        }
    }

    /**
     * Декодирует изображение с учётом EXIF-ориентации и ограничения рабочего растра
     * (inSampleSize + максимум стороны 4096 пикс). [DecodedImage.originalWidth/Height] —
     * размеры исходного изображения в отображаемой ориентации (для пересчёта координат).
     */
    private fun decodeImage(
        path: String,
        cancel: AtomicBoolean?,
    ): DecodedImage {
        checkOcrCancel(cancel)
        val file = File(path)
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        val rawWidth = bounds.outWidth
        val rawHeight = bounds.outHeight
        if (rawWidth <= 0 || rawHeight <= 0) {
            throw OcrEngineException(
                "Не удалось декодировать изображение: неподдерживаемый или повреждённый формат",
            )
        }
        val orientation = readExifOrientation(file)
        val sampleSize =
            OcrPreprocessMath.computeInSampleSize(
                rawWidth = rawWidth,
                rawHeight = rawHeight,
                maxSide = OcrPreprocessMath.MAX_WORKING_SIDE,
            )
        val decodeOptions =
            BitmapFactory.Options().apply {
                inSampleSize = sampleSize
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
        checkOcrCancel(cancel)
        var bitmap =
            try {
                BitmapFactory.decodeFile(file.path, decodeOptions)
            } catch (error: OutOfMemoryError) {
                throw OcrEngineException("Недостаточно памяти для декодирования изображения", error)
            } catch (error: RuntimeException) {
                throw OcrEngineException(
                    "Не удалось декодировать изображение: ${error.message ?: error.javaClass.simpleName}",
                    error,
                )
            } ?: throw OcrEngineException("Не удалось декодировать изображение")
        try {
            checkOcrCancel(cancel)
            val longest = max(bitmap.width, bitmap.height)
            if (longest > OcrPreprocessMath.MAX_WORKING_SIDE) {
                val scale = OcrPreprocessMath.MAX_WORKING_SIDE.toFloat() / longest.toFloat()
                val targetWidth = max(1, (bitmap.width * scale).roundToInt())
                val targetHeight = max(1, (bitmap.height * scale).roundToInt())
                val scaled =
                    try {
                        Bitmap.createScaledBitmap(bitmap, targetWidth, targetHeight, true)
                    } catch (error: OutOfMemoryError) {
                        throw OcrEngineException("Недостаточно памяти для масштабирования изображения", error)
                    }
                if (scaled !== bitmap) {
                    bitmap.recycle()
                    bitmap = scaled
                }
            }
            checkOcrCancel(cancel)
            bitmap = applyExifOrientation(bitmap, orientation, cancel)
            val swapped =
                orientation == ExifInterface.ORIENTATION_TRANSPOSE ||
                    orientation == ExifInterface.ORIENTATION_ROTATE_90 ||
                    orientation == ExifInterface.ORIENTATION_TRANSVERSE ||
                    orientation == ExifInterface.ORIENTATION_ROTATE_270
            val originalWidth = if (swapped) rawHeight else rawWidth
            val originalHeight = if (swapped) rawWidth else rawHeight
            return DecodedImage(bitmap, originalWidth, originalHeight)
        } catch (error: Throwable) {
            if (!bitmap.isRecycled) bitmap.recycle()
            throw error
        }
    }

    private fun readExifOrientation(file: File): Int =
        try {
            ExifInterface(file.absolutePath)
                .getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
        } catch (error: Exception) {
            Log.w(TAG, "Не удалось прочитать EXIF-ориентацию изображения: ${error.message}")
            ExifInterface.ORIENTATION_NORMAL
        }

    /** Поворачивает/отражает растр согласно EXIF; исходный bitmap переиспользуется или перерабатывается. */
    private fun applyExifOrientation(
        source: Bitmap,
        orientation: Int,
        cancel: AtomicBoolean?,
    ): Bitmap {
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.setScale(-1f, 1f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.setRotate(180f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> {
                matrix.setRotate(180f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.setRotate(90f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.setRotate(90f)
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.setRotate(-90f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.setRotate(-90f)
            else -> return source
        }
        checkOcrCancel(cancel)
        val transformed =
            try {
                Bitmap.createBitmap(source, 0, 0, source.width, source.height, matrix, true)
            } catch (error: OutOfMemoryError) {
                throw OcrEngineException("Недостаточно памяти для поворота изображения", error)
            } catch (error: IllegalArgumentException) {
                throw OcrEngineException("Не удалось применить EXIF-ориентацию: ${error.message}", error)
            }
        if (transformed !== source) source.recycle()
        return transformed
    }

    // ------------------------------------------------------------ детекция

    private fun runDetection(
        working: Bitmap,
        session: OrtSession,
        options: OcrOptions,
        cancel: AtomicBoolean?,
    ): DetectionOutput {
        val inputName = engine.inputName(session)
        val fixedSize = OcrPreprocessMath.detFixedSize(engine.inputShape(session))
        val plan = OcrPreprocessMath.detResizePlan(working.width, working.height, options.maxSideLen)
        val targetWidth = fixedSize?.width ?: plan.width
        val targetHeight = fixedSize?.height ?: plan.height
        val resized =
            if (working.width == targetWidth && working.height == targetHeight) {
                working
            } else {
                try {
                    Bitmap.createScaledBitmap(working, targetWidth, targetHeight, true)
                } catch (error: OutOfMemoryError) {
                    throw OcrEngineException("Недостаточно памяти для подготовки детектора OCR", error)
                }
            }
        try {
            val plane = targetWidth * targetHeight
            val input =
                ByteBuffer
                    .allocateDirect(3 * plane * Float.SIZE_BYTES)
                    .order(ByteOrder.nativeOrder())
                    .asFloatBuffer()
            val row = IntArray(targetWidth)
            for (y in 0 until targetHeight) {
                checkOcrCancel(cancel)
                resized.getPixels(row, 0, targetWidth, 0, y, targetWidth, 1)
                val rowOffset = y * targetWidth
                for (x in 0 until targetWidth) {
                    val pixel = row[x]
                    val red = (pixel shr 16) and 0xFF
                    val green = (pixel shr 8) and 0xFF
                    val blue = pixel and 0xFF
                    val index = rowOffset + x
                    // BGR + ImageNet-нормировка, как PaddleOCR DecodeImage(BGR) + NormalizeImage(det).
                    input.put(
                        index,
                        ((blue / 255.0 - OcrPreprocessMath.DET_MEAN_B) / OcrPreprocessMath.DET_STD_B)
                            .toFloat(),
                    )
                    input.put(
                        plane + index,
                        ((green / 255.0 - OcrPreprocessMath.DET_MEAN_G) / OcrPreprocessMath.DET_STD_G)
                            .toFloat(),
                    )
                    input.put(
                        2 * plane + index,
                        ((red / 255.0 - OcrPreprocessMath.DET_MEAN_R) / OcrPreprocessMath.DET_STD_R)
                            .toFloat(),
                    )
                }
            }
            checkOcrCancel(cancel)
            val shape = longArrayOf(1L, 3L, targetHeight.toLong(), targetWidth.toLong())
            val run = runTensorBuffer(session, inputName, input, shape, cancel)
            val outShape = run.shape
            if (outShape.size < 4) {
                throw OcrEngineException("Неожиданная размерность выхода детектора OCR: ${outShape.size}")
            }
            val outHeight = outShape[outShape.size - 2].toInt()
            val outWidth = outShape[outShape.size - 1].toInt()
            if (outHeight <= 0 || outWidth <= 0) {
                throw OcrEngineException("Некорректные пространственные размеры выхода детектора OCR")
            }
            val needed = outWidth * outHeight
            if (run.values.size < needed) {
                throw OcrEngineException("Выход детектора OCR меньше ожидаемого размера")
            }
            val probabilities = if (run.values.size == needed) run.values else run.values.copyOf(needed)
            // Выход детектора — узел Sigmoid (sigmoid_0.tmp_0), уже вероятности 0..1:
            // повторный sigmoid не применяем, порогование идёт напрямую по этим значениям.
            return DetectionOutput(probabilities, outWidth, outHeight)
        } finally {
            if (resized !== working && !resized.isRecycled) resized.recycle()
        }
    }

    // ------------------------------------------------------------ распознавание строк

    private fun recognizeLines(
        working: Bitmap,
        detections: List<DetBox>,
        recSession: OrtSession,
        clsSession: OrtSession?,
        tokens: List<String>,
        cancel: AtomicBoolean?,
    ): List<OcrBlock> {
        val recInputName = engine.inputName(recSession)
        val recShape = engine.inputShape(recSession)
        val fixedRecWidth = OcrPreprocessMath.recFixedWidth(recShape)
        val fixedRecHeight = OcrPreprocessMath.recFixedHeight(recShape)
        val clsInputName = clsSession?.let { engine.inputName(it) }
        val clsSize = clsSession?.let { OcrPreprocessMath.clsFixedSize(engine.inputShape(it)) }
        val blocks = ArrayList<OcrBlock>(detections.size)
        for (detection in detections) {
            checkOcrCancel(cancel)
            val quad = detection.quad
            val p0 = quad.points[0]
            val p1 = quad.points[1]
            val p2 = quad.points[2]
            val p3 = quad.points[3]
            val cropWidth = max(OcrGeometry.distance(p0, p1), OcrGeometry.distance(p3, p2))
            val cropHeight = max(OcrGeometry.distance(p0, p3), OcrGeometry.distance(p1, p2))
            if (cropWidth < OcrPreprocessMath.MIN_CROP_SIDE || cropHeight < OcrPreprocessMath.MIN_CROP_SIDE) {
                continue
            }
            val cropPlan =
                OcrPreprocessMath.recCropPlan(
                    cropWidth = cropWidth,
                    cropHeight = cropHeight,
                    fixedWidth = fixedRecWidth,
                    fixedHeight = fixedRecHeight,
                )
            // Для вертикальной строки поворачиваем порядок углов так, чтобы бокс после вырезки
            // оказался повёрнут на 90° против часовой стрелки (аналог np.rot90 в PaddleOCR).
            val sourceCorners =
                if (cropPlan.vertical) {
                    listOf(p1, p2, p3, p0)
                } else {
                    listOf(p0, p1, p2, p3)
                }
            var crop =
                rectifyCrop(working, sourceCorners, cropPlan.width, cropPlan.height) ?: continue
            try {
                checkOcrCancel(cancel)
                if (clsSession != null && clsInputName != null && clsSize != null) {
                    val clsBitmap =
                        try {
                            Bitmap.createScaledBitmap(crop, clsSize.width, clsSize.height, true)
                        } catch (error: OutOfMemoryError) {
                            throw OcrEngineException("Недостаточно памяти для классификатора OCR", error)
                        }
                    val rotate180 =
                        try {
                            val clsInput = prepareRecStyleInput(clsBitmap, cancel)
                            val clsRun =
                                runTensor(
                                    session = clsSession,
                                    inputName = clsInputName,
                                    input = clsInput,
                                    shape =
                                        longArrayOf(
                                            1L,
                                            3L,
                                            clsSize.height.toLong(),
                                            clsSize.width.toLong(),
                                        ),
                                    cancel = cancel,
                                )
                            if (clsRun.values.size < 2) {
                                throw OcrEngineException(
                                    "Классификатор ориентации вернул неожиданный выход (${clsRun.values.size})",
                                )
                            }
                            // Классы классификатора: 0 = 0°, 1 = 180°; поворачиваем при argmax == 1.
                            clsRun.values[1] > clsRun.values[0]
                        } finally {
                            if (clsBitmap !== crop && !clsBitmap.isRecycled) clsBitmap.recycle()
                        }
                    if (rotate180) {
                        val rotated =
                            try {
                                Bitmap.createBitmap(
                                    crop,
                                    0,
                                    0,
                                    crop.width,
                                    crop.height,
                                    Matrix().apply { postRotate(180f) },
                                    true,
                                )
                            } catch (error: OutOfMemoryError) {
                                throw OcrEngineException("Недостаточно памяти для поворота строки OCR", error)
                            }
                        if (rotated !== crop) {
                            crop.recycle()
                            crop = rotated
                        }
                    }
                }
                checkOcrCancel(cancel)
                val recInput = prepareRecStyleInput(crop, cancel)
                val recRun =
                    runTensor(
                        session = recSession,
                        inputName = recInputName,
                        input = recInput,
                        shape =
                            longArrayOf(
                                1L,
                                3L,
                                cropPlan.height.toLong(),
                                cropPlan.width.toLong(),
                            ),
                        cancel = cancel,
                    )
                val outShape = recRun.shape
                if (outShape.size < 2) {
                    throw OcrEngineException("Неожиданная размерность выхода распознавателя OCR: ${outShape.size}")
                }
                val steps = outShape[outShape.size - 2].toInt()
                val classes = outShape[outShape.size - 1].toInt()
                if (steps <= 0 || classes <= 0) {
                    throw OcrEngineException("Некорректные размеры выхода распознавателя OCR")
                }
                val needed = steps * classes
                if (recRun.values.size < needed) {
                    throw OcrEngineException("Выход распознавателя OCR меньше ожидаемого размера")
                }
                val values = if (recRun.values.size == needed) recRun.values else recRun.values.copyOf(needed)
                val isProbability = CtcDecoder.looksLikeSoftmax(values, steps, classes)
                val decoded =
                    CtcDecoder.decode(
                        values = values,
                        steps = steps,
                        classes = classes,
                        tokens = tokens,
                        outputIsProbability = isProbability,
                    )
                val text = decoded.text.trim()
                if (text.isNotEmpty()) {
                    blocks.add(
                        OcrBlock(
                            text = text,
                            score = decoded.score.coerceIn(0.0, 1.0),
                            box = quad,
                        ),
                    )
                }
            } finally {
                if (!crop.isRecycled) crop.recycle()
            }
        }
        return blocks
    }

    /**
     * Перспективная вырезка строки из рабочего растра в прямоугольник [outWidth]×[outHeight]
     * (Matrix.setPolyToPoly, аналог get_rotate_crop_image в PaddleOCR). Возвращает null,
     * если преобразование вырождено.
     */
    private fun rectifyCrop(
        source: Bitmap,
        corners: List<OcrPoint>,
        outWidth: Int,
        outHeight: Int,
    ): Bitmap? {
        val src = FloatArray(8)
        for (i in 0 until 4) {
            src[i * 2] = corners[i].x.toFloat()
            src[i * 2 + 1] = corners[i].y.toFloat()
        }
        val dst =
            floatArrayOf(
                0f,
                0f,
                (outWidth - 1).toFloat(),
                0f,
                (outWidth - 1).toFloat(),
                (outHeight - 1).toFloat(),
                0f,
                (outHeight - 1).toFloat(),
            )
        val matrix = Matrix()
        if (!matrix.setPolyToPoly(src, 0, dst, 0, 4)) return null
        val out =
            try {
                Bitmap.createBitmap(outWidth, outHeight, Bitmap.Config.ARGB_8888)
            } catch (error: OutOfMemoryError) {
                throw OcrEngineException("Недостаточно памяти для вырезки строки OCR", error)
            }
        try {
            val canvas = Canvas(out)
            canvas.drawColor(Color.WHITE)
            val paint = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG or Paint.DITHER_FLAG)
            canvas.drawBitmap(source, matrix, paint)
            return out
        } catch (error: RuntimeException) {
            Log.w(TAG, "Не удалось вырезать строку для OCR: ${error.message}")
            out.recycle()
            return null
        }
    }

    /** BGR-каналы, нормировка `(value / 255 - 0.5) / 0.5`, CHW — как PaddleOCR для rec и cls. */
    private fun prepareRecStyleInput(
        bitmap: Bitmap,
        cancel: AtomicBoolean?,
    ): FloatArray {
        val width = bitmap.width
        val height = bitmap.height
        val plane = width * height
        val data = FloatArray(3 * plane)
        val row = IntArray(width)
        for (y in 0 until height) {
            checkOcrCancel(cancel)
            bitmap.getPixels(row, 0, width, 0, y, width, 1)
            val base = y * width
            for (x in 0 until width) {
                val pixel = row[x]
                val red = (pixel shr 16) and 0xFF
                val green = (pixel shr 8) and 0xFF
                val blue = pixel and 0xFF
                val index = base + x
                data[index] = (blue / 127.5 - 1.0).toFloat()
                data[plane + index] = (green / 127.5 - 1.0).toFloat()
                data[2 * plane + index] = (red / 127.5 - 1.0).toFloat()
            }
        }
        return data
    }

    // ------------------------------------------------------------ ONNX Runtime

    /** Создаёт прямой FloatBuffer (nativeOrder) с копией [input] и запускает модель. */
    private fun runTensor(
        session: OrtSession,
        inputName: String,
        input: FloatArray,
        shape: LongArray,
        cancel: AtomicBoolean?,
    ): TensorRunResult {
        val direct =
            try {
                ByteBuffer
                    .allocateDirect(input.size * Float.SIZE_BYTES)
                    .order(ByteOrder.nativeOrder())
                    .asFloatBuffer()
            } catch (error: OutOfMemoryError) {
                throw OcrEngineException("Недостаточно памяти для входа OCR-модели", error)
            }
        direct.put(input)
        direct.flip()
        return runTensorBuffer(session, inputName, direct, shape, cancel)
    }

    /**
     * Запуск модели ONNX Runtime. Все нативные ресурсы (OnnxTensor, OrtSession.Result)
     * освобождаются в finally; прямой буфер живёт до закрытия тензора.
     */
    private fun runTensorBuffer(
        session: OrtSession,
        inputName: String,
        buffer: FloatBuffer,
        shape: LongArray,
        cancel: AtomicBoolean?,
    ): TensorRunResult {
        checkOcrCancel(cancel)
        var tensor: OnnxTensor? = null
        var result: OrtSession.Result? = null
        try {
            val env = engine.environment()
            tensor = OnnxTensor.createTensor(env, buffer, shape)
            result = session.run(mapOf(inputName to tensor))
            val outputTensor =
                result.get(0) as? OnnxTensor
                    ?: throw OcrEngineException("Модель OCR вернула не тензор")
            val outputShape =
                outputTensor.info.shape?.copyOf()
                    ?: throw OcrEngineException("Не удалось определить форму выхода модели OCR")
            val floatBuffer = outputTensor.floatBuffer
            // getFloatBuffer() для float32 возвращает heap-буфер с позицией 0 и limit=capacity;
            // забираем его массив без лишней копии, если это возможно.
            val values =
                if (
                    floatBuffer.hasArray() &&
                    floatBuffer.arrayOffset() == 0 &&
                    floatBuffer.position() == 0 &&
                    floatBuffer.limit() == floatBuffer.capacity()
                ) {
                    floatBuffer.array()
                } else {
                    FloatArray(floatBuffer.remaining()).also { floatBuffer.get(it) }
                }
            return TensorRunResult(values = values, shape = outputShape)
        } catch (error: OcrCancelledException) {
            throw error
        } catch (error: OcrEngineException) {
            throw error
        } catch (error: OrtException) {
            throw OcrEngineException("Ошибка инференса ONNX Runtime: ${error.message}", error)
        } catch (error: OutOfMemoryError) {
            throw OcrEngineException("Недостаточно памяти для инференса OCR-модели", error)
        } catch (error: ClosedByInterruptException) {
            throw OcrCancelledException()
        } catch (error: RuntimeException) {
            throw OcrEngineException(
                "Некорректный вход или выход модели OCR: ${error.message ?: error.javaClass.simpleName}",
                error,
            )
        } finally {
            if (result != null) {
                try {
                    result.close()
                } catch (error: Exception) {
                    Log.w(TAG, "Не удалось закрыть результат инференса OCR: ${error.message}")
                }
            }
            if (tensor != null) {
                try {
                    tensor.close()
                } catch (error: Exception) {
                    Log.w(TAG, "Не удалось закрыть входной тензор OCR: ${error.message}")
                }
            }
        }
    }

    private fun elapsedMs(startedAtNanos: Long): Long = (System.nanoTime() - startedAtNanos) / 1_000_000L
}
