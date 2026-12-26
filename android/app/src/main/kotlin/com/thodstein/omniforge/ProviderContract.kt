package com.thodstein.omniforge

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction

/**
 * Контракт read-only ContentProvider OmniForge (`com.thodstein.omniforge.provider`).
 *
 * Authority: [AUTHORITY], доступ ограничен разрешением [READ_PERMISSION]
 * (`android:readPermission` в манифесте). Поддерживаемые URI:
 *  - `content://com.thodstein.omniforge.provider/health` — одна строка `status`, `version`;
 *  - `content://com.thodstein.omniforge.provider/jobs` — список задач;
 *  - `content://com.thodstein.omniforge.provider/jobs/<id>` — одна задача по `_id`;
 *  - `content://com.thodstein.omniforge.provider/presets` — пресеты/пайплайны;
 *  - `content://com.thodstein.omniforge.provider/search?q=<текст>` — результаты поиска.
 *
 * Чистый Kotlin без Android API (проверяется JVM-тестами): провайдер вызывает
 * [match] с `Uri.toString()` и получает разобранный путь, идентификатор задачи
 * или поисковый запрос.
 *
 * Соглашение по `query`:
 *  - `selection`: для `jobs` поддерживается только `status = ?` (значение из
 *    `selectionArgs[0]`); иные выражения игнорируются (возвращаются все строки).
 *  - `sortOrder`: для `jobs` поддерживается только `limit=N` (0..[ProviderCursorMapper.MAX_LIMIT]);
 *    иные значения игнорируются.
 *  - `projection`: пересечение с каноническими колонками пути в порядке запроса;
 *    неизвестные колонки отбрасываются, при пустом пересечении возвращаются все колонки.
 *
 * Коды ошибок/статусов: [STATUS_OK], [STATUS_NOT_READY], [ERROR_BAD_ARGS], [ERROR_UNSUPPORTED].
 */
object ProviderContract {
    const val AUTHORITY = "com.thodstein.omniforge.provider"
    const val READ_PERMISSION = "com.thodstein.omniforge.permission.READ_RESULTS"

    const val PATH_HEALTH = "health"
    const val PATH_JOBS = "jobs"
    const val PATH_PRESETS = "presets"
    const val PATH_SEARCH = "search"
    const val QUERY_PARAM_Q = "q"

    const val STATUS_OK = "ok"
    const val STATUS_NOT_READY = "not_ready"
    const val ERROR_BAD_ARGS = "BAD_ARGS"
    const val ERROR_UNSUPPORTED = "UNSUPPORTED"

    private const val BASE_URI = "content://$AUTHORITY"
    private const val MIME_DIR_PREFIX = "vnd.android.cursor.dir/vnd.omniforge"
    private const val MIME_ITEM_PREFIX = "vnd.android.cursor.item/vnd.omniforge"
    private const val HEX_DIGITS = "0123456789ABCDEF"

    val HEALTH_COLUMNS: List<String> = listOf("status", "version")

    val JOB_COLUMNS: List<String> =
        listOf(
            "_id",
            "kind",
            "status",
            "progress",
            "stage",
            "error",
            "created_at",
            "finished_at",
            "outputs_json",
        )

    val PRESET_COLUMNS: List<String> =
        listOf("_id", "name", "description", "is_favorite", "graph_json")

    val SEARCH_COLUMNS: List<String> = listOf("_id", "path", "title", "snippet", "rank")

    enum class ProviderPath {
        HEALTH,
        JOBS,
        JOB,
        PRESETS,
        SEARCH,
    }

    /** Разобранный URI провайдера: путь, идентификатор задачи (`jobs/<id>`) и запрос (`search?q=`). */
    data class MatchedUri(
        val path: ProviderPath,
        val jobId: String? = null,
        val query: String? = null,
    )

    fun columnsFor(path: ProviderPath): List<String> =
        when (path) {
            ProviderPath.HEALTH -> HEALTH_COLUMNS
            ProviderPath.JOBS, ProviderPath.JOB -> JOB_COLUMNS
            ProviderPath.PRESETS -> PRESET_COLUMNS
            ProviderPath.SEARCH -> SEARCH_COLUMNS
        }

    fun mimeTypeFor(path: ProviderPath): String =
        when (path) {
            ProviderPath.HEALTH -> "$MIME_DIR_PREFIX.health"
            ProviderPath.JOBS -> "$MIME_DIR_PREFIX.jobs"
            ProviderPath.JOB -> "$MIME_ITEM_PREFIX.job"
            ProviderPath.PRESETS -> "$MIME_DIR_PREFIX.presets"
            ProviderPath.SEARCH -> "$MIME_DIR_PREFIX.search"
        }

    /** Путь для аргумента `path` MethodChannel `com.thodstein.omniforge/provider` (`query`). */
    fun bridgePath(path: ProviderPath): String =
        when (path) {
            ProviderPath.HEALTH -> PATH_HEALTH
            ProviderPath.JOBS -> PATH_JOBS
            ProviderPath.JOB -> "job"
            ProviderPath.PRESETS -> PATH_PRESETS
            ProviderPath.SEARCH -> PATH_SEARCH
        }

    fun baseUri(): String = BASE_URI

    fun healthUri(): String = "$BASE_URI/$PATH_HEALTH"

    fun jobsUri(): String = "$BASE_URI/$PATH_JOBS"

    fun jobUri(jobId: String): String {
        val trimmed = jobId.trim()
        require(trimmed.isNotEmpty()) { "Идентификатор задачи не должен быть пустым" }
        return "$BASE_URI/$PATH_JOBS/${encodeComponent(trimmed)}"
    }

    fun presetsUri(): String = "$BASE_URI/$PATH_PRESETS"

    fun searchUri(query: String): String = "$BASE_URI/$PATH_SEARCH?$QUERY_PARAM_Q=${encodeComponent(query)}"

    /**
     * Разбирает `content://com.thodstein.omniforge.provider/...`.
     * Возвращает `null` для чужого authority, неизвестного пути, лишних сегментов,
     * пустого идентификатора задачи и некорректного percent-кодирования идентификатора.
     * Некорректное значение параметра `q` в `search` трактуется как пустой запрос.
     */
    fun match(uri: String?): MatchedUri? {
        if (uri.isNullOrBlank()) return null
        val prefix = BASE_URI
        if (!uri.startsWith(prefix)) return null
        var rest = uri.substring(prefix.length)
        val hashIndex = rest.indexOf('#')
        if (hashIndex >= 0) rest = rest.substring(0, hashIndex)
        val queryIndex = rest.indexOf('?')
        val rawPath = if (queryIndex >= 0) rest.substring(0, queryIndex) else rest
        val rawQuery = if (queryIndex >= 0) rest.substring(queryIndex + 1) else ""
        if (!rawPath.startsWith("/")) return null
        val segments = rawPath.substring(1).split('/')
        if (segments.isEmpty() || segments.any { it.isEmpty() }) return null
        return when (segments[0]) {
            PATH_HEALTH -> if (segments.size == 1) MatchedUri(ProviderPath.HEALTH) else null
            PATH_JOBS ->
                when (segments.size) {
                    1 -> MatchedUri(ProviderPath.JOBS)
                    2 -> {
                        val id =
                            decodeComponent(segments[1], plusAsSpace = false)
                                ?.trim()
                                ?.takeIf { it.isNotEmpty() }
                                ?: return null
                        MatchedUri(ProviderPath.JOB, jobId = id)
                    }
                    else -> null
                }
            PATH_PRESETS -> if (segments.size == 1) MatchedUri(ProviderPath.PRESETS) else null
            PATH_SEARCH ->
                if (segments.size == 1) {
                    val query = readQueryParam(rawQuery, QUERY_PARAM_Q) ?: ""
                    MatchedUri(ProviderPath.SEARCH, query = query)
                } else {
                    null
                }
            else -> null
        }
    }

    /** Percent-кодирование компонента URI по RFC 3986 (UTF-8, пробел → `%20`). */
    fun encodeComponent(value: String): String {
        val bytes = value.toByteArray(Charsets.UTF_8)
        val out = StringBuilder(bytes.size * 3)
        for (byte in bytes) {
            val unsigned = byte.toInt() and 0xFF
            val ch = unsigned.toChar()
            if (ch in 'A'..'Z' ||
                ch in 'a'..'z' ||
                ch in '0'..'9' ||
                ch == '-' ||
                ch == '_' ||
                ch == '.' ||
                ch == '~'
            ) {
                out.append(ch)
            } else {
                out.append('%')
                out.append(HEX_DIGITS[unsigned shr 4])
                out.append(HEX_DIGITS[unsigned and 0x0F])
            }
        }
        return out.toString()
    }

    private fun readQueryParam(
        rawQuery: String,
        name: String,
    ): String? {
        if (rawQuery.isEmpty()) return null
        for (part in rawQuery.split('&')) {
            if (part.isEmpty()) continue
            val equalsIndex = part.indexOf('=')
            val rawKey = if (equalsIndex >= 0) part.substring(0, equalsIndex) else part
            val rawValue = if (equalsIndex >= 0) part.substring(equalsIndex + 1) else ""
            val key = decodeComponent(rawKey, plusAsSpace = true) ?: continue
            if (key == name) {
                return decodeComponent(rawValue, plusAsSpace = true) ?: return null
            }
        }
        return null
    }

    private fun decodeComponent(
        value: String,
        plusAsSpace: Boolean,
    ): String? {
        val bytes = ByteArrayOutputStream(value.length)
        var index = 0
        while (index < value.length) {
            val ch = value[index]
            if (ch == '%') {
                if (index + 2 >= value.length) return null
                val high = hexDigit(value[index + 1]) ?: return null
                val low = hexDigit(value[index + 2]) ?: return null
                bytes.write((high shl 4) or low)
                index += 3
            } else if (ch == '+' && plusAsSpace) {
                bytes.write(' '.code)
                index++
            } else {
                val end = if (Character.isHighSurrogate(ch) && index + 1 < value.length) index + 2 else index + 1
                bytes.write(value.substring(index, end).toByteArray(Charsets.UTF_8))
                index = end
            }
        }
        return decodeUtf8(bytes.toByteArray())
    }

    private fun hexDigit(ch: Char): Int? =
        when (ch) {
            in '0'..'9' -> ch - '0'
            in 'a'..'f' -> ch - 'a' + 10
            in 'A'..'F' -> ch - 'A' + 10
            else -> null
        }

    private fun decodeUtf8(bytes: ByteArray): String? =
        try {
            Charsets.UTF_8
                .newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(bytes))
                .toString()
        } catch (_: CharacterCodingException) {
            null
        }
}
