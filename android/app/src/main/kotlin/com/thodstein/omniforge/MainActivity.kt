package com.thodstein.omniforge

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Log
import android.webkit.MimeTypeMap
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import com.thodstein.omniforge.image.NativeImageProcessor
import com.thodstein.omniforge.ocr.OcrController
import com.thodstein.omniforge.pdf.PdfToolsController
import com.thodstein.omniforge.scanner.ScannerController
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.util.Locale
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
 *    классификатор 0°/180°, распознавание строк cyrillic/english; контроллер OcrController);
 *  - `com.thodstein.omniforge/foreground` — Foreground Service длительных задач
 *    (`ping`, `start`, `update`, `stop`, `takeOpenScanner`) и событие
 *    `onOpenScanner` при запуске сканера из плитки быстрых настроек;
 *  - `com.thodstein.omniforge/external` — внешние пользовательские Intent Actions
 *    (`RUN_PIPELINE`, `CONVERT`, `OCR`): события `onIntent` (JSON-строка) и
 *    очередь `takePending`/`ping` (перенос через `ExternalIntentParser`);
 *  - `com.thodstein.omniforge/provider` — нативная сторона read-only
 *    ContentProvider (`ProviderBridge`): метод `query` вызывается в Dart-обёртке
 *    `AndroidContentProviderBridge`.
 *
 * Наследует FlutterFragmentActivity (требование local_auth / BiometricPrompt).
 */
class MainActivity : FlutterFragmentActivity() {
    private companion object {
        const val TAG = "OmniForge"
        const val UPDATER_CHANNEL = "com.thodstein.omniforge/updater"
        const val SHARE_CHANNEL = "com.thodstein.omniforge/share"
        const val FOREGROUND_CHANNEL = "com.thodstein.omniforge/foreground"
        const val EXTERNAL_CHANNEL = "com.thodstein.omniforge/external"
        const val APK_MIME_TYPE = "application/vnd.android.package-archive"
        const val EXTERNAL_INBOX_DIR = "external_inbox"
        const val MAX_EXTERNAL_FILE_BYTES = 200L * 1024L * 1024L
        const val COPY_BUFFER_SIZE = 64 * 1024
        val UNSAFE_INBOX_CHARS = Regex("[\\\\/:*?\"<>|\\x00-\\x1F\\x7F]")
    }

    private data class ForegroundArgs(
        val title: String?,
        val text: String?,
        val progress: Int?,
    )

    private var pendingInstallPath: String? = null
    private val pendingSharedUris = mutableListOf<Uri>()
    private var scannerController: ScannerController? = null
    private var imageProcessor: NativeImageProcessor? = null
    private var pdfToolsController: PdfToolsController? = null
    private var ocrController: OcrController? = null
    private var foregroundChannel: MethodChannel? = null
    private var foregroundDartReady = false
    private var pendingOpenScanner = false
    private var externalChannel: MethodChannel? = null
    private var externalDartReady = false
    private val pendingExternalIntents = ArrayDeque<String>()
    private var providerChannel: MethodChannel? = null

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

        val foreground = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FOREGROUND_CHANNEL)
        foregroundChannel = foreground
        foreground.setMethodCallHandler { call, result -> handleForegroundCall(call, result) }

        val external = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, EXTERNAL_CHANNEL)
        externalChannel = external
        externalDartReady = false
        external.setMethodCallHandler { call, result -> handleExternalCall(call, result) }

        val provider = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, ProviderBridge.CHANNEL)
        providerChannel = provider
        ProviderBridge.attach(provider)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        captureShareIntent(intent)
        handleOpenScannerIntent(intent)
        handleExternalIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        captureShareIntent(intent)
        handleOpenScannerIntent(intent)
        handleExternalIntent(intent)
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
        foregroundChannel?.setMethodCallHandler(null)
        foregroundChannel = null
        foregroundDartReady = false
        externalChannel?.setMethodCallHandler(null)
        externalChannel = null
        externalDartReady = false
        pendingExternalIntents.clear()
        providerChannel?.setMethodCallHandler(null)
        ProviderBridge.detach(providerChannel)
        providerChannel = null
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

    // -------------------------------------------------------- foreground service

    private fun handleForegroundCall(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        when (call.method) {
            "ping" ->
                result.success(
                    mapOf(
                        "available" to true,
                        "platform" to "android",
                        "openScannerPending" to pendingOpenScanner,
                    ),
                )
            "takeOpenScanner" -> {
                foregroundDartReady = true
                val hadPending = pendingOpenScanner
                pendingOpenScanner = false
                result.success(hadPending)
            }
            "start", "update" -> {
                foregroundDartReady = true
                val args = parseForegroundArgs(call)
                if (args == null) {
                    result.error(
                        "BAD_ARGS",
                        "Ожидается объект {title?, text?, progress?} с корректными типами полей",
                        null,
                    )
                    return
                }
                try {
                    val intent =
                        if (call.method == "start") {
                            ForegroundService.startIntent(this, args.title, args.text, args.progress)
                        } else {
                            ForegroundService.updateIntent(this, args.title, args.text, args.progress)
                        }
                    ContextCompat.startForegroundService(this, intent)
                    result.success(true)
                } catch (error: Exception) {
                    Log.w(TAG, "Не удалось запустить фоновый сервис задач", error)
                    result.error(
                        "ENGINE_ERROR",
                        error.message ?: "Не удалось запустить фоновый сервис задач",
                        null,
                    )
                }
            }
            "stop" ->
                try {
                    foregroundDartReady = true
                    startService(ForegroundService.stopIntent(this))
                    result.success(true)
                } catch (error: Exception) {
                    Log.w(TAG, "Не удалось остановить фоновый сервис задач", error)
                    result.error(
                        "ENGINE_ERROR",
                        error.message ?: "Не удалось остановить фоновый сервис задач",
                        null,
                    )
                }
            else -> result.notImplemented()
        }
    }

    private fun parseForegroundArgs(call: MethodCall): ForegroundArgs? {
        val raw = call.arguments ?: return ForegroundArgs(null, null, null)
        val args = raw as? Map<*, *> ?: return null
        val title =
            when (val value = args["title"]) {
                null -> null
                is String -> value
                else -> return null
            }
        val text =
            when (val value = args["text"]) {
                null -> null
                is String -> value
                else -> return null
            }
        val progress =
            when (val value = args["progress"]) {
                null -> null
                is Int -> value
                is Long -> value.coerceIn(Int.MIN_VALUE.toLong(), Int.MAX_VALUE.toLong()).toInt()
                else -> return null
            }
        return ForegroundArgs(title, text, progress)
    }

    private fun handleOpenScannerIntent(intent: Intent?) {
        if (intent?.action != ACTION_OPEN_SCANNER) return
        // Сбрасываем действие, чтобы повторное создание Activity не открывало
        // сканер заново без явного нажатия плитки.
        intent.action = null
        pendingOpenScanner = true
        deliverOpenScanner()
    }

    private fun deliverOpenScanner() {
        if (!pendingOpenScanner || !foregroundDartReady) return
        val channel = foregroundChannel ?: return
        pendingOpenScanner = false
        try {
            channel.invokeMethod("onOpenScanner", null)
        } catch (error: Exception) {
            pendingOpenScanner = true
            Log.w(TAG, "Не удалось передать событие открытия сканера в Dart", error)
        }
    }

    // ------------------------------------------------------ external intents

    private fun handleExternalCall(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        when (call.method) {
            "ping" -> {
                externalDartReady = true
                result.success(
                    mapOf(
                        "available" to true,
                        "platform" to "android",
                        "pendingCount" to pendingExternalIntents.size,
                    ),
                )
            }
            "takePending" -> {
                externalDartReady = true
                val items = pendingExternalIntents.toList()
                pendingExternalIntents.clear()
                result.success(items)
            }
            else -> result.notImplemented()
        }
    }

    /**
     * Обрабатывает внешние пользовательские Intent Actions (`RUN_PIPELINE`, `CONVERT`, `OCR`).
     *
     * `content://` потоки копируются в `cache/external_inbox/<uuid>/<безопасное имя>`
     * с лимитом [MAX_EXTERNAL_FILE_BYTES]; `file://` и обычные пути проверяются на
     * существование файла. После нормализации и валидации [ExternalIntentParser]
     * событие передаётся в Dart (`onIntent`) либо ставится в очередь до `takePending`.
     * Action/extras/data сбрасываются сразу, чтобы не обработать Intent повторно.
     */
    private fun handleExternalIntent(intent: Intent?) {
        if (intent == null) return
        val action = intent.action ?: return
        if (!ExternalIntentParser.isHandledAction(action)) return
        val extras = readIntentExtras(intent)
        val streamUris = extractExternalStreamUris(intent).distinctBy { it.toString() }
        val dataUri = intent.data
        intent.action = null
        intent.replaceExtras(null)
        intent.data = null
        intent.clipData = null

        val copiedFiles = ArrayList<File>()
        val streamPaths = ArrayList<String>()
        for (uri in streamUris) {
            val resolved = resolveExternalUri(uri, copiedFiles)
            if (resolved != null) {
                streamPaths.add(resolved)
            } else {
                Log.w(TAG, "Пропущен файл из EXTRA_STREAM внешнего Intent: $uri")
            }
        }
        val dataPath = dataUri?.let { resolveExternalUri(it, copiedFiles) }
        when (val result = ExternalIntentParser.parse(action, extras, streamPaths, dataPath)) {
            is ExternalIntentParseResult.NotHandled -> cleanupCopiedFiles(copiedFiles)
            is ExternalIntentParseResult.Invalid -> {
                Log.w(TAG, "Внешний Intent отклонён (${result.code}): ${result.message}")
                cleanupCopiedFiles(copiedFiles)
            }
            is ExternalIntentParseResult.Parsed -> {
                val resolvedPaths = ArrayList<String>()
                val seen = LinkedHashSet<String>()
                for (rawPath in result.intent.paths) {
                    val resolved = resolveExternalPath(rawPath, copiedFiles)
                    if (resolved == null) {
                        Log.w(TAG, "Файл внешнего Intent недоступен и пропущен")
                        continue
                    }
                    if (seen.add(resolved)) resolvedPaths.add(resolved)
                }
                if (resolvedPaths.isEmpty()) {
                    Log.w(TAG, "Внешний Intent ${result.intent.type.wireName} не содержит доступных файлов")
                    cleanupCopiedFiles(copiedFiles)
                    return
                }
                deliverExternalIntent(result.intent.copy(paths = resolvedPaths).toJson())
            }
        }
    }

    private fun deliverExternalIntent(json: String) {
        val channel = externalChannel
        if (!externalDartReady || channel == null) {
            pendingExternalIntents.addLast(json)
            return
        }
        try {
            channel.invokeMethod("onIntent", json)
        } catch (error: Exception) {
            pendingExternalIntents.addLast(json)
            Log.w(TAG, "Не удалось передать внешний Intent в Dart", error)
        }
    }

    @Suppress("DEPRECATION")
    private fun readIntentExtras(intent: Intent): Map<String, Any?> {
        val bundle = intent.extras ?: return emptyMap()
        val extras = LinkedHashMap<String, Any?>()
        for (key in bundle.keySet()) {
            extras[key] = bundle.get(key)
        }
        return extras
    }

    @Suppress("DEPRECATION")
    private fun extractExternalStreamUris(intent: Intent): List<Uri> {
        val raw = intent.extras?.get(ExternalIntentParser.EXTRA_STREAM) ?: return emptyList()
        val uris = ArrayList<Uri>()
        when (raw) {
            is Uri -> uris.add(raw)
            is Array<*> -> for (item in raw) if (item is Uri) uris.add(item)
            is Iterable<*> -> for (item in raw) if (item is Uri) uris.add(item)
        }
        return uris
    }

    private fun resolveExternalPath(
        raw: String,
        copied: MutableList<File>,
    ): String? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        val lower = trimmed.lowercase(Locale.ROOT)
        return when {
            lower.startsWith("content://") -> resolveExternalUri(Uri.parse(trimmed), copied)
            lower.startsWith("file://") -> resolveExternalUri(Uri.parse(trimmed), copied)
            trimmed.contains("://") -> {
                Log.w(TAG, "Неподдерживаемая схема URI во внешнем Intent: $trimmed")
                null
            }
            else -> validateLocalFile(trimmed)
        }
    }

    private fun resolveExternalUri(
        uri: Uri,
        copied: MutableList<File>,
    ): String? =
        when (uri.scheme?.lowercase(Locale.ROOT)) {
            "content" -> copyExternalUri(uri, copied)
            "file", null -> validateLocalFile(uri.path)
            else -> {
                Log.w(TAG, "Неподдерживаемая схема URI во внешнем Intent: ${uri.scheme}")
                null
            }
        }

    private fun validateLocalFile(path: String?): String? {
        val raw = path?.trim()
        if (raw.isNullOrEmpty()) return null
        val file =
            try {
                File(raw).canonicalFile
            } catch (error: Exception) {
                Log.w(TAG, "Некорректный путь во внешнем Intent: $raw", error)
                return null
            }
        if (!file.isFile) {
            Log.w(TAG, "Файл из внешнего Intent не найден: $raw")
            return null
        }
        return file.absolutePath
    }

    private fun copyExternalUri(
        uri: Uri,
        copied: MutableList<File>,
    ): String? {
        val directory = File(cacheDir, "$EXTERNAL_INBOX_DIR/${UUID.randomUUID()}").apply { mkdirs() }
        val name = sanitizeInboxName(resolveDisplayName(uri)) ?: buildFallbackInboxName(uri)
        val target = File(directory, name)
        var success = false
        try {
            val input =
                contentResolver.openInputStream(uri) ?: run {
                    Log.w(TAG, "Не удалось открыть поток внешнего Intent: $uri")
                    return null
                }
            input.use { source ->
                FileOutputStream(target).use { output ->
                    if (!copyWithLimit(source, output)) {
                        Log.w(TAG, "Файл из внешнего Intent превышает лимит $MAX_EXTERNAL_FILE_BYTES байт")
                        return null
                    }
                }
            }
            success = true
            copied.add(target)
            return target.absolutePath
        } catch (error: Exception) {
            Log.w(TAG, "Не удалось скопировать файл из внешнего Intent: $uri", error)
            return null
        } finally {
            if (!success) {
                target.delete()
                directory.delete()
            }
        }
    }

    private fun copyWithLimit(
        source: InputStream,
        target: OutputStream,
    ): Boolean {
        val buffer = ByteArray(COPY_BUFFER_SIZE)
        var total = 0L
        while (true) {
            val read = source.read(buffer)
            if (read < 0) break
            if (read == 0) continue
            total += read
            if (total > MAX_EXTERNAL_FILE_BYTES) return false
            target.write(buffer, 0, read)
        }
        return true
    }

    private fun sanitizeInboxName(value: String?): String? {
        val trimmed = value?.trim().orEmpty()
        if (trimmed.isEmpty()) return null
        val cleaned = trimmed.replace(UNSAFE_INBOX_CHARS, "_").trim('.').take(120)
        return cleaned.ifBlank { null }
    }

    private fun buildFallbackInboxName(uri: Uri): String {
        val mime =
            try {
                contentResolver.getType(uri)
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось определить MIME-тип внешнего файла", error)
                null
            }
        val extension =
            mime
                ?.let { MimeTypeMap.getSingleton().getExtensionFromMimeType(it) }
                ?.lowercase(Locale.ROOT)
                ?.filter { it in 'a'..'z' || it in '0'..'9' }
                ?.take(12)
                ?.takeIf { it.isNotEmpty() }
                ?: "bin"
        return "intent_${System.currentTimeMillis()}.$extension"
    }

    private fun cleanupCopiedFiles(files: List<File>) {
        for (file in files) {
            try {
                file.delete()
                file.parentFile?.delete()
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось удалить временный файл внешнего Intent: ${file.name}", error)
            }
        }
    }
}
