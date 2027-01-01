package com.thodstein.omniforge.image

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Rect
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.exifinterface.media.ExifInterface
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Чистая математика декодирования BitmapFactory (вынесена для JVM-тестов):
 * подбор inSampleSize без Android-зависимостей.
 */
object ImageDecodeMath {
    private const val MAX_SAMPLE = 1 shl 20

    /** Подбор inSampleSize, чтобы длинная сторона не превышала [maxLongSide]; <= 0 — без ограничения. */
    fun sampleSizeForMaxLongSide(
        width: Int,
        height: Int,
        maxLongSide: Int,
    ): Int {
        if (width <= 0 || height <= 0 || maxLongSide <= 0) return 1
        val longest = max(width, height)
        var sample = 1
        while (longest / sample > maxLongSide && sample < MAX_SAMPLE) {
            sample *= 2
        }
        return sample
    }

    /** Подбор inSampleSize, чтобы декодирование не стало меньше [targetWidth]×[targetHeight] (без апскейла). */
    fun sampleSizeForTarget(
        sourceWidth: Int,
        sourceHeight: Int,
        targetWidth: Int,
        targetHeight: Int,
    ): Int {
        if (sourceWidth <= 0 || sourceHeight <= 0) return 1
        val needWidth = targetWidth.coerceIn(1, sourceWidth)
        val needHeight = targetHeight.coerceIn(1, sourceHeight)
        var sample = 1
        while (sample < MAX_SAMPLE) {
            val next = sample * 2
            if (sourceWidth / next < needWidth || sourceHeight / next < needHeight) break
            sample = next
        }
        return sample
    }
}

/**
 * Нативная реализация обработки изображений на Android (BitmapFactory/Bitmap/ExifInterface)
 * для MethodChannel `com.thodstein.omniforge/image_tools`.
 *
 * Тяжёлые операции выполняются на пуле фоновых потоков; отмена — через флаг
 * по токену запроса (`cancel`). Исходные файлы только читаются, результат
 * пишется строго в `target`.
 */
class NativeImageProcessor(
    private val messenger: io.flutter.plugin.common.BinaryMessenger,
) : MethodChannel.MethodCallHandler {
    companion object {
        const val CHANNEL = "com.thodstein.omniforge/image_tools"

        private val SUPPORTED_METHODS =
            setOf(
                "ping",
                "cancel",
                "identify",
                "convert",
                "resize",
                "crop",
                "rotate",
                "stripMetadata",
                "deskew",
                "binarize",
                "compressToSize",
                "stitch",
                "contactSheet",
            )

        private val SWAPPING_ORIENTATIONS =
            setOf(
                ExifInterface.ORIENTATION_TRANSPOSE,
                ExifInterface.ORIENTATION_ROTATE_90,
                ExifInterface.ORIENTATION_TRANSVERSE,
                ExifInterface.ORIENTATION_ROTATE_270,
            )

        private val EXIF_TAG_IDS: List<String> =
            listOf(
                ExifInterface.TAG_IMAGE_DESCRIPTION,
                ExifInterface.TAG_MAKE,
                ExifInterface.TAG_MODEL,
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.TAG_X_RESOLUTION,
                ExifInterface.TAG_Y_RESOLUTION,
                ExifInterface.TAG_RESOLUTION_UNIT,
                ExifInterface.TAG_SOFTWARE,
                ExifInterface.TAG_DATETIME,
                ExifInterface.TAG_ARTIST,
                ExifInterface.TAG_COPYRIGHT,
                ExifInterface.TAG_USER_COMMENT,
                ExifInterface.TAG_DATETIME_ORIGINAL,
                ExifInterface.TAG_DATETIME_DIGITIZED,
                ExifInterface.TAG_OFFSET_TIME,
                ExifInterface.TAG_OFFSET_TIME_ORIGINAL,
                ExifInterface.TAG_SUBSEC_TIME,
                ExifInterface.TAG_SUBSEC_TIME_ORIGINAL,
                ExifInterface.TAG_EXPOSURE_TIME,
                ExifInterface.TAG_F_NUMBER,
                ExifInterface.TAG_SHUTTER_SPEED_VALUE,
                ExifInterface.TAG_APERTURE_VALUE,
                ExifInterface.TAG_BRIGHTNESS_VALUE,
                ExifInterface.TAG_EXPOSURE_BIAS_VALUE,
                ExifInterface.TAG_FOCAL_LENGTH,
                ExifInterface.TAG_LENS_MODEL,
                ExifInterface.TAG_LENS_MAKE,
                ExifInterface.TAG_BODY_SERIAL_NUMBER,
                ExifInterface.TAG_CAMERA_OWNER_NAME,
                ExifInterface.TAG_GPS_VERSION_ID,
                ExifInterface.TAG_GPS_LATITUDE,
                ExifInterface.TAG_GPS_LATITUDE_REF,
                ExifInterface.TAG_GPS_LONGITUDE,
                ExifInterface.TAG_GPS_LONGITUDE_REF,
                ExifInterface.TAG_GPS_ALTITUDE,
                ExifInterface.TAG_GPS_ALTITUDE_REF,
                ExifInterface.TAG_GPS_TIMESTAMP,
                ExifInterface.TAG_GPS_DATESTAMP,
                ExifInterface.TAG_GPS_PROCESSING_METHOD,
                ExifInterface.TAG_GPS_SPEED,
                ExifInterface.TAG_GPS_SPEED_REF,
                ExifInterface.TAG_GPS_IMG_DIRECTION,
                ExifInterface.TAG_GPS_IMG_DIRECTION_REF,
                ExifInterface.TAG_GPS_MAP_DATUM,
                ExifInterface.TAG_GPS_DEST_LATITUDE,
                ExifInterface.TAG_GPS_DEST_LATITUDE_REF,
                ExifInterface.TAG_GPS_DEST_LONGITUDE,
                ExifInterface.TAG_GPS_DEST_LONGITUDE_REF,
            )
    }

    private class CancelledByUserException : RuntimeException("Операция отменена пользователем")

    private val channel = MethodChannel(messenger, CHANNEL)
    private val mainHandler = Handler(Looper.getMainLooper())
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
            result.notImplemented()
            return
        }
        if (call.method == "ping") {
            result.success(mapOf("version" to "Android ${Build.VERSION.RELEASE} · Bitmap/ExifInterface"))
            return
        }
        val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any?>()
        val token = args["token"] as? String
        if (call.method == "cancel") {
            if (token != null) cancelFlags[token]?.set(true)
            result.success(null)
            return
        }
        if (disposed) {
            result.error("STOPPED", "Сервис обработки изображений остановлен", null)
            return
        }
        val cancelFlag = if (token != null) AtomicBoolean(false) else null
        if (token != null && cancelFlag != null) cancelFlags[token] = cancelFlag
        val task =
            Runnable {
                try {
                    val value: Any? =
                        when (call.method) {
                            "identify" -> identify(args)
                            "convert" -> convert(args, cancelFlag)
                            "resize" -> resize(args, cancelFlag)
                            "crop" -> crop(args, cancelFlag)
                            "rotate" -> rotate(args, cancelFlag)
                            "stripMetadata" -> stripMetadata(args, cancelFlag)
                            "deskew" -> deskew(args, cancelFlag)
                            "binarize" -> binarize(args, cancelFlag)
                            "compressToSize" -> compressToSize(args, cancelFlag)
                            "stitch" -> stitch(args, cancelFlag)
                            "contactSheet" -> contactSheet(args, cancelFlag)
                            else -> throw UnsupportedOperationException("Метод ${call.method} не поддерживается")
                        }
                    mainHandler.post { result.success(value) }
                } catch (error: CancelledByUserException) {
                    mainHandler.post { result.error("CANCELLED", error.message, null) }
                } catch (error: OutOfMemoryError) {
                    mainHandler.post {
                        result.error(
                            "PROCESSING_ERROR",
                            "Недостаточно памяти для обработки изображения. " +
                                "Закройте другие приложения или используйте файл меньшего размера.",
                            null,
                        )
                    }
                } catch (error: IllegalArgumentException) {
                    mainHandler.post { result.error("BAD_ARGS", error.message, null) }
                } catch (error: Exception) {
                    mainHandler.post {
                        result.error(
                            "PROCESSING_ERROR",
                            error.message ?: error.javaClass.simpleName,
                            null,
                        )
                    }
                } finally {
                    if (token != null) cancelFlags.remove(token)
                }
            }
        try {
            executor.execute(task)
        } catch (_: RejectedExecutionException) {
            if (token != null) cancelFlags.remove(token)
            result.error("STOPPED", "Сервис обработки изображений остановлен", null)
        }
    }

    // ------------------------------------------------------------ identification

    private fun identify(args: Map<*, *>): Map<String, Any?> {
        val source = File(args.str("source"))
        if (!source.isFile) throw IllegalArgumentException("Файл изображения не найден: ${source.name}")
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(source.absolutePath, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
            throw IllegalArgumentException("Не удалось определить параметры изображения: ${source.name}")
        }
        val metadata = linkedMapOf<String, String>()
        var resX: Double? = null
        var resY: Double? = null
        var resUnit: String? = null
        try {
            val exif = ExifInterface(source.absolutePath)
            for (tag in EXIF_TAG_IDS) {
                val value = runCatching { exif.getAttribute(tag) }.getOrNull()
                if (!value.isNullOrBlank()) {
                    metadata["exif:$tag"] = value
                    if (tag == ExifInterface.TAG_USER_COMMENT && !metadata.containsKey("comment")) {
                        metadata["comment"] = value
                    }
                }
            }
            val x = runCatching { exif.getAttributeDouble(ExifInterface.TAG_X_RESOLUTION, 0.0) }.getOrDefault(0.0)
            val y = runCatching { exif.getAttributeDouble(ExifInterface.TAG_Y_RESOLUTION, 0.0) }.getOrDefault(0.0)
            if (x > 0.0) resX = x
            if (y > 0.0) resY = y
            if (resX != null) {
                val unit =
                    runCatching {
                        exif.getAttributeInt(
                            ExifInterface.TAG_RESOLUTION_UNIT,
                            2,
                        )
                    }.getOrDefault(2)
                resUnit = if (unit == 3) "dpcm" else "dpi"
            }
        } catch (error: Exception) {
            // EXIF-блок отсутствует или формат не поддерживает EXIF — это нормально.
            android.util.Log.d("OmniForgeImage", "EXIF недоступен для ${source.name}: ${error.message}")
        }
        return mapOf(
            "format" to formatNameFromMime(bounds.outMimeType, source),
            "width" to bounds.outWidth,
            "height" to bounds.outHeight,
            "depth" to 8,
            "colorspace" to "sRGB",
            "resolutionX" to resX,
            "resolutionY" to resY,
            "resolutionUnit" to resUnit,
            "metadata" to metadata,
        )
    }

    private fun formatNameFromMime(
        mime: String?,
        file: File,
    ): String {
        val value = mime?.lowercase().orEmpty()
        return when {
            value.contains("jpeg") || value.contains("jpg") -> "JPEG"
            value.contains("png") -> "PNG"
            value.contains("webp") -> "WEBP"
            value.contains("gif") -> "GIF"
            value.contains("bmp") -> "BMP"
            value.contains("heic") -> "HEIC"
            value.contains("heif") -> "HEIF"
            value.contains("avif") -> "AVIF"
            else -> file.extension.uppercase().ifEmpty { "UNKNOWN" }
        }
    }

    // ------------------------------------------------------------ convert/resize/etc.

    private fun convert(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourcePath = args.str("source")
        val targetPath = args.str("target")
        val autoOrient = args.optBool("autoOrient", true)
        val strip = args.optBool("strip", false)
        val grayscale = args.optBool("grayscale", false)
        val maxWidth = args.optInt("maxWidth")?.takeIf { it > 0 }
        val maxHeight = args.optInt("maxHeight")?.takeIf { it > 0 }
        val quality = (args.optInt("quality") ?: 90).coerceIn(1, 100)
        val original = probeOrientedSize(sourcePath, autoOrient)
        var scale = 1.0
        if (maxWidth != null) scale = min(scale, maxWidth.toDouble() / original.width)
        if (maxHeight != null) scale = min(scale, maxHeight.toDouble() / original.height)
        val targetWidth = if (scale < 1.0) max(1, (original.width * scale).roundToInt()) else original.width
        val targetHeight = if (scale < 1.0) max(1, (original.height * scale).roundToInt()) else original.height
        var bitmap =
            decodeOriented(
                sourcePath,
                cancel,
                autoOrient = autoOrient,
                targetWidth = targetWidth,
                targetHeight = targetHeight,
            )
        try {
            if (bitmap.width != targetWidth || bitmap.height != targetHeight) {
                val scaled = scaleBitmap(bitmap, targetWidth, targetHeight)
                bitmap.recycle()
                bitmap = scaled
            }
            if (grayscale) {
                val gray = toGrayscale(bitmap)
                bitmap.recycle()
                bitmap = gray
            }
            checkCancel(cancel)
            writeBitmap(bitmap, targetPath, quality, cancel)
            return targetPath
        } finally {
            if (!bitmap.isRecycled) bitmap.recycle()
        }
    }

    private fun resize(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourcePath = args.str("source")
        val targetPath = args.str("target")
        val width = args.optInt("width")?.takeIf { it > 0 }
        val height = args.optInt("height")?.takeIf { it > 0 }
        val allowEnlarge = args.optBool("allowEnlarge", false)
        val percent = args.optInt("percent")?.takeIf { it > 0 }
        val mode = (args.optStr("mode") ?: "fit").lowercase()
        val quality = (args.optInt("quality") ?: 92).coerceIn(1, 100)
        if (percent == null && width == null && height == null) {
            throw IllegalArgumentException("Не заданы размеры или процент масштабирования")
        }
        if (mode !in setOf("fit", "fill", "pad")) {
            throw IllegalArgumentException("Неизвестный режим вписывания: $mode")
        }
        if (percent == null && mode != "fit" && (width == null || height == null)) {
            throw IllegalArgumentException("Для режимов fill/pad нужны и ширина, и высота")
        }
        val original = probeOrientedSize(sourcePath, autoOrient = true)
        val srcW = original.width
        val srcH = original.height
        if (percent != null) {
            val scale = percent / 100.0
            val outW = max(1, (srcW * scale).roundToInt())
            val outH = max(1, (srcH * scale).roundToInt())
            ensureReasonableSize(outW, outH)
            val source = decodeOriented(sourcePath, cancel, targetWidth = outW, targetHeight = outH)
            try {
                if (source.width == outW && source.height == outH) {
                    writeBitmap(source, targetPath, quality, cancel)
                } else {
                    val scaled = scaleBitmap(source, outW, outH)
                    try {
                        writeBitmap(scaled, targetPath, quality, cancel)
                    } finally {
                        scaled.recycle()
                    }
                }
            } finally {
                if (!source.isRecycled) source.recycle()
            }
            return targetPath
        }
        val reqW = width ?: 0
        val reqH = height ?: 0
        when (mode) {
            "fit" -> {
                var scale =
                    when {
                        width != null && height != null ->
                            min(width.toDouble() / srcW, height.toDouble() / srcH)
                        width != null -> width.toDouble() / srcW
                        else -> height!!.toDouble() / srcH
                    }
                if (!allowEnlarge) scale = min(scale, 1.0)
                val outW = max(1, (srcW * scale).roundToInt())
                val outH = max(1, (srcH * scale).roundToInt())
                ensureReasonableSize(outW, outH)
                val source = decodeOriented(sourcePath, cancel, targetWidth = outW, targetHeight = outH)
                try {
                    if (source.width == outW && source.height == outH) {
                        writeBitmap(source, targetPath, quality, cancel)
                    } else {
                        val scaled = scaleBitmap(source, outW, outH)
                        try {
                            writeBitmap(scaled, targetPath, quality, cancel)
                        } finally {
                            scaled.recycle()
                        }
                    }
                } finally {
                    if (!source.isRecycled) source.recycle()
                }
            }
            "fill" -> {
                // Fill всегда заполняет кадр заданного размера с обрезкой излишков.
                ensureReasonableSize(reqW, reqH)
                val source = decodeOriented(sourcePath, cancel, targetWidth = reqW, targetHeight = reqH)
                try {
                    val scale = max(reqW.toDouble() / source.width, reqH.toDouble() / source.height)
                    val scaledW = max(reqW, (source.width * scale).roundToInt())
                    val scaledH = max(reqH, (source.height * scale).roundToInt())
                    val out = Bitmap.createBitmap(reqW, reqH, Bitmap.Config.ARGB_8888)
                    try {
                        val canvas = Canvas(out)
                        canvas.drawColor(Color.WHITE)
                        val filter = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)
                        val dx = ((reqW - scaledW) / 2)
                        val dy = ((reqH - scaledH) / 2)
                        canvas.drawBitmap(
                            source,
                            null,
                            Rect(
                                dx,
                                dy,
                                dx + scaledW,
                                dy + scaledH,
                            ),
                            filter,
                        )
                        writeBitmap(out, targetPath, quality, cancel)
                    } finally {
                        out.recycle()
                    }
                } finally {
                    if (!source.isRecycled) source.recycle()
                }
            }
            else -> {
                // pad
                ensureReasonableSize(reqW, reqH)
                val source = decodeOriented(sourcePath, cancel, targetWidth = reqW, targetHeight = reqH)
                try {
                    var scale = min(reqW.toDouble() / source.width, reqH.toDouble() / source.height)
                    if (!allowEnlarge) scale = min(scale, 1.0)
                    val scaledW = max(1, (source.width * scale).roundToInt())
                    val scaledH = max(1, (source.height * scale).roundToInt())
                    val out = Bitmap.createBitmap(reqW, reqH, Bitmap.Config.ARGB_8888)
                    try {
                        val canvas = Canvas(out)
                        canvas.drawColor(Color.WHITE)
                        val filter = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)
                        val dx = ((reqW - scaledW) / 2f).roundToInt()
                        val dy = ((reqH - scaledH) / 2f).roundToInt()
                        canvas.drawBitmap(
                            source,
                            null,
                            Rect(dx, dy, dx + scaledW, dy + scaledH),
                            filter,
                        )
                        writeBitmap(out, targetPath, quality, cancel)
                    } finally {
                        out.recycle()
                    }
                } finally {
                    if (!source.isRecycled) source.recycle()
                }
            }
        }
        return targetPath
    }

    private fun crop(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourcePath = args.str("source")
        val targetPath = args.str("target")
        val width = args.optInt("width") ?: throw IllegalArgumentException("Не задана ширина обрезки")
        val height = args.optInt("height") ?: throw IllegalArgumentException("Не задана высота обрезки")
        val x = args.optInt("x") ?: 0
        val y = args.optInt("y") ?: 0
        if (width <= 0 || height <= 0 || x < 0 || y < 0) {
            throw IllegalArgumentException("Некорректные координаты или размеры обрезки")
        }
        val source = decodeOriented(sourcePath, cancel)
        try {
            if (x + width > source.width || y + height > source.height) {
                throw IllegalArgumentException(
                    "Область обрезки выходит за пределы изображения ${source.width}×${source.height}",
                )
            }
            val cropped = Bitmap.createBitmap(source, x, y, width, height)
            try {
                writeBitmap(cropped, targetPath, 95, cancel)
            } finally {
                if (cropped !== source) cropped.recycle()
            }
            return targetPath
        } finally {
            if (!source.isRecycled) source.recycle()
        }
    }

    private fun rotate(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourcePath = args.str("source")
        val targetPath = args.str("target")
        val degrees = ((args.optInt("degrees") ?: 0) % 360 + 360) % 360
        val source = decodeOriented(sourcePath, cancel)
        try {
            val out = rotateBitmap(source, degrees.toFloat())
            try {
                writeBitmap(out, targetPath, 95, cancel)
            } finally {
                if (out !== source) out.recycle()
            }
            return targetPath
        } finally {
            if (!source.isRecycled) source.recycle()
        }
    }

    private fun stripMetadata(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourcePath = args.str("source")
        val targetPath = args.str("target")
        val source = decodeOriented(sourcePath, cancel)
        try {
            writeBitmap(source, targetPath, 95, cancel)
            return targetPath
        } finally {
            if (!source.isRecycled) source.recycle()
        }
    }

    // ------------------------------------------------------------ deskew / binarize

    private fun deskew(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourcePath = args.str("source")
        val targetPath = args.str("target")
        val source = decodeOriented(sourcePath, cancel, maxLongSide = 3200)
        try {
            val angle = findDeskewAngle(source, cancel)
            val out =
                if (abs(angle) < 0.3f) {
                    source.copy(Bitmap.Config.ARGB_8888, false)
                } else {
                    rotateBitmap(source, angle)
                }
            try {
                writeBitmap(out, targetPath, 95, cancel)
            } finally {
                if (out !== source) out.recycle()
            }
            return targetPath
        } finally {
            if (!source.isRecycled) source.recycle()
        }
    }

    private fun findDeskewAngle(
        source: Bitmap,
        cancel: AtomicBoolean?,
    ): Float {
        val maxDim = 360
        val scale = min(1.0, maxDim.toDouble() / max(source.width, source.height))
        val sw = max(16, (source.width * scale).roundToInt())
        val sh = max(16, (source.height * scale).roundToInt())
        val small = scaleBitmap(source, sw, sh)
        val luma: ByteArray
        try {
            luma = extractLuma(small, cancel)
        } finally {
            small.recycle()
        }
        val histogram = IntArray(256)
        for (value in luma) histogram[value.toInt() and 0xFF]++
        var total = luma.size
        var sum = 0L
        for (i in 0..255) sum += i.toLong() * histogram[i]
        var sumB = 0.0
        var wB = 0
        var maxVariance = 0.0
        var threshold = 128
        for (t in 0..255) {
            wB += histogram[t]
            if (wB == 0) continue
            val wF = total - wB
            if (wF == 0) break
            sumB += t.toDouble() * histogram[t]
            val mB = sumB / wB
            val mF = (sum - sumB) / wF
            val between = wB.toDouble() * wF * (mB - mF) * (mB - mF)
            if (between > maxVariance) {
                maxVariance = between
                threshold = t
            }
        }
        val dark = BooleanArray(luma.size) { (luma[it].toInt() and 0xFF) < threshold }
        val cx = (sw - 1) / 2.0
        val cy = (sh - 1) / 2.0
        var bestAngle = 0.0
        var bestScore = Double.NEGATIVE_INFINITY

        fun score(degrees: Double): Double {
            val rad = Math.toRadians(degrees)
            val cosA = cos(rad)
            val sinA = sin(rad)
            val rows = DoubleArray(sh)
            for (y in 0 until sh) {
                val dy = y - cy
                var rowSum = 0
                for (x in 0 until sw) {
                    val dx = x - cx
                    val u = (cx + dx * cosA + dy * sinA).roundToInt()
                    val v = (cy - dx * sinA + dy * cosA).roundToInt()
                    if (u in 0 until sw && v in 0 until sh) {
                        if (dark[v * sw + u]) rowSum++
                    }
                }
                rows[y] = rowSum.toDouble()
            }
            var mean = 0.0
            for (r in rows) mean += r
            mean /= sh
            var variance = 0.0
            for (r in rows) {
                val d = r - mean
                variance += d * d
            }
            return variance
        }
        var angle = -10.0
        while (angle <= 10.0001) {
            checkCancel(cancel)
            val current = score(angle)
            if (current > bestScore) {
                bestScore = current
                bestAngle = angle
            }
            angle += 1.0
        }
        var refined = bestAngle - 1.0
        while (refined <= bestAngle + 1.0001) {
            checkCancel(cancel)
            val current = score(refined)
            if (current > bestScore) {
                bestScore = current
                bestAngle = refined
            }
            refined += 0.25
        }
        return bestAngle.toFloat()
    }

    private fun binarize(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val sourcePath = args.str("source")
        val targetPath = args.str("target")
        val source = decodeOriented(sourcePath, cancel, maxLongSide = 3200)
        try {
            val w = source.width
            val h = source.height
            val luma = extractLuma(source, cancel)
            source.recycle()
            checkCancel(cancel)
            val radius = max(7, min(60, min(w, h) / 30))
            val window = radius * 2 + 1
            // Горизонтальные скользящие суммы в каждой строке.
            val horizontal = IntArray(w * h)
            for (y in 0 until h) {
                checkCancel(cancel)
                var rowSum = 0
                val rowStart = y * w
                for (x in -radius..radius) {
                    val sx = x.coerceIn(0, w - 1)
                    rowSum += luma[rowStart + sx].toInt() and 0xFF
                }
                val base = y * w
                for (x in 0 until w) {
                    horizontal[base + x] = rowSum
                    val outX = x - radius
                    val inX = x + radius + 1
                    val outValue = luma[base + outX.coerceIn(0, w - 1)].toInt() and 0xFF
                    val inValue = luma[base + inX.coerceIn(0, w - 1)].toInt() and 0xFF
                    rowSum += inValue - outValue
                }
            }
            val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            try {
                val colSums = IntArray(w)
                for (dy in -radius..radius) {
                    val sourceRow = dy.coerceIn(0, h - 1) * w
                    for (x in 0 until w) colSums[x] += horizontal[sourceRow + x]
                }
                for (y in 0 until h) {
                    checkCancel(cancel)
                    val rowPixels = IntArray(w)
                    val base = y * w
                    for (x in 0 until w) {
                        val mean = colSums[x] / (window * window).toFloat()
                        val value = luma[base + x].toInt() and 0xFF
                        rowPixels[x] =
                            if (value < mean - 24f) {
                                Color.rgb(0, 0, 0)
                            } else {
                                Color.rgb(255, 255, 255)
                            }
                    }
                    out.setPixels(rowPixels, 0, w, 0, y, w, 1)
                    val removeRow = (y - radius).coerceIn(0, h - 1)
                    val addRow = (y + radius + 1).coerceIn(0, h - 1)
                    val removeOffset = removeRow * w
                    val addOffset = addRow * w
                    for (x in 0 until w) {
                        colSums[x] += horizontal[addOffset + x] - horizontal[removeOffset + x]
                    }
                }
                writeBitmap(out, targetPath, 100, cancel)
            } finally {
                out.recycle()
            }
            return targetPath
        } finally {
            if (!source.isRecycled) source.recycle()
        }
    }

    // ------------------------------------------------------------ compress to size

    private fun compressToSize(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): Map<String, Any?> {
        val sourceFile = File(args.str("source"))
        val targetFile = File(args.str("target"))
        if (!sourceFile.isFile) throw IllegalArgumentException("Исходный файл не найден: ${sourceFile.name}")
        val maxBytes = args.optInt("maxBytes") ?: throw IllegalArgumentException("Не указан целевой размер maxBytes")
        if (maxBytes < 1024) throw IllegalArgumentException("Целевой размер должен быть не меньше 1 КБ")
        val formatName = normalizeFormat(args.optStr("format") ?: "jpg")
        val format =
            when (formatName) {
                "jpg" -> Bitmap.CompressFormat.JPEG
                "png" -> Bitmap.CompressFormat.PNG
                "webp" -> webpLossyFormat()
                else ->
                    throw IllegalArgumentException(
                        "Формат $formatName не поддерживается для сжатия (доступны JPG, PNG, WebP)",
                    )
            }
        val minQuality = (args.optInt("minQuality") ?: 25).coerceIn(1, 100)
        val maxQuality = (args.optInt("maxQuality") ?: 92).coerceIn(minQuality, 100)
        val originalBytes = sourceFile.length()
        // Сжатие до целевого размера — явный лимит: декодируем не больше 4096 по длинной стороне.
        val source = decodeOriented(sourceFile.absolutePath, cancel, maxLongSide = 4096)
        val srcW = source.width
        val srcH = source.height
        var scale = 1.0
        var attempts = 0
        try {
            for (round in 0 until 8) {
                checkCancel(cancel)
                attempts++
                val w = max(32, (srcW * scale).roundToInt()).coerceAtMost(srcW)
                val h = max(32, (srcH * scale).roundToInt()).coerceAtMost(srcH)
                val scaled = if (w == srcW && h == srcH) source else scaleBitmap(source, w, h)
                try {
                    val encoded: ByteArray?
                    val quality: Int
                    var minSize: Int
                    if (format == Bitmap.CompressFormat.PNG) {
                        val pngBytes = encodeToBytes(scaled, format, 100, cancel)
                        minSize = pngBytes.size
                        if (pngBytes.size <= maxBytes) {
                            encoded = pngBytes
                            quality = 100
                        } else {
                            encoded = null
                            quality = 100
                        }
                    } else {
                        var lo = minQuality
                        var hi = maxQuality
                        var best: ByteArray? = null
                        var bestQuality = -1
                        var smallest = Int.MAX_VALUE
                        while (lo <= hi) {
                            checkCancel(cancel)
                            val q = (lo + hi) / 2
                            val bytes = encodeToBytes(scaled, format, q, cancel)
                            if (bytes.size < smallest) smallest = bytes.size
                            if (bytes.size <= maxBytes) {
                                best = bytes
                                bestQuality = q
                                lo = q + 1
                            } else {
                                hi = q - 1
                            }
                        }
                        if (best != null) {
                            encoded = best
                            quality = bestQuality
                            minSize = best.size
                        } else {
                            encoded = null
                            quality = minQuality
                            minSize =
                                encodeToBytes(scaled, format, minQuality, cancel)
                                    .size
                                    .also { if (smallest < it) minSize = smallest }
                        }
                    }
                    if (encoded != null) {
                        targetFile.parentFile?.mkdirs()
                        targetFile.writeBytes(encoded)
                        return mapOf(
                            "originalBytes" to originalBytes,
                            "outputBytes" to encoded.size,
                            "quality" to quality,
                            "width" to w,
                            "height" to h,
                            "attempts" to attempts,
                        )
                    }
                    val basis = minSize.coerceAtLeast(1).toDouble()
                    val factor = (sqrt(maxBytes / basis) * 0.92).coerceIn(0.35, 0.9)
                    val nextScale = scale * factor
                    if (nextScale * min(srcW, srcH) < 32) break
                    scale = nextScale
                } finally {
                    if (scaled !== source) scaled.recycle()
                }
            }
            throw IllegalArgumentException(
                "Не удалось сжать изображение до ${maxBytes / 1024} КБ (формат ${formatName.uppercase()})",
            )
        } finally {
            if (!source.isRecycled) source.recycle()
        }
    }

    // ------------------------------------------------------------ stitch / contact sheet

    private fun stitch(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val targetPath = args.str("target")
        val inputs =
            (args["inputs"] as? List<*>)?.mapNotNull { (it as? String)?.takeIf(String::isNotBlank) }
                ?: throw IllegalArgumentException("Не передан список изображений")
        if (inputs.size < 2) throw IllegalArgumentException("Для склейки нужно минимум два изображения")
        val horizontal = args.optBool("horizontal", false)
        val bitmaps = mutableListOf<Bitmap>()
        try {
            for (path in inputs) {
                checkCancel(cancel)
                val file = File(path)
                if (!file.isFile) throw IllegalArgumentException("Файл не найден: ${file.name}")
                bitmaps.add(decodeOriented(path, cancel))
            }
            var outW = 0
            var outH = 0
            if (horizontal) {
                for (bmp in bitmaps) {
                    outW += bmp.width
                    outH = max(outH, bmp.height)
                }
            } else {
                for (bmp in bitmaps) {
                    outW = max(outW, bmp.width)
                    outH += bmp.height
                }
            }
            if (outW <= 0 || outH <= 0) throw IllegalArgumentException("Некорректный итоговый размер склейки")
            if (outW.toLong() * outH > 60_000_000L) {
                throw IllegalArgumentException("Итоговое изображение слишком большое ($outW×$outH)")
            }
            val out = Bitmap.createBitmap(outW, outH, Bitmap.Config.ARGB_8888)
            try {
                val canvas = Canvas(out)
                canvas.drawColor(Color.WHITE)
                val paint = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)
                var offset = 0
                for (bmp in bitmaps) {
                    checkCancel(cancel)
                    if (horizontal) {
                        canvas.drawBitmap(bmp, offset.toFloat(), 0f, paint)
                        offset += bmp.width
                    } else {
                        canvas.drawBitmap(bmp, 0f, offset.toFloat(), paint)
                        offset += bmp.height
                    }
                }
                writeBitmap(out, targetPath, 95, cancel)
            } finally {
                out.recycle()
            }
            return targetPath
        } finally {
            for (bmp in bitmaps) {
                if (!bmp.isRecycled) bmp.recycle()
            }
        }
    }

    private fun contactSheet(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        val targetPath = args.str("target")
        val inputs =
            (args["inputs"] as? List<*>)?.mapNotNull { (it as? String)?.takeIf(String::isNotBlank) }
                ?: throw IllegalArgumentException("Не передан список изображений")
        if (inputs.isEmpty()) throw IllegalArgumentException("Нет изображений для контактного листа")
        val columns = (args.optInt("columns") ?: 4).coerceIn(1, 20)
        val tileSize = (args.optInt("tileSize") ?: 240).coerceIn(48, 1024)
        val gutter = max(8, tileSize / 24)
        val rows = ceil(inputs.size.toDouble() / columns).toInt()
        val outW = columns * tileSize + (columns + 1) * gutter
        val outH = rows * tileSize + (rows + 1) * gutter
        if (outW.toLong() * outH > 60_000_000L) {
            throw IllegalArgumentException("Контактный лист слишком большой ($outW×$outH)")
        }
        // Контактный лист — явный лимит размера плитки: декодируем с запасом ×2,
        // чтобы не ухудшать качество миниатюры и не держать в памяти оригиналы.
        val tileDecodeLimit = (tileSize * 2).coerceAtLeast(1)
        val bitmaps = mutableListOf<Bitmap>()
        try {
            for (path in inputs) {
                checkCancel(cancel)
                val file = File(path)
                if (!file.isFile) throw IllegalArgumentException("Файл не найден: ${file.name}")
                bitmaps.add(decodeOriented(path, cancel, maxLongSide = tileDecodeLimit))
            }
            val out = Bitmap.createBitmap(outW, outH, Bitmap.Config.ARGB_8888)
            try {
                val canvas = Canvas(out)
                canvas.drawColor(Color.WHITE)
                val paint = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)
                val border =
                    Paint(Paint.ANTI_ALIAS_FLAG).apply {
                        style = Paint.Style.STROKE
                        color = Color.rgb(224, 224, 224)
                        strokeWidth = 1f
                    }
                for ((index, bmp) in bitmaps.withIndex()) {
                    checkCancel(cancel)
                    val col = index % columns
                    val row = index / columns
                    val cellX = gutter + col * (tileSize + gutter)
                    val cellY = gutter + row * (tileSize + gutter)
                    val scale = min(tileSize.toDouble() / bmp.width, tileSize.toDouble() / bmp.height)
                    val dw = max(1, (bmp.width * scale).roundToInt())
                    val dh = max(1, (bmp.height * scale).roundToInt())
                    val dx = cellX + (tileSize - dw) / 2
                    val dy = cellY + (tileSize - dh) / 2
                    canvas.drawBitmap(
                        bmp,
                        null,
                        Rect(dx, dy, dx + dw, dy + dh),
                        paint,
                    )
                    canvas.drawRect(
                        Rect(dx - 1, dy - 1, dx + dw + 1, dy + dh + 1),
                        border,
                    )
                }
                writeBitmap(out, targetPath, 95, cancel)
            } finally {
                out.recycle()
            }
            return targetPath
        } finally {
            for (bmp in bitmaps) {
                if (!bmp.isRecycled) bmp.recycle()
            }
        }
    }

    // ------------------------------------------------------------ bitmap helpers

    private fun decodeOriented(
        path: String,
        cancel: AtomicBoolean?,
        maxLongSide: Int = 0,
        autoOrient: Boolean = true,
        targetWidth: Int? = null,
        targetHeight: Int? = null,
    ): Bitmap {
        val file = File(path)
        if (!file.isFile) throw IllegalArgumentException("Файл изображения не найден: ${file.name}")
        checkCancel(cancel)
        val bounds = readImageBounds(path, file)
        val orientation = if (autoOrient) readExifOrientation(path) else ExifInterface.ORIENTATION_NORMAL
        val swaps = orientation in SWAPPING_ORIENTATIONS
        val sourceWidth = if (swaps) bounds.outHeight else bounds.outWidth
        val sourceHeight = if (swaps) bounds.outWidth else bounds.outHeight
        val sample =
            if (targetWidth != null || targetHeight != null) {
                ImageDecodeMath.sampleSizeForTarget(
                    sourceWidth,
                    sourceHeight,
                    targetWidth ?: sourceWidth,
                    targetHeight ?: sourceHeight,
                )
            } else {
                ImageDecodeMath.sampleSizeForMaxLongSide(sourceWidth, sourceHeight, maxLongSide)
            }
        val options =
            BitmapFactory.Options().apply {
                inSampleSize = sample
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
        val decoded =
            try {
                BitmapFactory.decodeFile(path, options)
            } catch (error: OutOfMemoryError) {
                throw IllegalStateException(
                    "Недостаточно памяти для декодирования изображения «${file.name}» " +
                        "(${bounds.outWidth}×${bounds.outHeight}): уменьшите размер или закройте другие приложения",
                    error,
                )
            } ?: throw IllegalArgumentException("Не удалось декодировать изображение: ${file.name}")
        if (cancel?.get() == true) {
            if (!decoded.isRecycled) decoded.recycle()
            throw CancelledByUserException()
        }
        if (!autoOrient) return decoded
        return applyOrientation(decoded, orientation)
    }

    private fun probeOrientedSize(
        path: String,
        autoOrient: Boolean,
    ): PixelSize {
        val file = File(path)
        if (!file.isFile) throw IllegalArgumentException("Файл изображения не найден: ${file.name}")
        val bounds = readImageBounds(path, file)
        val orientation = if (autoOrient) readExifOrientation(path) else ExifInterface.ORIENTATION_NORMAL
        return if (orientation in SWAPPING_ORIENTATIONS) {
            PixelSize(bounds.outHeight, bounds.outWidth)
        } else {
            PixelSize(bounds.outWidth, bounds.outHeight)
        }
    }

    private fun readImageBounds(
        path: String,
        file: File,
    ): BitmapFactory.Options {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
            throw IllegalArgumentException("Не удалось декодировать изображение: ${file.name}")
        }
        return bounds
    }

    private fun readExifOrientation(path: String): Int =
        runCatching {
            ExifInterface(path)
                .getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
        }.getOrDefault(ExifInterface.ORIENTATION_NORMAL)

    private fun applyOrientation(
        source: Bitmap,
        orientation: Int,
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
        val transformed =
            Bitmap.createBitmap(source, 0, 0, source.width, source.height, matrix, true)
        if (transformed !== source) source.recycle()
        return transformed
    }

    private fun scaleBitmap(
        source: Bitmap,
        width: Int,
        height: Int,
    ): Bitmap {
        val out = Bitmap.createBitmap(max(1, width), max(1, height), Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        canvas.drawColor(Color.WHITE)
        val paint = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)
        canvas.drawBitmap(source, null, Rect(0, 0, out.width, out.height), paint)
        return out
    }

    private fun rotateBitmap(
        source: Bitmap,
        degrees: Float,
    ): Bitmap {
        val normalized = ((degrees % 360f) + 360f) % 360f
        if (normalized == 0f) return source.copy(Bitmap.Config.ARGB_8888, false)
        val rad = Math.toRadians(normalized.toDouble())
        val cosA = abs(cos(rad))
        val sinA = abs(sin(rad))
        val srcW = source.width
        val srcH = source.height
        val outW = max(1, (srcW * cosA + srcH * sinA).roundToInt())
        val outH = max(1, (srcW * sinA + srcH * cosA).roundToInt())
        val out = Bitmap.createBitmap(outW, outH, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        canvas.drawColor(Color.WHITE)
        val matrix = Matrix()
        matrix.postTranslate(-srcW / 2f, -srcH / 2f)
        matrix.postRotate(normalized)
        matrix.postTranslate(outW / 2f, outH / 2f)
        canvas.drawBitmap(
            source,
            matrix,
            Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG),
        )
        return out
    }

    private fun toGrayscale(source: Bitmap): Bitmap {
        val out = source.copy(Bitmap.Config.ARGB_8888, true)
        val paint = Paint()
        paint.colorFilter =
            android.graphics.ColorMatrixColorFilter(
                android.graphics.ColorMatrix().apply { setSaturation(0f) },
            )
        val canvas = Canvas(out)
        canvas.drawBitmap(out, 0f, 0f, paint)
        return out
    }

    private fun extractLuma(
        bitmap: Bitmap,
        cancel: AtomicBoolean?,
    ): ByteArray {
        val w = bitmap.width
        val h = bitmap.height
        val luma = ByteArray(w * h)
        val row = IntArray(w)
        for (y in 0 until h) {
            checkCancel(cancel)
            bitmap.getPixels(row, 0, w, 0, y, w, 1)
            val base = y * w
            for (x in 0 until w) {
                val px = row[x]
                val r = (px shr 16) and 0xFF
                val g = (px shr 8) and 0xFF
                val b = px and 0xFF
                luma[base + x] = ((77 * r + 150 * g + 29 * b) shr 8).toByte()
            }
        }
        return luma
    }

    private fun webpLossyFormat(): Bitmap.CompressFormat =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Bitmap.CompressFormat.WEBP_LOSSY
        } else {
            @Suppress("DEPRECATION")
            Bitmap.CompressFormat.WEBP
        }

    private fun formatForExt(ext: String): Bitmap.CompressFormat? =
        when (ext.lowercase()) {
            "jpg", "jpeg", "jpe", "jfif" -> Bitmap.CompressFormat.JPEG
            "png" -> Bitmap.CompressFormat.PNG
            "webp" -> webpLossyFormat()
            else -> null
        }

    private fun encodeToBytes(
        bitmap: Bitmap,
        format: Bitmap.CompressFormat,
        quality: Int,
        cancel: AtomicBoolean?,
    ): ByteArray {
        checkCancel(cancel)
        val out = java.io.ByteArrayOutputStream()
        val ok = bitmap.compress(format, quality.coerceIn(1, 100), out)
        checkCancel(cancel)
        if (!ok) throw IOException("Не удалось закодировать изображение")
        return out.toByteArray()
    }

    private fun writeBitmap(
        bitmap: Bitmap,
        targetPath: String,
        quality: Int,
        cancel: AtomicBoolean?,
    ) {
        val target = File(targetPath)
        val format =
            formatForExt(target.extension)
                ?: throw IllegalArgumentException(
                    "Формат .${target.extension} не поддерживается нативной кодировкой Android (доступны JPG, PNG, WebP)",
                )
        val bytes = encodeToBytes(bitmap, format, quality, cancel)
        target.parentFile?.mkdirs()
        target.writeBytes(bytes)
    }

    private fun normalizeFormat(raw: String): String {
        val value = raw.trim().lowercase().replace(".", "")
        return when (value) {
            "jpeg", "jpe", "jfif" -> "jpg"
            "tif" -> "tiff"
            else -> value
        }
    }

    private fun ensureReasonableSize(
        width: Int,
        height: Int,
    ) {
        if (width <= 0 || height <= 0 || width.toLong() * height > 80_000_000L) {
            throw IllegalArgumentException("Недопустимый размер результата $width×$height")
        }
    }

    private fun checkCancel(cancel: AtomicBoolean?) {
        if (cancel?.get() == true) throw CancelledByUserException()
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
}

private data class PixelSize(
    val width: Int,
    val height: Int,
)
