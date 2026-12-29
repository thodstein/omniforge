package com.thodstein.omniforge

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.core.content.FileProvider
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

/**
 * Прозрачная Activity-трамплин для внешних действий OmniForge
 * (`RUN_PIPELINE`/`CONVERT`/`OCR`, включая легаси-aliases).
 *
 * MainActivity имеет `launchMode=singleTask` и не может надёжно быть целью
 * `startActivityForResult`, поэтому intent-filter действий объявлены на этом
 * трамплине:
 *  - если Activity запущена не за результатом ([callingActivity] == null),
 *    intent просто передаётся в [MainActivity] и трамплин сразу завершается;
 *  - если запущена за результатом — генерируется `request_id`, регистрируется
 *    в [ExternalRequestBridge], intent с этим extra передаётся в MainActivity;
 *    после выполнения задания Dart вызывает `completeExternalAction`,
 *    трамплин копирует выходной файл в `cache/result_inbox/<requestId>/`,
 *    формирует result Intent (extras/EXTRA_STREAM/ClipData/URI через
 *    FileProvider) и завершается с `RESULT_OK` или `RESULT_CANCELED`;
 *  - по таймауту или при уничтожении pending-запись очищается.
 */
class ExternalActionActivity :
    Activity(),
    ExternalRequestBridge.Listener {
    companion object {
        private const val TAG = "OmniForgeExternal"
        const val STATE_REQUEST_ID = "omniforge.state.request_id"
        const val RESULT_INBOX_DIR = "result_inbox"
        const val REQUEST_TIMEOUT_MS = 10L * 60L * 1000L
        private const val MAX_RESULT_BYTES = 512L * 1024L * 1024L
        private const val COPY_BUFFER_BYTES = 64 * 1024
        val UNSAFE_NAME_CHARS = Regex("[\\\\/:*?\"<>|\\u0000-\\u001F\\u007F]")
    }

    private val handler = Handler(Looper.getMainLooper())
    private var pendingRequestId: String? = null
    private var resultDelivered = false
    private val timeoutRunnable =
        Runnable {
            val requestId = pendingRequestId ?: return@Runnable
            pendingRequestId = null
            ExternalRequestBridge.unregister(requestId, this@ExternalActionActivity)
            deliverError("Превышено время ожидания результата OmniForge.")
        }
    private val ioExecutor =
        Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "omniforge-result-io").apply { isDaemon = true }
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val incoming = intent
        val canonical = ExternalIntentParser.canonicalAction(incoming?.action)
        if (incoming == null || canonical == null) {
            setResult(Activity.RESULT_CANCELED)
            finish()
            return
        }
        cleanupStaleInbox()
        val forward = Intent(incoming).setClass(this, MainActivity::class.java)
        forward.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        if (callingActivity == null) {
            try {
                startActivity(forward)
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось передать внешний Intent в MainActivity", error)
            }
            finish()
            return
        }
        val requestId =
            savedInstanceState?.getString(STATE_REQUEST_ID)?.takeIf { it.isNotBlank() }
                ?: UUID.randomUUID().toString()
        pendingRequestId = requestId
        if (!ExternalRequestBridge.register(requestId, this)) {
            pendingRequestId = null
            deliverError("Не удалось зарегистрировать внешний запрос OmniForge.")
            return
        }
        forward.putExtra(ExternalIntentParser.EXTRA_REQUEST_ID, requestId)
        handler.postDelayed(timeoutRunnable, REQUEST_TIMEOUT_MS)
        try {
            startActivity(forward)
        } catch (error: Exception) {
            Log.w(TAG, "Не удалось запустить MainActivity для внешнего Intent", error)
            failPending(requestId, "Не удалось запустить обработку OmniForge.")
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        pendingRequestId?.let { outState.putString(STATE_REQUEST_ID, it) }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
    }

    override fun onDestroy() {
        handler.removeCallbacks(timeoutRunnable)
        val requestId = pendingRequestId
        pendingRequestId = null
        if (requestId != null) {
            ExternalRequestBridge.unregister(requestId, this)
        }
        try {
            ioExecutor.shutdownNow()
        } catch (error: Throwable) {
            Log.w(TAG, "Не удалось остановить поток результата OmniForge", error)
        }
        super.onDestroy()
    }

    override fun onExternalResult(completion: ExternalRequestCompletion) {
        if (resultDelivered) return
        if (pendingRequestId != completion.requestId) return
        if (!completion.ok) {
            failPending(
                completion.requestId,
                completion.error ?: "Не удалось выполнить внешний запрос OmniForge.",
            )
            return
        }
        val outputPath = completion.outputPath?.trim()?.takeIf { it.isNotEmpty() }
        if (outputPath == null) {
            deliverSuccess(completion, null)
            return
        }
        scheduleIo(completion, outputPath)
    }

    private fun scheduleIo(
        completion: ExternalRequestCompletion,
        outputPath: String,
    ) {
        try {
            ioExecutor.execute {
                val copied = copyResultFile(completion.requestId, File(outputPath))
                if (copied == null) {
                    handler.post {
                        failPending(
                            completion.requestId,
                            "Выходной файл результата OmniForge не найден или недоступен.",
                        )
                    }
                    return@execute
                }
                handler.post {
                    if (isFinishing || isDestroyed) return@post
                    deliverSuccess(completion, copied)
                }
            }
        } catch (error: RejectedExecutionException) {
            Log.w(TAG, "Поток результата OmniForge недоступен", error)
            failPending(completion.requestId, "Сервис результата OmniForge недоступен.")
        }
    }

    private fun copyResultFile(
        requestId: String,
        source: File,
    ): File? {
        val canonicalSource =
            try {
                source.canonicalFile
            } catch (error: Exception) {
                source.absoluteFile
            }
        if (!canonicalSource.isFile) return null
        val root = File(cacheDir, RESULT_INBOX_DIR)
        val directory = File(root, requestId)
        val safeName = sanitizeName(canonicalSource.name)
        val target = File(directory, safeName)
        val rootPath = root.canonicalPath + File.separator
        val targetPath = target.canonicalPath
        if (!targetPath.startsWith(rootPath)) return null
        return try {
            directory.mkdirs()
            var total = 0L
            canonicalSource.inputStream().use { input ->
                target.outputStream().use { output ->
                    val buffer = ByteArray(COPY_BUFFER_BYTES)
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        if (read == 0) continue
                        total += read
                        if (total > MAX_RESULT_BYTES) {
                            target.delete()
                            return null
                        }
                        output.write(buffer, 0, read)
                    }
                }
            }
            target
        } catch (error: Exception) {
            target.delete()
            Log.w(TAG, "Не удалось скопировать результат внешнего запроса", error)
            null
        }
    }

    private fun sanitizeName(raw: String): String {
        val cleaned =
            raw
                .trim()
                .replace(UNSAFE_NAME_CHARS, "_")
                .trim('.')
                .take(120)
        return cleaned.ifBlank { "result.bin" }
    }

    private fun deliverSuccess(
        completion: ExternalRequestCompletion,
        copied: File?,
    ) {
        val requestId = completion.requestId
        handler.removeCallbacks(timeoutRunnable)
        ExternalRequestBridge.unregister(requestId, this)
        if (pendingRequestId == requestId) pendingRequestId = null
        if (resultDelivered) return
        val uri: Uri? =
            copied?.let {
                try {
                    FileProvider.getUriForFile(this, "$packageName.fileprovider", it)
                } catch (error: Exception) {
                    Log.w(TAG, "Не удалось выдать URI результата через FileProvider", error)
                    null
                }
            }
        if (copied != null && uri == null) {
            deliverError("Не удалось сформировать ссылку на результат OmniForge.")
            return
        }
        val spec =
            ExternalResultBuilder.build(
                ok = true,
                text = completion.text,
                metaJson = completion.metaJson,
                outputUri = uri?.toString(),
            )
        finishWithSpec(spec, uri)
    }

    private fun failPending(
        requestId: String,
        message: String,
    ) {
        handler.removeCallbacks(timeoutRunnable)
        ExternalRequestBridge.unregister(requestId, this)
        if (pendingRequestId == requestId) pendingRequestId = null
        deliverError(message)
    }

    private fun deliverError(message: String) {
        if (resultDelivered) return
        val spec = ExternalResultBuilder.build(ok = false, error = message)
        finishWithSpec(spec, null)
    }

    private fun finishWithSpec(
        spec: ExternalResultSpec,
        streamUri: Uri?,
    ) {
        if (resultDelivered) return
        resultDelivered = true
        val data = Intent()
        for ((key, value) in spec.extras) {
            data.putExtra(key, value)
        }
        if (streamUri != null) {
            data.putExtra(Intent.EXTRA_STREAM, streamUri)
            data.clipData =
                ClipData.newUri(
                    contentResolver,
                    spec.clipLabel ?: ExternalResultBuilder.CLIP_LABEL,
                    streamUri,
                )
        }
        if (spec.flags != 0) data.addFlags(spec.flags)
        setResult(spec.resultCode, data)
        finish()
    }

    private fun cleanupStaleInbox() {
        val root = File(cacheDir, RESULT_INBOX_DIR)
        try {
            ioExecutor.execute {
                try {
                    InboxPolicy.cleanupStaleEntries(root, System.currentTimeMillis())
                } catch (error: Exception) {
                    Log.w(TAG, "Не удалось очистить устаревшие результаты OmniForge", error)
                }
            }
        } catch (error: RejectedExecutionException) {
            Log.w(TAG, "Очистка устаревших результатов недоступна", error)
        }
    }
}
