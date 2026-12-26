package com.thodstein.omniforge

import java.util.Locale

/**
 * Чистый маппер JSON-ответов Dart-моста `com.thodstein.omniforge/provider` в строки
 * `MatrixCursor` (без Android API, проверяется JVM-тестами).
 *
 * Контракт ответа Dart на запрос `query(args)` — JSON-объект с массивом `rows`:
 * ```
 * {"rows":[{...}, ...]}
 * ```
 * Ключи строк соответствуют колонкам [ProviderContract] (см. [ProviderContract.JOB_COLUMNS]
 * и т.д.). Для `health` Dart возвращает ровно одну строку
 * `{"rows":[{"status":"ok","version":"1.2.3"}]}`; при отсутствии/ошибке моста
 * [parseHealth] синтезирует строку `status=not_ready, version=""`.
 *
 * Пустой/некорректный JSON, отсутствие `rows` или не-объектные элементы массива
 * трактуются как пустой список строк (провайдер не падает на ошибках Dart).
 * Для `jobs`/`jobs/<id>` после разбора строк применяются [filterJobs] (`status = ?`)
 * и [applyLimit] (`sortOrder = "limit=N"`); [parseJob] дополнительно отбирает
 * строку с `_id == jobId`.
 */
object ProviderCursorMapper {
    const val MAX_LIMIT = 500

    private val STATUS_SELECTION = Regex("^\\s*status\\s*=\\s*\\?\\s*$", RegexOption.IGNORE_CASE)
    private val LIMIT_SORT_ORDER = Regex("^\\s*limit\\s*=\\s*(\\d+)\\s*$", RegexOption.IGNORE_CASE)

    /** Строка `health` для недоступного/неготового Dart-моста. */
    fun notReadyHealthRow(): Map<String, Any?> =
        linkedMapOf(
            "status" to ProviderContract.STATUS_NOT_READY,
            "version" to "",
        )

    /**
     * Разбирает ответ `health`: всегда возвращает ровно одну строку
     * (`status`, `version`); при отсутствии валидных данных — `not_ready`.
     */
    fun parseHealth(json: String?): List<Map<String, Any?>> {
        val row = parseRows(json).firstOrNull() ?: return listOf(notReadyHealthRow())
        val status =
            textValue(row["status"])
                ?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?: ProviderContract.STATUS_NOT_READY
        val version = textValue(row["version"])?.trim() ?: ""
        return listOf(
            linkedMapOf(
                "status" to status,
                "version" to version,
            ),
        )
    }

    /** Строки задач, нормализованные к [ProviderContract.JOB_COLUMNS]. */
    fun parseJobs(json: String?): List<Map<String, Any?>> =
        parseRows(json).map { row ->
            linkedMapOf(
                "_id" to idValue(row["_id"]),
                "kind" to textValue(row["kind"]),
                "status" to textValue(row["status"]),
                "progress" to doubleValue(row["progress"]),
                "stage" to textValue(row["stage"]),
                "error" to textValue(row["error"]),
                "created_at" to longValue(row["created_at"]),
                "finished_at" to longValue(row["finished_at"]),
                "outputs_json" to jsonTextValue(row["outputs_json"]),
            )
        }

    /**
     * Задача по идентификатору: из ответа берётся строка с `_id == jobId`
     * (0 или 1 строка). Если [jobId] пуст — первая строка ответа (0 или 1).
     */
    fun parseJob(
        json: String?,
        jobId: String?,
    ): List<Map<String, Any?>> {
        val rows = parseJobs(json)
        if (jobId.isNullOrBlank()) return rows.take(1)
        return rows.filter { it["_id"] == jobId }.take(1)
    }

    /** Строки пресетов, нормализованные к [ProviderContract.PRESET_COLUMNS]. */
    fun parsePresets(json: String?): List<Map<String, Any?>> =
        parseRows(json).map { row ->
            linkedMapOf(
                "_id" to idValue(row["_id"]),
                "name" to textValue(row["name"]),
                "description" to textValue(row["description"]),
                "is_favorite" to (booleanValue(row["is_favorite"]) ?: false),
                "graph_json" to jsonTextValue(row["graph_json"]),
            )
        }

    /** Строки результатов поиска, нормализованные к [ProviderContract.SEARCH_COLUMNS]. */
    fun parseSearch(json: String?): List<Map<String, Any?>> =
        parseRows(json).map { row ->
            linkedMapOf(
                "_id" to idValue(row["_id"]),
                "path" to textValue(row["path"]),
                "title" to textValue(row["title"]),
                "snippet" to textValue(row["snippet"]),
                "rank" to doubleValue(row["rank"]),
            )
        }

    /**
     * Разбирает JSON-конверт `{"rows":[...]}` в список строк-объектов.
     * Некорректный JSON/формат → пустой список; не-объектные элементы пропускаются.
     */
    fun parseRows(json: String?): List<Map<String, Any?>> {
        if (json.isNullOrBlank()) return emptyList()
        val root =
            try {
                MiniJson.parse(json)
            } catch (_: MiniJson.JsonException) {
                return emptyList()
            }
        val rawRows = (root as? Map<*, *>)?.get("rows") as? List<*> ?: return emptyList()
        val rows = ArrayList<Map<String, Any?>>(rawRows.size)
        for (item in rawRows) {
            val map = item as? Map<*, *> ?: continue
            val converted = LinkedHashMap<String, Any?>()
            for ((key, value) in map) {
                if (key is String) converted[key] = value
            }
            rows.add(converted)
        }
        return rows
    }

    /**
     * Фильтрация строк задач по простому `selection = "status = ?"` и
     * `selectionArgs[0]`. Неподдерживаемое выражение или отсутствие аргумента
     * не фильтруют строки (возвращаются все). Сравнение `status` — точное.
     */
    fun filterJobs(
        rows: List<Map<String, Any?>>,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): List<Map<String, Any?>> {
        if (selection.isNullOrBlank()) return rows
        if (!STATUS_SELECTION.matches(selection)) return rows
        val expected = selectionArgs?.firstOrNull() ?: return rows
        return rows.filter { it["status"] == expected }
    }

    /**
     * Разбирает `sortOrder = "limit=N"` (регистр не важен); `N` зажимается в
     * `0..`[MAX_LIMIT]. Иные значения → `null` (без ограничения).
     */
    fun limitFromSortOrder(sortOrder: String?): Int? {
        if (sortOrder.isNullOrBlank()) return null
        val match = LIMIT_SORT_ORDER.matchEntire(sortOrder) ?: return null
        val value = match.groupValues[1].toLongOrNull() ?: return null
        return value.coerceIn(0L, MAX_LIMIT.toLong()).toInt()
    }

    /** Применяет ограничение `limit=N` из `sortOrder` (если задано). */
    fun applyLimit(
        rows: List<Map<String, Any?>>,
        sortOrder: String?,
    ): List<Map<String, Any?>> {
        val limit = limitFromSortOrder(sortOrder) ?: return rows
        return rows.take(limit)
    }

    /**
     * Пересечение запрошенной проекции с каноническими колонками пути (порядок
     * запроса сохраняется, дубликаты и неизвестные имена отбрасываются).
     * Пустая/отсутствующая проекция или пустое пересечение → все колонки.
     */
    fun resolveProjection(
        columns: List<String>,
        requestedProjection: Array<out String>?,
    ): List<String> {
        if (requestedProjection == null || requestedProjection.isEmpty()) return columns
        val requested = requestedProjection.filter { it in columns }.distinct()
        return if (requested.isEmpty()) columns else requested
    }

    private fun textValue(value: Any?): String? =
        when (value) {
            null -> null
            is String -> value
            is Number, is Boolean -> value.toString()
            else -> null
        }

    private fun idValue(value: Any?): String? =
        when (value) {
            null -> null
            is String -> value
            is Number -> value.toString()
            else -> null
        }

    private fun doubleValue(value: Any?): Double? =
        when (value) {
            is Number -> value.toDouble().takeIf { it.isFinite() }
            is String -> value.trim().toDoubleOrNull()?.takeIf { it.isFinite() }
            else -> null
        }

    private fun longValue(value: Any?): Long? =
        when (value) {
            is Number -> value.toLong()
            is String -> value.trim().toLongOrNull()
            else -> null
        }

    private fun booleanValue(value: Any?): Boolean? =
        when (value) {
            is Boolean -> value
            is Number -> value.toInt() != 0
            is String ->
                when (value.trim().lowercase(Locale.ROOT)) {
                    "true", "1" -> true
                    "false", "0" -> false
                    else -> null
                }
            else -> null
        }

    private fun jsonTextValue(value: Any?): String? =
        when (value) {
            null -> null
            is String -> value
            is Map<*, *>, is List<*>, is Array<*> -> MiniJson.stringify(value)
            is Number, is Boolean -> value.toString()
            else -> null
        }
}
