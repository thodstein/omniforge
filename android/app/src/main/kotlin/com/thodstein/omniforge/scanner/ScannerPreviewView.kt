package com.thodstein.omniforge.scanner

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.Surface
import android.view.View
import android.widget.FrameLayout
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.exifinterface.media.ExifInterface
import io.flutter.plugin.platform.PlatformView
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.min

/**
 * Предпросмотр камеры (CameraX Preview + ImageAnalysis + ImageCapture) с оверлеем
 * детекции границ документа и автоматическим спуском затвора при стабилизации.
 */
class ScannerPreviewView(
    context: Context,
    private val controller: ScannerController,
) : FrameLayout(context) {
    companion object {
        private const val TAG = "OmniForgeScanner"
        private const val MAX_CAPTURE_SIDE = 4096
    }

    private val previewView =
        PreviewView(context).apply {
            layoutParams = LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT)
            scaleType = PreviewView.ScaleType.FIT_CENTER
            implementationMode = PreviewView.ImplementationMode.COMPATIBLE
        }
    private val overlayView =
        ScanOverlayView(context).apply {
            layoutParams = LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT)
        }
    private val mainHandler = Handler(Looper.getMainLooper())
    private val analyzerExecutor = Executors.newSingleThreadExecutor()
    private val captureExecutor = Executors.newSingleThreadExecutor()
    private var cameraProvider: ProcessCameraProvider? = null
    private var imageCapture: ImageCapture? = null
    private var bound = false
    private var released = false
    private var captureInProgress = false

    private var filter = ScanFilter.ORIGINAL
    private var bookMode = false
    private var autoCapture = true

    private var lastQuad: DocumentQuad? = null
    private var lastRotation = 0
    private var lastDetectionAt = 0L
    private var candidateQuad: DocumentQuad? = null
    private var candidateSince = 0L
    private var lastCaptureAt = 0L
    private var lastFound = false

    init {
        addView(previewView)
        addView(overlayView)
    }

    fun updateSettings(
        filter: ScanFilter,
        bookMode: Boolean,
        autoCapture: Boolean,
    ) {
        this.filter = filter
        this.bookMode = bookMode
        this.autoCapture = autoCapture
        if (!autoCapture) {
            candidateQuad = null
            candidateSince = 0L
        }
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        startCameraIfPermitted()
    }

    override fun onDetachedFromWindow() {
        stopCamera()
        super.onDetachedFromWindow()
    }

    fun startCameraIfPermitted() {
        if (released || bound || !isAttachedToWindow || !controller.hasCameraPermission()) return
        val future = ProcessCameraProvider.getInstance(context)
        future.addListener(
            {
                if (released || bound || !isAttachedToWindow) return@addListener
                try {
                    val provider = future.get()
                    cameraProvider = provider
                    val owner = controller.activity
                    val rotation = previewView.display?.rotation ?: Surface.ROTATION_0
                    val resolutionSelector =
                        ResolutionSelector
                            .Builder()
                            .setAspectRatioStrategy(
                                AspectRatioStrategy.RATIO_4_3_FALLBACK_AUTO_STRATEGY,
                            ).build()
                    val preview =
                        Preview
                            .Builder()
                            .setResolutionSelector(resolutionSelector)
                            .setTargetRotation(rotation)
                            .build()
                            .also { it.setSurfaceProvider(previewView.surfaceProvider) }
                    val analysis =
                        ImageAnalysis
                            .Builder()
                            .setResolutionSelector(resolutionSelector)
                            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                            .setTargetRotation(rotation)
                            .build()
                            .also { analyzer ->
                                analyzer.setAnalyzer(analyzerExecutor) { imageProxy ->
                                    analyzeFrame(imageProxy)
                                }
                            }
                    val capture =
                        ImageCapture
                            .Builder()
                            .setCaptureMode(ImageCapture.CAPTURE_MODE_MINIMIZE_LATENCY)
                            .setResolutionSelector(resolutionSelector)
                            .setTargetRotation(rotation)
                            .build()
                    provider.unbindAll()
                    provider.bindToLifecycle(
                        owner,
                        CameraSelector.DEFAULT_BACK_CAMERA,
                        preview,
                        analysis,
                        capture,
                    )
                    imageCapture = capture
                    bound = true
                } catch (error: Exception) {
                    Log.w(TAG, "Не удалось запустить камеру", error)
                    controller.emitError("Не удалось запустить камеру: ${error.message}")
                }
            },
            ContextCompat.getMainExecutor(context),
        )
    }

    fun stopCamera() {
        if (!bound && cameraProvider == null) return
        bound = false
        imageCapture = null
        runCatching { cameraProvider?.unbindAll() }
        cameraProvider = null
        lastQuad = null
        lastDetectionAt = 0L
        candidateQuad = null
        candidateSince = 0L
        overlayView.clearDetection()
        if (lastFound) {
            lastFound = false
            controller.emitDetection(false)
        }
    }

    fun release() {
        released = true
        stopCamera()
        analyzerExecutor.shutdownNow()
        captureExecutor.shutdownNow()
    }

    private fun analyzeFrame(imageProxy: ImageProxy) {
        try {
            val plane = imageProxy.planes[0]
            val buffer = plane.buffer
            val width = imageProxy.width
            val height = imageProxy.height
            if (width < 16 || height < 16) return
            val rowStride = plane.rowStride
            val pixelStride = plane.pixelStride
            val limit = buffer.limit()
            val step = max(1, width / 160)
            val scaledW = max(16, width / step)
            val scaledH = max(16, height / step)
            val luma = ByteArray(scaledW * scaledH)
            var index = 0
            for (sy in 0 until scaledH) {
                val srcY = min(height - 1, sy * step)
                val rowBase = srcY * rowStride
                for (sx in 0 until scaledW) {
                    val srcX = min(width - 1, sx * step)
                    val byteIndex = rowBase + srcX * pixelStride
                    luma[index++] = if (byteIndex < limit) buffer.get(byteIndex) else 0
                }
            }
            val rotation = imageProxy.imageInfo.rotationDegrees
            val detection = DocumentEdgeDetector.detect(luma, scaledW, scaledH)
            mainHandler.post { handleDetection(detection, rotation, width, height) }
        } catch (error: Exception) {
            Log.w(TAG, "Ошибка анализа кадра: ${error.message}")
        } finally {
            imageProxy.close()
        }
    }

    private fun handleDetection(
        quad: DocumentQuad?,
        rotation: Int,
        frameWidth: Int,
        frameHeight: Int,
    ) {
        if (released) return
        lastRotation = rotation
        overlayView.setDetection(quad, rotation, frameWidth, frameHeight)
        val found = quad != null
        if (found != lastFound) {
            lastFound = found
            controller.emitDetection(found)
        }
        val now = SystemClock.elapsedRealtime()
        if (quad == null) {
            lastQuad = null
            candidateQuad = null
            candidateSince = 0L
            return
        }
        lastQuad = quad
        lastDetectionAt = now
        val candidate = candidateQuad
        if (candidate == null || !quad.isStableComparedTo(candidate, 0.035f)) {
            candidateQuad = quad
            candidateSince = now
        }
        if (autoCapture &&
            !captureInProgress &&
            bound &&
            now - lastCaptureAt >= 2500L &&
            candidateSince > 0L &&
            now - candidateSince >= 700L &&
            quad.areaFraction() >= 0.12f
        ) {
            triggerAutoCapture()
        }
    }

    private fun triggerAutoCapture() {
        capturePage { pages, error ->
            if (pages != null && pages.isNotEmpty()) {
                controller.emitPagesCaptured(pages, auto = true)
            } else if (error != null) {
                controller.emitError(error)
            }
        }
    }

    /** Захватывает кадр, выпрямляет документ, применяет фильтр и сохраняет страницы в кэш. */
    fun capturePage(callback: (List<String>?, String?) -> Unit) {
        if (!bound) {
            callback(null, "Камера ещё не готова")
            return
        }
        val capture = imageCapture
        if (capture == null) {
            callback(null, "Модуль захвата недоступен")
            return
        }
        if (captureInProgress) {
            callback(null, "Идёт захват предыдущего кадра")
            return
        }
        captureInProgress = true
        val snapshotFilter = filter
        val snapshotBook = bookMode
        val now = SystemClock.elapsedRealtime()
        val quad = if (lastQuad != null && now - lastDetectionAt <= 2000L) lastQuad else null
        val rotation = lastRotation
        val rawDir = File(context.cacheDir, "scanner/raw").apply { mkdirs() }
        val rawFile = File(rawDir, "raw_${System.currentTimeMillis()}.jpg")
        val outputOptions = ImageCapture.OutputFileOptions.Builder(rawFile).build()
        try {
            capture.takePicture(
                outputOptions,
                captureExecutor,
                object : ImageCapture.OnImageSavedCallback {
                    override fun onImageSaved(outputFileResults: ImageCapture.OutputFileResults) {
                        try {
                            val pages =
                                processCapturedFile(rawFile, snapshotFilter, snapshotBook, quad, rotation)
                            rawFile.delete()
                            mainHandler.post {
                                captureInProgress = false
                                lastCaptureAt = SystemClock.elapsedRealtime()
                                candidateQuad = null
                                candidateSince = 0L
                                callback(pages, null)
                            }
                        } catch (error: Exception) {
                            rawFile.delete()
                            mainHandler.post {
                                captureInProgress = false
                                callback(null, error.message ?: "Не удалось обработать кадр")
                            }
                        }
                    }

                    override fun onError(exception: ImageCaptureException) {
                        rawFile.delete()
                        mainHandler.post {
                            captureInProgress = false
                            callback(null, "Ошибка захвата: ${exception.message}")
                        }
                    }
                },
            )
        } catch (error: Exception) {
            rawFile.delete()
            captureInProgress = false
            callback(null, "Не удалось запустить захват: ${error.message}")
        }
    }

    private fun processCapturedFile(
        rawFile: File,
        snapshotFilter: ScanFilter,
        snapshotBook: Boolean,
        quad: DocumentQuad?,
        rotationDegrees: Int,
    ): List<String> {
        val decoded = decodeUpright(rawFile)
        val pages = ArrayList<Bitmap>()
        try {
            val pixelsQuad =
                if (quad != null) {
                    ScanProcessor.quadToBitmapPixels(
                        quad,
                        rotationDegrees,
                        decoded.width,
                        decoded.height,
                    )
                } else {
                    null
                }
            val rectified = ScanProcessor.rectify(decoded, pixelsQuad, null)
            decoded.recycle()
            if (snapshotBook && rectified.width >= 64) {
                val (left, right) = ScanProcessor.splitBookSpread(rectified)
                rectified.recycle()
                pages.add(left)
                pages.add(right)
            } else {
                pages.add(rectified)
            }
            val pagesDir = File(context.cacheDir, "scanner/pages").apply { mkdirs() }
            val saved = ArrayList<String>()
            for ((index, page) in pages.withIndex()) {
                var current = page
                try {
                    val trimmed = ScanProcessor.trimBorders(current, null)
                    if (trimmed !== current) {
                        current.recycle()
                        current = trimmed
                    }
                    val filtered = ScanProcessor.applyFilter(current, snapshotFilter, null)
                    if (filtered !== current) {
                        current.recycle()
                        current = filtered
                    }
                    val target =
                        File(
                            pagesDir,
                            "page_${System.currentTimeMillis()}_$index.jpg",
                        )
                    FileOutputStream(target).use { output ->
                        val ok = current.compress(Bitmap.CompressFormat.JPEG, 92, output)
                        if (!ok) throw IOException("Не удалось сохранить страницу скана")
                    }
                    saved.add(target.absolutePath)
                } finally {
                    if (!current.isRecycled) current.recycle()
                }
            }
            return saved
        } finally {
            for (page in pages) {
                if (!page.isRecycled) page.recycle()
            }
            if (!decoded.isRecycled) decoded.recycle()
        }
    }

    private fun decodeUpright(file: File): Bitmap {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
            throw IllegalArgumentException("Камера вернула пустой кадр")
        }
        var sample = 1
        val longest = max(bounds.outWidth, bounds.outHeight)
        while (longest / sample > MAX_CAPTURE_SIDE) sample *= 2
        val options =
            BitmapFactory.Options().apply {
                inSampleSize = sample
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
        val decoded =
            BitmapFactory.decodeFile(file.absolutePath, options)
                ?: throw IllegalArgumentException("Не удалось декодировать кадр камеры")
        val orientation =
            runCatching {
                ExifInterface(file.absolutePath)
                    .getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
            }.getOrDefault(ExifInterface.ORIENTATION_NORMAL)
        return applyExifOrientation(decoded, orientation)
    }

    private fun applyExifOrientation(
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
}

/** PlatformView-обёртка для AndroidView(viewType: 'omniforge/scanner_view'). */
class ScannerPlatformView(
    context: Context,
    private val controller: ScannerController,
) : PlatformView {
    private val preview =
        ScannerPreviewView(context, controller).also { controller.attachView(it) }

    override fun getView(): View = preview

    override fun dispose() {
        controller.detachView(preview)
        preview.release()
    }
}
