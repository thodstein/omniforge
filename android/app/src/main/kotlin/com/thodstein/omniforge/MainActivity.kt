package com.thodstein.omniforge

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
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
import java.util.Locale
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

/**
 * Основная Activity OmniForge.
 *
 * Реализует MethodChannel:
 *  - `com.thodstein.omniforge/updater` — установка скачанного APK-обновления через FileProvider
 *    и системный установщик пакетов (с запросом разрешения «Установка неизвестных приложений»);
 *  - `com.thodstein.omniforge/share` — приём файлов из Share/View Intent (ACTION_SEND /
 *    ACTION_SEND_MULTIPLE / ACTION_VIEW для content:// и file://) с копированием в кэш
 *    приложения (лимиты [InboxPolicy], вне главного потока) и возвратом путей в Dart;
 *  - `com.thodstein.omniforge/image_tools` и `com.thodstein.omniforge/pdf_tools` —
 *    нативные обработчики изображений и PDF (регистрируются контроллерами);
 *  - `com.thodstein.omniforge/ocr` — нативный OCR на ONNX Runtime (детекция DBNet,
 *    классификатор 0°/180°, распознавание строк cyrillic/english; контроллер OcrController);
 *  - `com.thodstein.omniforge/foreground` — Foreground Service длительных задач
 *    (`ping`, `start`, `update`, `stop`, `takeOpenScanner`) и событие
 *    `onOpenScanner` при запуске сканера из плитки/внешнего Intent;
 *  - `com.thodstein.omniforge/quick_actions` — быстрые действия ярлыков и плитки
 *    «Инструменты» (`OPEN_TOOL` + `open_tool`, методы `ping`, `takePendingTool`,
 *    событие `onOpenTool`);
 *  - `com.thodstein.omniforge/external` — внешние пользовательские Intent Actions
 *    (`RUN_PIPELINE`, `CONVERT`, `OCR` и легаси-aliases `com.omniforge.action.*`) и
 *    Deep Link `omniforge://pipeline/...`: события `onIntent` (JSON-строка),
 *    очередь `takePending`/`ping` и возврат результата `completeExternalAction`
 *    (через трамплин [ExternalActionActivity] и [ExternalRequestBridge]);
 *    копирование входов идёт вне главного потока;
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
        const val SHARED_INBOX_DIR = "shared_inbox"
        const val REQUEST_NOTIFICATION_PERMISSION = 4203
        const val MAX_PENDING_EXTERNAL_INTENTS = 64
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
    private var quickActionsChannel: MethodChannel? = null
    private var quickActionsDartReady = false
    private var pendingQuickTool: String? = null
    private var externalChannel: MethodChannel? = null
    private var externalDartReady = false
    private val pendingExternalIntents = ArrayDeque<String>()
    private var providerChannel: MethodChannel? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor =
        Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "omniforge-intent-io").apply { isDaemon = true }
        }
    private var notificationPermissionRequested = false

    @Volatile
    private var destroyed = false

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
                    "takeSharedFiles" -> takeSharedFilesAsync(result)
                    else -> result.notImplemented()
                }
            }

        val foreground = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FOREGROUND_CHANNEL)
        foregroundChannel = foreground
        foreground.setMethodCallHandler { call, result -> handleForegroundCall(call, result) }

        val quickActions = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, QuickActions.CHANNEL)
        quickActionsChannel = quickActions
        quickActionsDartReady = false
        quickActions.setMethodCallHandler { call, result -> handleQuickActionsCall(call, result) }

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
        destroyed = false
        executeIo { cleanupStaleExternalInbox() }
        captureShareIntent(intent)
        handleOpenScannerIntent(intent)
        handleQuickActionIntent(intent)
        handleExternalIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        captureShareIntent(intent)
        handleOpenScannerIntent(intent)
        handleQuickActionIntent(intent)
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
        destroyed = true
        try {
            ioExecutor.shutdownNow()
        } catch (error: Throwable) {
            Log.w(TAG, "Не удалось остановить исполнитель фоновой обработки Intent", error)
        }
        pendingSharedUris.clear()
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
        quickActionsChannel?.setMethodCallHandler(null)
        quickActionsChannel = null
        quickActionsDartReady = false
        pendingQuickTool = null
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
        try {
            when (intent.action) {
                Intent.ACTION_SEND -> {
                    val uri = extractSingleStream(intent)
                    if (uri != null) pendingSharedUris.add(uri)
                }
                Intent.ACTION_SEND_MULTIPLE -> {
                    val uris = extractMultipleStreams(intent)
                    if (uris != null) pendingSharedUris.addAll(uris)
                }
                Intent.ACTION_VIEW -> {
                    val data = intent.data ?: return
                    val scheme = data.scheme?.lowercase(Locale.ROOT)
                    if (scheme == "content" || scheme == "file") {
                        pendingSharedUris.add(data)
                    }
                }
            }
        } catch (error: Throwable) {
            Log.w(TAG, "Не удалось разобрать входящий файловый Intent", error)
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

    /**
     * Забирает накопленные Share/View URI и копирует их в `cache/shared_inbox`
     * на отдельном потоке, возвращая пути в Dart через `result.success` на главном.
     */
    private fun takeSharedFilesAsync(result: MethodChannel.Result) {
        if (destroyed) {
            pendingSharedUris.clear()
            safeResultSuccess(result, emptyList<String>())
            return
        }
        val uris = pendingSharedUris.toList()
        pendingSharedUris.clear()
        val accepted =
            executeIo {
                val copiedFiles = ArrayList<File>()
                val paths = ArrayList<String>()
                try {
                    val budget = InboxPolicy.shareBudget()
                    for (uri in uris) {
                        if (destroyed) break
                        val copied = copySharedUri(uri, budget, copiedFiles)
                        if (copied != null) paths.add(copied)
                    }
                } catch (error: Throwable) {
                    Log.w(TAG, "Не удалось скопировать файлы входящего Share Intent", error)
                }
                postToMain {
                    if (destroyed || isFinishing) {
                        cleanupCopiedFiles(copiedFiles)
                        safeResultSuccess(result, emptyList<String>())
                    } else {
                        try {
                            result.success(paths)
                        } catch (error: Throwable) {
                            Log.w(TAG, "Не удалось вернуть файлы Share Intent в Dart", error)
                            cleanupCopiedFiles(copiedFiles)
                        }
                    }
                }
            }
        if (!accepted) {
            safeResultSuccess(result, emptyList<String>())
        }
    }

    private fun copySharedUri(
        uri: Uri,
        budget: InboxPolicy.CopyBudget,
        copied: MutableList<File>,
    ): String? {
        if (!budget.canAcceptFile()) {
            Log.w(TAG, "Превышен лимит числа или суммарного объёма файлов Share Intent")
            return null
        }
        val directory = File(cacheDir, "$SHARED_INBOX_DIR/${UUID.randomUUID()}").apply { mkdirs() }
        val name = resolveDisplayName(uri) ?: "shared_${System.currentTimeMillis()}"
        val safeName =
            name
                .replace(Regex("[\\\\/:*?\"<>|]"), "_")
                .take(120)
                .ifBlank { "shared_file" }
        val target = File(directory, safeName)
        var success = false
        try {
            val input =
                contentResolver.openInputStream(uri) ?: run {
                    Log.w(TAG, "Не удалось открыть поток Share Intent")
                    return null
                }
            input.use { source ->
                FileOutputStream(target).use { output ->
                    if (!InboxPolicy.copyWithBudget(source, output, budget)) {
                        Log.w(
                            TAG,
                            "Файл Share Intent превышает лимит ${InboxPolicy.MAX_SHARE_FILE_BYTES} байт или общий лимит",
                        )
                        return null
                    }
                }
            }
            success = true
            copied.add(target)
            return target.absolutePath
        } catch (error: Exception) {
            Log.w(TAG, "Не удалось скопировать файл Share Intent", error)
            return null
        } finally {
            if (!success) {
                deleteInboxArtifacts(target, directory, "Share Intent")
            }
        }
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
                    requestNotificationPermissionIfNeeded()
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
            "stop" -> {
                foregroundDartReady = true
                try {
                    // stopService безопасен из фона (в отличие от startService на Android 8+);
                    // ForegroundService.onDestroy снимает уведомление через stopForeground.
                    stopService(Intent(this, ForegroundService::class.java))
                    result.success(true)
                } catch (error: Throwable) {
                    Log.w(TAG, "Не удалось остановить фоновый сервис задач", error)
                    result.error(
                        "ENGINE_ERROR",
                        error.message ?: "Не удалось остановить фоновый сервис задач",
                        null,
                    )
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (notificationPermissionRequested) return
        try {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
            ) {
                return
            }
            if (isFinishing || isDestroyed) return
            notificationPermissionRequested = true
            requestPermissions(
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                REQUEST_NOTIFICATION_PERMISSION,
            )
        } catch (error: Throwable) {
            notificationPermissionRequested = false
            Log.w(TAG, "Не удалось запросить разрешение на уведомления", error)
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
        if (intent == null) return
        try {
            val action = intent.action ?: return
            if (!ExternalIntentParser.isOpenScannerAction(action)) return
            // Сбрасываем действие, чтобы повторное создание Activity не открывало
            // сканер заново без явного нажатия плитки/внешнего Intent.
            intent.action = null
            pendingOpenScanner = true
            deliverOpenScanner()
        } catch (error: Throwable) {
            Log.w(TAG, "Не удалось обработать Intent открытия сканера", error)
        }
    }

    private fun deliverOpenScanner() {
        if (!pendingOpenScanner || !foregroundDartReady) return
        val channel = foregroundChannel ?: return
        pendingOpenScanner = false
        try {
            channel.invokeMethod("onOpenScanner", null)
        } catch (error: Throwable) {
            pendingOpenScanner = true
            Log.w(TAG, "Не удалось передать событие открытия сканера в Dart", error)
        }
    }

    // --------------------------------------------------------- quick actions

    private fun handleQuickActionsCall(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        when (call.method) {
            "ping" -> {
                quickActionsDartReady = true
                result.success(
                    mapOf(
                        "available" to true,
                        "platform" to "android",
                        "pendingTool" to pendingQuickTool,
                    ),
                )
            }
            "takePendingTool" -> {
                quickActionsDartReady = true
                val tool = pendingQuickTool
                pendingQuickTool = null
                result.success(tool)
            }
            else -> result.notImplemented()
        }
    }

    /**
     * Обрабатывает Intent ярлыка/плитки «Инструменты» (`OPEN_TOOL` + `open_tool`).
     * Значение сохраняется до готовности Dart (холодный запуск) либо сразу
     * доставляется событием `onOpenTool` (тёплый запуск). Action/extra
     * сбрасываются, чтобы повторное создание Activity не открывало инструмент
     * заново.
     */
    private fun handleQuickActionIntent(intent: Intent?) {
        if (intent == null) return
        try {
            val extra =
                try {
                    intent.getStringExtra(QuickActions.EXTRA_OPEN_TOOL)
                } catch (error: Throwable) {
                    Log.w(TAG, "Не удалось прочитать extra быстрого действия", error)
                    null
                }
            val tool = QuickActions.parseOpenTool(intent.action, extra) ?: return
            try {
                intent.action = null
                intent.removeExtra(QuickActions.EXTRA_OPEN_TOOL)
            } catch (error: Throwable) {
                Log.w(TAG, "Не удалось сбросить обработанный Intent быстрого действия", error)
            }
            pendingQuickTool = tool
            deliverQuickTool()
        } catch (error: Throwable) {
            Log.w(TAG, "Не удалось обработать Intent быстрого действия", error)
        }
    }

    private fun deliverQuickTool() {
        val tool = pendingQuickTool ?: return
        if (!quickActionsDartReady) return
        val channel = quickActionsChannel ?: return
        try {
            channel.invokeMethod("onOpenTool", tool)
            pendingQuickTool = null
        } catch (error: Throwable) {
            Log.w(TAG, "Не удалось передать быстрое действие в Dart", error)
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
            "completeExternalAction" -> {
                externalDartReady = true
                val completion = parseExternalCompletion(call)
                if (completion == null) {
                    result.error(
                        "BAD_ARGS",
                        "Ожидается объект {requestId, ok, text?, metaJson?, outputPath?, error?}",
                        null,
                    )
                } else {
                    result.success(ExternalRequestBridge.complete(completion))
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun parseExternalCompletion(call: MethodCall): ExternalRequestCompletion? {
        val args = call.arguments as? Map<*, *> ?: return null
        val requestId = (args["requestId"] as? String)?.trim().orEmpty()
        if (requestId.isEmpty() || requestId.length > 64) return null
        if (requestId.any { it.code < 0x20 || it.code == 0x7F }) return null
        val ok = args["ok"] as? Boolean ?: return null

        fun optionalString(key: String): String? =
            when (val value = args[key]) {
                null -> null
                is String -> value
                else -> throw IllegalArgumentException("Поле $key должно быть строкой")
            }
        return try {
            ExternalRequestCompletion(
                requestId = requestId,
                ok = ok,
                text = optionalString("text"),
                metaJson = optionalString("metaJson"),
                outputPath = optionalString("outputPath"),
                error = optionalString("error"),
            )
        } catch (_: IllegalArgumentException) {
            null
        }
    }

    /**
     * Обрабатывает внешние пользовательские Intent Actions и Deep Link.
     *
     * Чтение extras — только по известным ключам ([ExternalIntentParser.EXTERNAL_EXTRA_KEYS])
     * с перехватом ошибок Parcelable; неизвестные extras игнорируются. Копирование
     * `content://` потоков, проверка путей и разбор выполняются на отдельном потоке
     * [ioExecutor] с лимитами [InboxPolicy]; доставка в Dart — на главном потоке.
     * Action/extras/data сбрасываются сразу, чтобы не обработать Intent повторно.
     */
    private fun handleExternalIntent(intent: Intent?) {
        if (intent == null) return
        try {
            val action = intent.action ?: return
            val dataUri = intent.data
            val dataText = dataUri?.toString()
            val deepLink =
                action == ExternalIntentParser.ACTION_VIEW &&
                    ExternalIntentParser.isDeepLinkData(dataText)
            if (!ExternalIntentParser.isHandledAction(action) && !deepLink) return
            val extras = readIntentExtras(intent)
            val streamValues = readStreamValues(extras)
            try {
                intent.action = null
                intent.replaceExtras(null)
                intent.data = null
                intent.clipData = null
            } catch (error: Throwable) {
                Log.w(TAG, "Не удалось сбросить обработанный внешний Intent", error)
            }
            val pathDataUri = if (deepLink) null else dataUri
            executeIo {
                processExternalIntent(
                    action = action,
                    deepLink = deepLink,
                    extras = extras,
                    streamValues = streamValues,
                    dataUri = pathDataUri,
                    dataText = dataText,
                )
            }
        } catch (error: Throwable) {
            Log.w(TAG, "Не удалось обработать внешний Intent", error)
        }
    }

    private fun processExternalIntent(
        action: String,
        deepLink: Boolean,
        extras: Map<String, Any?>,
        streamValues: List<String>,
        dataUri: Uri?,
        dataText: String?,
    ) {
        cleanupStaleExternalInbox()
        if (destroyed) return
        val budget = InboxPolicy.externalBudget()
        val copiedFiles = ArrayList<File>()
        try {
            val streamPaths = ArrayList<String>()
            val seenStreams = HashSet<String>()
            for (raw in streamValues) {
                if (destroyed) {
                    cleanupCopiedFiles(copiedFiles)
                    return
                }
                if (!seenStreams.add(raw)) continue
                val resolved = resolveExternalPath(raw, copiedFiles, budget)
                if (resolved != null) {
                    streamPaths.add(resolved)
                } else {
                    Log.w(TAG, "Файл из EXTRA_STREAM внешнего Intent пропущен")
                }
            }
            val dataPath =
                if (!deepLink && dataUri != null) {
                    resolveExternalPath(dataUri.toString(), copiedFiles, budget)
                } else {
                    null
                }
            val parseResult =
                if (deepLink) {
                    ExternalIntentParser.parse(action, extras, emptyList(), null, data = dataText)
                } else {
                    ExternalIntentParser.parse(action, extras, streamPaths, dataPath)
                }
            when (parseResult) {
                is ExternalIntentParseResult.NotHandled -> {
                    cleanupCopiedFiles(copiedFiles)
                }
                is ExternalIntentParseResult.Invalid -> {
                    Log.w(TAG, "Внешний Intent отклонён (${parseResult.code}): ${parseResult.message}")
                    cleanupCopiedFiles(copiedFiles)
                }
                is ExternalIntentParseResult.Parsed -> {
                    val resolvedPaths = ArrayList<String>()
                    val seen = HashSet<String>()
                    for (rawPath in parseResult.intent.paths) {
                        if (destroyed) {
                            cleanupCopiedFiles(copiedFiles)
                            return
                        }
                        val resolved = resolveExternalPath(rawPath, copiedFiles, budget)
                        if (resolved == null) {
                            Log.w(TAG, "Файл внешнего Intent недоступен и пропущен")
                            continue
                        }
                        if (seen.add(resolved)) resolvedPaths.add(resolved)
                    }
                    if (resolvedPaths.isEmpty()) {
                        Log.w(TAG, "Внешний Intent ${parseResult.intent.type.wireName} не содержит доступных файлов")
                        cleanupCopiedFiles(copiedFiles)
                        return
                    }
                    val payload = parseResult.intent.copy(paths = resolvedPaths).toJson()
                    postToMain {
                        if (destroyed) {
                            cleanupCopiedFiles(copiedFiles)
                        } else {
                            deliverExternalIntent(payload)
                        }
                    }
                }
            }
        } catch (error: Throwable) {
            Log.w(TAG, "Ошибка обработки внешнего Intent", error)
            cleanupCopiedFiles(copiedFiles)
        }
    }

    private fun deliverExternalIntent(json: String) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post {
                try {
                    deliverExternalIntent(json)
                } catch (error: Throwable) {
                    Log.w(TAG, "Не удалось передать внешний Intent в Dart", error)
                }
            }
            return
        }
        val channel = externalChannel
        if (!externalDartReady || channel == null) {
            enqueuePendingExternal(json)
            return
        }
        try {
            channel.invokeMethod("onIntent", json)
        } catch (error: Throwable) {
            enqueuePendingExternal(json)
            Log.w(TAG, "Не удалось передать внешний Intent в Dart", error)
        }
    }

    private fun enqueuePendingExternal(json: String) {
        if (pendingExternalIntents.size >= MAX_PENDING_EXTERNAL_INTENTS) {
            pendingExternalIntents.removeFirst()
            Log.w(TAG, "Очередь внешних Intent переполнена, самый старый элемент отклонён")
        }
        pendingExternalIntents.addLast(json)
    }

    @Suppress("DEPRECATION")
    private fun readIntentExtras(intent: Intent): Map<String, Any?> {
        val extras = LinkedHashMap<String, Any?>()
        val bundle =
            try {
                intent.extras
            } catch (error: Throwable) {
                Log.w(TAG, "Не удалось прочитать extras внешнего Intent", error)
                null
            } ?: return extras
        for (key in ExternalIntentParser.EXTERNAL_EXTRA_KEYS) {
            try {
                if (!bundle.containsKey(key)) continue
                val normalized = normalizeExtraValue(bundle.get(key)) ?: continue
                extras[key] = normalized
            } catch (error: Throwable) {
                Log.w(TAG, "Не удалось прочитать extra «$key» внешнего Intent: ${error.javaClass.simpleName}")
            }
        }
        return extras
    }

    private fun normalizeExtraValue(raw: Any?): Any? =
        when (raw) {
            null -> null
            is String, is Boolean, is Int, is Long -> raw
            is Uri -> raw.toString()
            is Array<*> -> normalizeExtraList(raw.asList())
            is Iterable<*> -> normalizeExtraList(raw.toList())
            else -> null
        }

    private fun normalizeExtraList(items: List<*>): Any? {
        val result = ArrayList<Any?>(items.size)
        for (item in items) {
            when (item) {
                null -> continue
                is String -> result.add(item)
                is Uri -> result.add(item.toString())
                is Boolean, is Int, is Long -> result.add(item)
                else -> Unit
            }
        }
        return result
    }

    private fun readStreamValues(extras: Map<String, Any?>): List<String> {
        val raw = extras[ExternalIntentParser.EXTRA_STREAM] ?: return emptyList()
        val result = ArrayList<String>()
        when (raw) {
            is String -> if (raw.isNotBlank()) result.add(raw)
            is Array<*> -> for (item in raw) if (item is String && item.isNotBlank()) result.add(item)
            is Iterable<*> -> for (item in raw) if (item is String && item.isNotBlank()) result.add(item)
        }
        return result
    }

    private fun resolveExternalPath(
        raw: String,
        copied: MutableList<File>,
        budget: InboxPolicy.CopyBudget,
    ): String? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        val lower = trimmed.lowercase(Locale.ROOT)
        return when {
            lower.startsWith("content://") -> resolveExternalUri(Uri.parse(trimmed), copied, budget)
            lower.startsWith("file://") -> resolveExternalUri(Uri.parse(trimmed), copied, budget)
            trimmed.contains("://") -> {
                Log.w(TAG, "Неподдерживаемая схема URI во внешнем Intent")
                null
            }
            else -> validateLocalFile(trimmed)
        }
    }

    private fun resolveExternalUri(
        uri: Uri,
        copied: MutableList<File>,
        budget: InboxPolicy.CopyBudget,
    ): String? =
        when (uri.scheme?.lowercase(Locale.ROOT)) {
            "content" -> copyExternalUri(uri, copied, budget)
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
                Log.w(TAG, "Некорректный путь во внешнем Intent", error)
                return null
            }
        if (!file.isFile) {
            Log.w(TAG, "Файл из внешнего Intent не найден")
            return null
        }
        return file.absolutePath
    }

    private fun copyExternalUri(
        uri: Uri,
        copied: MutableList<File>,
        budget: InboxPolicy.CopyBudget,
    ): String? {
        if (!budget.canAcceptFile()) {
            Log.w(TAG, "Превышен лимит числа или суммарного объёма файлов внешнего Intent")
            return null
        }
        val directory = File(cacheDir, "$EXTERNAL_INBOX_DIR/${UUID.randomUUID()}").apply { mkdirs() }
        val name = sanitizeInboxName(resolveDisplayName(uri)) ?: buildFallbackInboxName(uri)
        val target = File(directory, name)
        var success = false
        try {
            val input =
                contentResolver.openInputStream(uri) ?: run {
                    Log.w(TAG, "Не удалось открыть поток внешнего Intent")
                    return null
                }
            input.use { source ->
                FileOutputStream(target).use { output ->
                    if (!InboxPolicy.copyWithBudget(source, output, budget)) {
                        Log.w(
                            TAG,
                            "Файл внешнего Intent превышает лимит ${InboxPolicy.MAX_EXTERNAL_FILE_BYTES} байт или общий лимит",
                        )
                        return null
                    }
                }
            }
            success = true
            copied.add(target)
            return target.absolutePath
        } catch (error: Exception) {
            Log.w(TAG, "Не удалось скопировать файл из внешнего Intent", error)
            return null
        } finally {
            if (!success) {
                deleteInboxArtifacts(target, directory, "внешнего Intent")
            }
        }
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

    private fun cleanupStaleExternalInbox(): Int {
        val root = File(cacheDir, EXTERNAL_INBOX_DIR)
        return try {
            val removed = InboxPolicy.cleanupStaleEntries(root, System.currentTimeMillis())
            if (removed > 0) {
                Log.i(TAG, "Удалено устаревших элементов external_inbox: $removed")
            }
            removed
        } catch (error: Throwable) {
            Log.w(TAG, "Не удалось очистить устаревшие файлы external_inbox", error)
            0
        }
    }

    private fun deleteInboxArtifacts(
        target: File,
        directory: File,
        label: String,
    ) {
        try {
            target.delete()
            directory.delete()
        } catch (error: Exception) {
            Log.w(TAG, "Не удалось удалить временный файл $label", error)
        }
    }

    private fun cleanupCopiedFiles(files: List<File>) {
        for (file in files) {
            deleteInboxArtifacts(file, file.parentFile ?: file, "обработанного Intent")
        }
    }

    private fun executeIo(block: () -> Unit): Boolean =
        try {
            ioExecutor.execute {
                try {
                    block()
                } catch (error: Throwable) {
                    Log.w(TAG, "Ошибка фоновой обработки Intent", error)
                }
            }
            true
        } catch (error: RejectedExecutionException) {
            Log.w(TAG, "Фоновая обработка Intent недоступна: Activity завершена", error)
            false
        } catch (error: Throwable) {
            Log.w(TAG, "Не удалось запустить фоновую обработку Intent", error)
            false
        }

    private fun postToMain(action: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            try {
                action()
            } catch (error: Throwable) {
                Log.w(TAG, "Ошибка отложенного действия OmniForge", error)
            }
            return
        }
        mainHandler.post {
            try {
                action()
            } catch (error: Throwable) {
                Log.w(TAG, "Ошибка отложенного действия OmniForge", error)
            }
        }
    }

    private fun safeResultSuccess(
        result: MethodChannel.Result,
        value: Any?,
    ) {
        try {
            result.success(value)
        } catch (error: Throwable) {
            Log.w(TAG, "Не удалось завершить вызов канала", error)
        }
    }
}
