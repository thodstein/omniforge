package com.thodstein.omniforge

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Log
import androidx.core.content.FileProvider
import com.thodstein.omniforge.image.NativeImageProcessor
import com.thodstein.omniforge.ocr.OcrController
import com.thodstein.omniforge.pdf.PdfToolsController
import com.thodstein.omniforge.scanner.ScannerController
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.UUID

/**
 * Основная Activity OmniForge.
 *
 * Реализует MethodChannel:
 *  - `com.thodstein.omniforge/updater` — установка скачанного APK-обновления через FileProvider
 *    и системный установщик пакетов (с запросом разрешения «Установка неизвестных приложений»);
 *  - `com.thodstein.omniforge/share` — приём файлов из Share Intent (ACTION_SEND / ACTION_SEND_MULTIPLE)
 *    с копированием в кэш приложения и возвратом путей в Dart;
 *  - `com.thodstein.omniforge/image_tools` и `com.thodstein.omniforge/pdf_tools` —
 *    нативные обработчики изображений и PDF (регистрируются контроллерами);
 *  - `com.thodstein.omniforge/ocr` — нативный OCR на ONNX Runtime (детекция DBNet,
 *    классификатор 0°/180°, распознавание строк cyrillic/english; контроллер OcrController).
 *
 * Наследует FlutterFragmentActivity (требование local_auth / BiometricPrompt).
 */
class MainActivity : FlutterFragmentActivity() {
    private companion object {
        const val TAG = "OmniForge"
        const val UPDATER_CHANNEL = "com.thodstein.omniforge/updater"
        const val SHARE_CHANNEL = "com.thodstein.omniforge/share"
        const val APK_MIME_TYPE = "application/vnd.android.package-archive"
    }

    private var pendingInstallPath: String? = null
    private val pendingSharedUris = mutableListOf<Uri>()
    private var scannerController: ScannerController? = null
    private var imageProcessor: NativeImageProcessor? = null
    private var pdfToolsController: PdfToolsController? = null
    private var ocrController: OcrController? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Ресурсы PDFBox-Android (CMap, шрифты, AFM) загружаются из assets приложения.
        PDFBoxResourceLoader.init(applicationContext)
        imageProcessor = NativeImageProcessor(flutterEngine.dartExecutor.binaryMessenger)
        pdfToolsController = PdfToolsController(flutterEngine.dartExecutor.binaryMessenger)
        ocrController = OcrController(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        scannerController = ScannerController(this, flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, UPDATER_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "installApk" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank()) {
                            result.error("BAD_ARGS", "Не указан путь к APK-файлу", null)
                        } else {
                            try {
                                installApk(path, result)
                            } catch (error: Exception) {
                                Log.w(TAG, "Ошибка установки APK", error)
                                result.error("INSTALL_ERROR", error.message ?: "Не удалось запустить установщик", null)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SHARE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "takeSharedFiles" -> result.success(drainSharedFiles())
                    else -> result.notImplemented()
                }
            }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        captureShareIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        captureShareIntent(intent)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        scannerController?.onRequestPermissionsResult(requestCode, grantResults)
    }

    override fun onDestroy() {
        scannerController?.dispose()
        scannerController = null
        imageProcessor?.dispose()
        imageProcessor = null
        pdfToolsController?.dispose()
        pdfToolsController = null
        ocrController?.dispose()
        ocrController = null
        super.onDestroy()
    }

    override fun onResume() {
        super.onResume()
        val pending = pendingInstallPath ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !packageManager.canRequestPackageInstalls()
        ) {
            return
        }
        pendingInstallPath = null
        try {
            launchInstaller(File(pending), null)
        } catch (error: Exception) {
            Log.w(TAG, "Повторная установка APK после выдачи разрешения не удалась", error)
        }
    }

    // ------------------------------------------------------------ updates

    private fun installApk(
        path: String,
        result: MethodChannel.Result,
    ) {
        val updatesDir = File(cacheDir, "updates").canonicalFile
        val apkFile = File(path).canonicalFile
        val insideUpdatesDir =
            apkFile.path == updatesDir.path ||
                apkFile.path.startsWith(updatesDir.path + File.separator)
        if (!apkFile.isFile || !insideUpdatesDir) {
            result.error("BAD_PATH", "APK-файл не найден в каталоге обновлений приложения", null)
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !packageManager.canRequestPackageInstalls()
        ) {
            // Открываем системные настройки «Установка неизвестных приложений» для OmniForge;
            // после возвращения (onResume) установка продолжится автоматически.
            pendingInstallPath = apkFile.path
            val settingsIntent =
                Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName"),
                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(settingsIntent)
            result.success(null)
            return
        }
        launchInstaller(apkFile, result)
    }

    private fun launchInstaller(
        apkFile: File,
        result: MethodChannel.Result?,
    ) {
        val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", apkFile)
        val installIntent =
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, APK_MIME_TYPE)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        try {
            startActivity(installIntent)
            result?.success(null)
        } catch (error: ActivityNotFoundException) {
            Log.w(TAG, "Системный установщик пакетов недоступен", error)
            result?.error("NO_INSTALLER", "Системный установщик пакетов недоступен на устройстве", null)
        }
    }

    // ------------------------------------------------------------- share

    private fun captureShareIntent(intent: Intent?) {
        if (intent == null) return
        when (intent.action) {
            Intent.ACTION_SEND -> {
                val uri = extractSingleStream(intent)
                if (uri != null) pendingSharedUris.add(uri)
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                val uris = extractMultipleStreams(intent)
                if (uris != null) pendingSharedUris.addAll(uris)
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun extractSingleStream(intent: Intent): Uri? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
        }

    @Suppress("DEPRECATION")
    private fun extractMultipleStreams(intent: Intent): List<Uri>? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
        }

    private fun drainSharedFiles(): List<String> {
        val result = mutableListOf<String>()
        val uris = pendingSharedUris.toList()
        pendingSharedUris.clear()
        for (uri in uris) {
            try {
                val copied = copySharedUri(uri)
                if (copied != null) result.add(copied)
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось скопировать файл из Share Intent: $uri", error)
            }
        }
        return result
    }

    private fun copySharedUri(uri: Uri): String? {
        val directory = File(cacheDir, "shared_inbox/${UUID.randomUUID()}").apply { mkdirs() }
        val name = resolveDisplayName(uri) ?: "shared_${System.currentTimeMillis()}"
        val safeName =
            name
                .replace(Regex("[\\\\/:*?\"<>|]"), "_")
                .take(120)
                .ifBlank { "shared_file" }
        val target = File(directory, safeName)
        val input = contentResolver.openInputStream(uri) ?: return null
        input.use { source ->
            FileOutputStream(target).use { output -> source.copyTo(output) }
        }
        return target.absolutePath
    }

    private fun resolveDisplayName(uri: Uri): String? {
        if (uri.scheme == "content") {
            try {
                contentResolver
                    .query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                    ?.use { cursor ->
                        if (cursor.moveToFirst()) {
                            val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                            if (index >= 0) return cursor.getString(index)
                        }
                    }
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось определить имя файла из content:// URI", error)
            }
        }
        return uri.lastPathSegment?.substringAfterLast('/')?.takeIf { it.isNotBlank() }
    }
}
