package com.thodstein.omniforge

/**
 * Завершение внешнего запроса OmniForge, пришедшее из Dart через метод
 * `completeExternalAction` канала `com.thodstein.omniforge/external`.
 */
data class ExternalRequestCompletion(
    val requestId: String,
    val ok: Boolean,
    val text: String? = null,
    val metaJson: String? = null,
    val outputPath: String? = null,
    val error: String? = null,
)

/**
 * Чистое описание result Intent для ActivityResult (без Android API), которое
 * затем применяется к настоящему `Intent` в [ExternalActionActivity].
 */
data class ExternalResultSpec(
    val resultCode: Int,
    val extras: Map<String, String>,
    val flags: Int,
    val streamUri: String?,
    val clipLabel: String?,
    val mimeType: String?,
)

/**
 * Строитель результата внешнего действия по контракту INTEGRATION_API §2.3:
 * `extra_extracted_text`, `extra_meta_json`, `EXTRA_STREAM` (Uri),
 * `FLAG_GRANT_READ_URI_PERMISSION`, `extra_error` при отмене/ошибке.
 */
object ExternalResultBuilder {
    const val EXTRA_EXTRACTED_TEXT = "extra_extracted_text"
    const val EXTRA_META_JSON = "extra_meta_json"
    const val EXTRA_ERROR = "extra_error"
    const val EXTRA_STREAM_NAME = "android.intent.extra.STREAM"
    const val RESULT_CODE_OK = -1
    const val RESULT_CODE_CANCELED = 0
    const val FLAG_GRANT_READ_URI = 1
    const val CLIP_LABEL = "Результат OmniForge"
    const val DEFAULT_ERROR = "Не удалось выполнить внешний запрос OmniForge."

    fun build(
        ok: Boolean,
        text: String? = null,
        metaJson: String? = null,
        outputUri: String? = null,
        error: String? = null,
    ): ExternalResultSpec {
        val extras = LinkedHashMap<String, String>()
        val cleanUri = outputUri?.trim()?.takeIf { it.isNotEmpty() }
        if (ok) {
            if (text != null) extras[EXTRA_EXTRACTED_TEXT] = text
            if (metaJson != null) extras[EXTRA_META_JSON] = metaJson
        } else {
            if (metaJson != null) extras[EXTRA_META_JSON] = metaJson
            extras[EXTRA_ERROR] = error?.trim()?.takeIf { it.isNotEmpty() } ?: DEFAULT_ERROR
        }
        val hasStream = ok && cleanUri != null
        return ExternalResultSpec(
            resultCode = if (ok) RESULT_CODE_OK else RESULT_CODE_CANCELED,
            extras = extras,
            flags = if (hasStream) FLAG_GRANT_READ_URI else 0,
            streamUri = if (hasStream) cleanUri else null,
            clipLabel = if (hasStream) CLIP_LABEL else null,
            mimeType = if (hasStream) mimeTypeFor(cleanUri!!) else null,
        )
    }

    fun mimeTypeFor(uriOrPath: String): String {
        val withoutQuery = uriOrPath.substringBefore('?').substringBefore('#')
        val name = withoutQuery.substringAfterLast('/').lowercase()
        return when {
            name.endsWith(".pdf") -> "application/pdf"
            name.endsWith(".txt") -> "text/plain"
            name.endsWith(".md") -> "text/markdown"
            name.endsWith(".json") -> "application/json"
            name.endsWith(".xlsx") ->
                "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
            name.endsWith(".csv") -> "text/csv"
            name.endsWith(".docx") ->
                "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
            name.endsWith(".jpg") || name.endsWith(".jpeg") -> "image/jpeg"
            name.endsWith(".png") -> "image/png"
            name.endsWith(".zip") -> "application/zip"
            else -> "application/octet-stream"
        }
    }
}

/**
 * Статический мост между MainActivity (Dart-канал `completeExternalAction`) и
 * трамплином [ExternalActionActivity], ожидающим ActivityResult. Чистый
 * Kotlin-объект, покрывается JVM-тестами.
 */
object ExternalRequestBridge {
    interface Listener {
        fun onExternalResult(completion: ExternalRequestCompletion)
    }

    private val pending = LinkedHashMap<String, Listener>()

    @Synchronized
    fun register(
        requestId: String,
        listener: Listener,
    ): Boolean {
        val id = requestId.trim()
        if (id.isEmpty()) return false
        if (pending.containsKey(id)) return false
        pending[id] = listener
        return true
    }

    @Synchronized
    fun unregister(
        requestId: String,
        listener: Listener? = null,
    ): Boolean {
        val id = requestId.trim()
        if (id.isEmpty()) return false
        if (listener == null) return pending.remove(id) != null
        val current = pending[id] ?: return false
        if (current !== listener) return false
        pending.remove(id)
        return true
    }

    fun complete(completion: ExternalRequestCompletion): Boolean {
        val id = completion.requestId.trim()
        if (id.isEmpty()) return false
        val listener =
            synchronized(this) {
                pending.remove(id)
            } ?: return false
        return try {
            listener.onExternalResult(completion.copy(requestId = id))
            true
        } catch (_: Exception) {
            false
        }
    }

    @Synchronized
    fun pendingCount(): Int = pending.size

    @Synchronized
    fun clear() {
        pending.clear()
    }
}
