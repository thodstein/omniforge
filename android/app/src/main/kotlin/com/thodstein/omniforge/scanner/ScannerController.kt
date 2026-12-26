package com.thodstein.omniforge.scanner

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.pdf.PdfDocument
import android.net.Uri
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.min

/**
 * Нативный координатор мобильного сканера документов OmniForge (Android).
 *
 * Каналы:
 *  - `com.thodstein.omniforge/scanner` — команды (разрешение камеры, настройки
 *    фильтра/разворота/автоспуска, захват, сборка PDF);
 *  - `com.thodstein.omniforge/scanner_events` — события (найдены ли границы,
 *    автосохранённые страницы, ошибки);
 *  - PlatformView `omniforge/scanner_view` — предпросмотр CameraX с оверлеем
 *    детекции четырёхугольника.
 */
class ScannerController(
    val activity: FlutterFragmentActivity,
    flutterEngine: FlutterEngine,
) : MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {
    companion object {
        const val METHOD_CHANNEL = "com.thodstein.omniforge/scanner"
        const val EVENT_CHANNEL = "com.thodstein.omniforge/scanner_events"
        const val VIEW_TYPE = "omniforge/scanner_view"
        private const val REQUEST_CAMERA = 4107
        private const val TAG = "OmniForgeScanner"
    }

    private val messenger = flutterEngine.dartExecutor.binaryMessenger
    private val mainHandler = Handler(Looper.getMainLooper())
    private val exportExecutor = Executors.newSingleThreadExecutor()
    private val methodChannel = MethodChannel(messenger, METHOD_CHANNEL)
    private val eventChannel = EventChannel(messenger, EVENT_CHANNEL)
    private var eventSink: EventChannel.EventSink? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var activeView: ScannerPreviewView? = null
    private var filter = ScanFilter.ORIGINAL
    private var bookMode = false
    private var autoCapture = true
    private var disposed = false

    init {
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            VIEW_TYPE,
            ScannerViewFactory(this),
        )
    }

    fun attachView(view: ScannerPreviewView) {
        if (disposed) return
        activeView = view
        view.updateSettings(filter, bookMode, autoCapture)
    }

    fun detachView(view: ScannerPreviewView) {
        if (activeView === view) activeView = null
    }

    fun hasCameraPermission(): Boolean =
        ContextCompat.checkSelfPermission(activity, Manifest.permission.CAMERA) ==
            PackageManager.PERMISSION_GRANTED

    override fun onMethodCall(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        if (disposed) {
            result.error("STOPPED", "Сканер остановлен", null)
            return
        }
        when (call.method) {
            "isSupported" -> result.success(true)
            "hasPermission" -> result.success(hasCameraPermission())
            "requestPermission" -> requestCameraPermission(result)
            "start" -> {
                applySettings(call.arguments as? Map<*, *>)
                activeView?.updateSettings(filter, bookMode, autoCapture)
                activeView?.startCameraIfPermitted()
                result.success(null)
            }
            "updateSettings" -> {
                applySettings(call.arguments as? Map<*, *>)
                activeView?.updateSettings(filter, bookMode, autoCapture)
                result.success(null)
            }
            "stop" -> {
                activeView?.stopCamera()
                result.success(null)
            }
            "capture" -> {
                val view = activeView
                if (view == null) {
                    result.error("NO_VIEW", "Камера ещё не инициализирована", null)
                } else {
                    view.capturePage { pages, error ->
                        if (pages != null) {
                            result.success(pages)
                        } else {
                            result.error(
                                "CAPTURE_FAILED",
                                error ?: "Не удалось выполнить захват",
                                null,
                            )
                        }
                    }
                }
            }
            "exportPdf" -> exportPdf(call.arguments as? Map<*, *>, result)
            "openAppSettings" -> {
                openAppSettings()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun applySettings(args: Map<*, *>?) {
        if (args == null) return
        filter = ScanFilter.fromWire(args["filter"] as? String)
        bookMode = args["bookMode"] as? Boolean ?: false
        autoCapture = args["autoCapture"] as? Boolean ?: true
    }

    private fun requestCameraPermission(result: MethodChannel.Result) {
        if (hasCameraPermission()) {
            result.success(true)
            return
        }
        pendingPermissionResult?.success(false)
        pendingPermissionResult = result
        ActivityCompat.requestPermissions(
            activity,
            arrayOf(Manifest.permission.CAMERA),
            REQUEST_CAMERA,
        )
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        grantResults: IntArray,
    ) {
        if (requestCode != REQUEST_CAMERA) return
        val granted =
            grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        pendingPermissionResult?.success(granted)
        pendingPermissionResult = null
        if (granted) activeView?.startCameraIfPermitted()
    }

    private fun openAppSettings() {
        try {
            val intent =
                Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.fromParts("package", activity.packageName, null),
                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            activity.startActivity(intent)
        } catch (error: Exception) {
            Log.w(TAG, "Не удалось открыть настройки приложения", error)
        }
    }

    private fun exportPdf(
        args: Map<*, *>?,
        result: MethodChannel.Result,
    ) {
        val rawPaths = args?.get("paths") as? List<*>
        val paths = rawPaths?.mapNotNull { (it as? String)?.takeIf(String::isNotBlank) } ?: emptyList()
        if (paths.isEmpty()) {
            result.error("BAD_ARGS", "Список страниц скана пуст", null)
            return
        }
        val pagesDir = File(activity.cacheDir, "scanner/pages").canonicalFile
        val files = ArrayList<File>()
        for (path in paths) {
            val file = File(path).canonicalFile
            val insidePages =
                file.path.startsWith(pagesDir.path + File.separator)
            if (!file.isFile || !insidePages) {
                result.error("BAD_PATH", "Страница скана не найдена в кэше приложения", null)
                return
            }
            files.add(file)
        }
        exportExecutor.execute {
            try {
                val output = buildPdf(files)
                mainHandler.post { result.success(output) }
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось собрать PDF", error)
                mainHandler.post {
                    result.error(
                        "PDF_ERROR",
                        error.message ?: "Не удалось собрать PDF",
                        null,
                    )
                }
            }
        }
    }

    private fun buildPdf(files: List<File>): String {
        val document = PdfDocument()
        try {
            for ((index, file) in files.withIndex()) {
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(file.absolutePath, bounds)
                if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
                    throw IOException("Повреждённая страница: ${file.name}")
                }
                var sample = 1
                val longest = max(bounds.outWidth, bounds.outHeight)
                while (longest / sample > 2200) sample *= 2
                val options =
                    BitmapFactory.Options().apply {
                        inSampleSize = sample
                        inPreferredConfig = Bitmap.Config.ARGB_8888
                    }
                val bitmap =
                    BitmapFactory.decodeFile(file.absolutePath, options)
                        ?: throw IOException("Не удалось декодировать ${file.name}")
                try {
                    val pageInfo = PdfDocument.PageInfo.Builder(595, 842, index + 1).create()
                    val page = document.startPage(pageInfo)
                    val canvas = page.canvas
                    canvas.drawColor(Color.WHITE)
                    val margin = 24f
                    val availW = 595f - margin * 2f
                    val availH = 842f - margin * 2f
                    val scale = min(availW / bitmap.width, availH / bitmap.height)
                    val dw = bitmap.width * scale
                    val dh = bitmap.height * scale
                    val left = (595f - dw) / 2f
                    val top = (842f - dh) / 2f
                    canvas.drawBitmap(
                        bitmap,
                        null,
                        RectF(left, top, left + dw, top + dh),
                        Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG),
                    )
                    document.finishPage(page)
                } finally {
                    bitmap.recycle()
                }
            }
            val baseDir =
                activity.getExternalFilesDir(Environment.DIRECTORY_DOCUMENTS)
                    ?: File(activity.filesDir, "documents")
            val outDir = File(baseDir, "scans").apply { mkdirs() }
            val output = File(outDir, "scan_${System.currentTimeMillis()}.pdf")
            FileOutputStream(output).use { stream -> document.writeTo(stream) }
            return output.absolutePath
        } finally {
            document.close()
        }
    }

    override fun onListen(
        arguments: Any?,
        events: EventChannel.EventSink?,
    ) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    private fun emit(payload: Map<String, Any?>) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post { emit(payload) }
            return
        }
        if (disposed) return
        eventSink?.success(payload)
    }

    fun emitDetection(found: Boolean) {
        emit(mapOf("type" to "detection", "found" to found))
    }

    fun emitPagesCaptured(
        paths: List<String>,
        auto: Boolean,
    ) {
        emit(
            mapOf(
                "type" to "pageCaptured",
                "paths" to paths,
                "auto" to auto,
            ),
        )
    }

    fun emitError(message: String) {
        emit(mapOf("type" to "error", "message" to message))
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        pendingPermissionResult?.success(false)
        pendingPermissionResult = null
        activeView?.let {
            detachView(it)
            it.release()
        }
        exportExecutor.shutdownNow()
        eventSink = null
    }
}

/** Фабрика PlatformView предпросмотра сканера. */
class ScannerViewFactory(
    private val controller: ScannerController,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(
        context: Context,
        viewId: Int,
        args: Any?,
    ): PlatformView = ScannerPlatformView(context, controller)
}
