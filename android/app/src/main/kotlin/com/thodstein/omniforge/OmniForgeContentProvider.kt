package com.thodstein.omniforge

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Мост ContentProvider → Flutter/Dart (MethodChannel `com.thodstein.omniforge/provider`).
 *
 * MainActivity при создании FlutterEngine вызывает [attach] с нативным концом
 * канала; Dart-обёртка `AndroidContentProviderBridge` (`lib/platform/android_content_provider.dart`)
 * регистрирует обработчик метода `query`. Нативный вызов `invokeMethod("query", args)`
 * выполняется на главном потоке (требование MethodChannel), а ожидание ответа —
 * на потоке binder-вызова ContentProvider с таймаутом [TIMEOUT_MS].
 *
 * Если канал не зарегистрирован, запрос пришёл с главного потока (ожидание
 * заблокировало бы UI/дало deadlock) или ответ не получен за [TIMEOUT_MS],
 * [query] возвращает `null`; провайдер тогда отдаёт `health = not_ready` или
 * пустой курсор. В `onDestroy` Activity отсоединяет канал ([detach]).
 */
object ProviderBridge {
    const val CHANNEL = "com.thodstein.omniforge/provider"
    const val TIMEOUT_MS = 2500L

    private const val TAG = "OmniForgeProvider"

    private val mainHandler: Handler by lazy { Handler(Looper.getMainLooper()) }

    @Volatile
    private var channel: MethodChannel? = null

    fun attach(value: MethodChannel) {
        channel = value
    }

    /** Отсоединяет канал (если передан [value] — только когда это текущий канал). */
    fun detach(value: MethodChannel? = null) {
        if (value == null || channel === value) {
            channel = null
        }
    }

    /** Полный сброс ссылки (вызывается при завершении провайдера/Activity). */
    fun shutdown() {
        channel = null
    }

    fun isAttached(): Boolean = channel != null

    /**
     * Синхронно запрашивает JSON-ответ Dart (`{"rows":[...]}`) для аргументов
     * `{path, id?, q?}`. Возвращает `null` при отсутствии моста, вызове с
     * главного потока, ошибке, `notImplemented` или таймауте [TIMEOUT_MS].
     */
    fun query(args: Map<String, Any?>): String? {
        if (Looper.myLooper() == Looper.getMainLooper()) return null
        val active = channel ?: return null
        val latch = CountDownLatch(1)
        val holder = AtomicReference<String?>(null)
        val posted =
            mainHandler.post {
                try {
                    active.invokeMethod(
                        "query",
                        args,
                        object : MethodChannel.Result {
                            override fun success(result: Any?) {
                                if (result is String) holder.set(result)
                                latch.countDown()
                            }

                            override fun error(
                                errorCode: String,
                                errorMessage: String?,
                                errorDetails: Any?,
                            ) {
                                Log.w(
                                    TAG,
                                    "Dart отклонил запрос ContentProvider: $errorCode ${errorMessage.orEmpty()}".trim(),
                                )
                                latch.countDown()
                            }

                            override fun notImplemented() {
                                latch.countDown()
                            }
                        },
                    )
                } catch (error: Exception) {
                    Log.w(TAG, "Не удалось отправить запрос ContentProvider в Dart", error)
                    latch.countDown()
                }
            }
        if (!posted) return null
        return try {
            if (!latch.await(TIMEOUT_MS, TimeUnit.MILLISECONDS)) {
                Log.w(TAG, "Таймаут ответа Dart на запрос ContentProvider (${args["path"]})")
                null
            } else {
                holder.get()
            }
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            null
        }
    }
}

/**
 * Read-only ContentProvider OmniForge (`content://com.thodstein.omniforge.provider`).
 *
 * Защищён разрешением `com.thodstein.omniforge.permission.READ_RESULTS`
 * (`android:readPermission`), экспортирован для внешних приложений. Данные
 * берутся из Dart-моста [ProviderBridge]; при недоступности Flutter/таймауте
 * `health` возвращает строку `status=not_ready, version=""`, остальные пути —
 * пустой курсор. `insert`/`update`/`delete` не поддерживаются (read-only).
 *
 * Подробный контракт URI, колонок и фильтров — [ProviderContract] и
 * [ProviderCursorMapper].
 */
class OmniForgeContentProvider : ContentProvider() {
    override fun onCreate(): Boolean = true

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? {
        val matched = ProviderContract.match(uri.toString()) ?: return null
        val columns = ProviderContract.columnsFor(matched.path)
        val response = ProviderBridge.query(buildBridgeArgs(matched))
        val rows: List<Map<String, Any?>> =
            when (matched.path) {
                ProviderContract.ProviderPath.HEALTH -> ProviderCursorMapper.parseHealth(response)
                ProviderContract.ProviderPath.JOBS -> {
                    val parsed = ProviderCursorMapper.parseJobs(response)
                    val filtered = ProviderCursorMapper.filterJobs(parsed, selection, selectionArgs)
                    ProviderCursorMapper.applyLimit(filtered, sortOrder)
                }
                ProviderContract.ProviderPath.JOB -> ProviderCursorMapper.parseJob(response, matched.jobId)
                ProviderContract.ProviderPath.PRESETS -> ProviderCursorMapper.parsePresets(response)
                ProviderContract.ProviderPath.SEARCH -> ProviderCursorMapper.parseSearch(response)
            }
        val resolvedColumns = ProviderCursorMapper.resolveProjection(columns, projection)
        val cursor = MatrixCursor(resolvedColumns.toTypedArray(), rows.size)
        for (row in rows) {
            val values = arrayOfNulls<Any?>(resolvedColumns.size)
            for ((index, column) in resolvedColumns.withIndex()) {
                values[index] = row[column]
            }
            cursor.addRow(values)
        }
        return cursor
    }

    override fun getType(uri: Uri): String? =
        ProviderContract.match(uri.toString())?.let { ProviderContract.mimeTypeFor(it.path) }

    override fun insert(
        uri: Uri,
        values: ContentValues?,
    ): Uri? = throw UnsupportedOperationException(READ_ONLY_MESSAGE)

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = throw UnsupportedOperationException(READ_ONLY_MESSAGE)

    override fun delete(
        uri: Uri,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = throw UnsupportedOperationException(READ_ONLY_MESSAGE)

    override fun shutdown() {
        ProviderBridge.shutdown()
        super.shutdown()
    }

    private fun buildBridgeArgs(matched: ProviderContract.MatchedUri): Map<String, Any?> {
        val args = LinkedHashMap<String, Any?>()
        args["path"] = ProviderContract.bridgePath(matched.path)
        when (matched.path) {
            ProviderContract.ProviderPath.JOB -> {
                val jobId = matched.jobId
                if (jobId != null) args["id"] = jobId
            }
            ProviderContract.ProviderPath.SEARCH -> args["q"] = matched.query ?: ""
            else -> Unit
        }
        return args
    }

    private companion object {
        const val READ_ONLY_MESSAGE = "ContentProvider OmniForge доступен только для чтения"
    }
}
