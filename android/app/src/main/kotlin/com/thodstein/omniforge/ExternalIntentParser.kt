package com.thodstein.omniforge

import java.util.Locale

/** Тип внешнего Intent OmniForge (контракт MethodChannel `com.thodstein.omniforge/external`). */
enum class ExternalIntentType(
    val wireName: String,
) {
    PIPELINE("pipeline"),
    CONVERT("convert"),
    OCR("ocr"),
}

/**
 * Разобранный и нормализованный внешний Intent OmniForge.
 *
 * Поля соответствуют JSON-событию `onIntent`/`takePending` канала
 * `com.thodstein.omniforge/external` (см. [toJson]).
 */
data class ParsedExternalIntent(
    val type: ExternalIntentType,
    val pipelineId: String? = null,
    val pipelineName: String? = null,
    val paths: List<String>,
    val targetFormat: String? = null,
    val outputDir: String? = null,
    val languages: List<String> = emptyList(),
    val outputFormat: String? = null,
) {
    /**
     * JSON вида
     * `{"type":"pipeline|convert|ocr","pipeline_id"?:...,"pipeline_name"?:...,
     *   "paths":[...],"target_format"?:...,"output_dir"?:...,
     *   "languages"?:[...],"output_format"?:...}`.
     */
    fun toJson(): String {
        val fields = LinkedHashMap<String, Any?>()
        fields["type"] = type.wireName
        if (pipelineId != null) fields["pipeline_id"] = pipelineId
        if (pipelineName != null) fields["pipeline_name"] = pipelineName
        fields["paths"] = paths
        if (targetFormat != null) fields["target_format"] = targetFormat
        if (outputDir != null) fields["output_dir"] = outputDir
        if (languages.isNotEmpty()) fields["languages"] = languages
        if (outputFormat != null) fields["output_format"] = outputFormat
        return MiniJson.stringify(fields)
    }
}

/** Результат разбора внешнего Intent. */
sealed class ExternalIntentParseResult {
    data class Parsed(
        val intent: ParsedExternalIntent,
    ) : ExternalIntentParseResult()

    data class Invalid(
        val code: String,
        val message: String,
    ) : ExternalIntentParseResult()

    object NotHandled : ExternalIntentParseResult()
}

/**
 * Чистый Kotlin-парсер пользовательских Intent Actions OmniForge (без Android API,
 * покрывается JVM-тестами).
 *
 * Поддерживаемые действия:
 *  - [ACTION_RUN_PIPELINE]: `pipeline_id` или `pipeline_name`; входы — `input_paths`
 *    (`String[]`/`ArrayList<String>`), `input_path` (`String`), `EXTRA_STREAM`/`intent.data`
 *    (уже разрешённые MainActivity в локальные пути [streamPaths]/[dataPath]);
 *    опционально `output_dir`;
 *  - [ACTION_CONVERT]: `source_path` или `EXTRA_STREAM`; обязательный `target_format`;
 *    опционально `output_dir`;
 *  - [ACTION_OCR]: `source_path` или `EXTRA_STREAM`; опционально `output_format`
 *    (по умолчанию `text`), `output_dir`, `languages` (`String`/`String[]`).
 *
 * MainActivity разрешает `content://`/`file://` URI и проверяет существование
 * файлов ДО вызова парсера и передаёт абсолютные пути; парсер нормализует строки
 * (trim, нижний регистр токенов/языков), отбрасывает пустые значения, удаляет
 * дубликаты путей, ограничивает число входов [MAX_PATHS] и проверяет
 * обязательные поля. Ошибки возвращаются как [ExternalIntentParseResult.Invalid]
 * с кодом [ERROR_BAD_ARGS]; чужие action — [ExternalIntentParseResult.NotHandled].
 */
object ExternalIntentParser {
    const val ACTION_RUN_PIPELINE = "com.thodstein.omniforge.action.RUN_PIPELINE"
    const val ACTION_CONVERT = "com.thodstein.omniforge.action.CONVERT"
    const val ACTION_OCR = "com.thodstein.omniforge.action.OCR"

    const val EXTRA_PIPELINE_ID = "pipeline_id"
    const val EXTRA_PIPELINE_NAME = "pipeline_name"
    const val EXTRA_INPUT_PATHS = "input_paths"
    const val EXTRA_INPUT_PATH = "input_path"
    const val EXTRA_STREAM = "android.intent.extra.STREAM"
    const val EXTRA_SOURCE_PATH = "source_path"
    const val EXTRA_TARGET_FORMAT = "target_format"
    const val EXTRA_OUTPUT_FORMAT = "output_format"
    const val EXTRA_OUTPUT_DIR = "output_dir"
    const val EXTRA_LANGUAGES = "languages"

    const val ERROR_BAD_ARGS = "BAD_ARGS"
    const val DEFAULT_OUTPUT_FORMAT = "text"
    const val MAX_PATHS = 100
    const val MAX_LANGUAGES = 16

    private const val MAX_PATH_LENGTH = 4096
    private const val MAX_TOKEN_LENGTH = 32
    private const val MAX_NAME_LENGTH = 256
    private const val MAX_LANGUAGE_LENGTH = 16

    private val LANGUAGE_PATTERN = Regex("^[a-z]{2,8}([_-][a-z0-9]{1,8})?$")

    val HANDLED_ACTIONS: Set<String> = setOf(ACTION_RUN_PIPELINE, ACTION_CONVERT, ACTION_OCR)

    fun isHandledAction(action: String?): Boolean = action != null && action in HANDLED_ACTIONS

    /**
     * Разбирает внешний Intent.
     *
     * @param action значение `Intent.action`.
     * @param extras сырая карта extras (значения `String`, `Array<String>`, `ArrayList<String>` и т.п.).
     * @param streamPaths уже разрешённые локальные пути из `Intent.EXTRA_STREAM`.
     * @param dataPath уже разрешённый локальный путь из `Intent.data`.
     */
    fun parse(
        action: String?,
        extras: Map<String, Any?>,
        streamPaths: List<String> = emptyList(),
        dataPath: String? = null,
    ): ExternalIntentParseResult {
        if (!isHandledAction(action)) return ExternalIntentParseResult.NotHandled
        return try {
            val intent =
                when (action) {
                    ACTION_RUN_PIPELINE -> parsePipeline(extras, streamPaths, dataPath)
                    ACTION_CONVERT -> parseConvert(extras, streamPaths, dataPath)
                    ACTION_OCR -> parseOcr(extras, streamPaths, dataPath)
                    else -> return ExternalIntentParseResult.NotHandled
                }
            ExternalIntentParseResult.Parsed(intent)
        } catch (failure: ParseFailure) {
            ExternalIntentParseResult.Invalid(
                ERROR_BAD_ARGS,
                failure.message ?: "Некорректные аргументы внешнего Intent",
            )
        }
    }

    private fun parsePipeline(
        extras: Map<String, Any?>,
        streamPaths: List<String>,
        dataPath: String?,
    ): ParsedExternalIntent {
        val pipelineId = optionalText(extras, EXTRA_PIPELINE_ID, MAX_NAME_LENGTH)
        val pipelineName = optionalText(extras, EXTRA_PIPELINE_NAME, MAX_NAME_LENGTH)
        if (pipelineId == null && pipelineName == null) {
            throw ParseFailure("Укажите pipeline_id или pipeline_name.")
        }
        val outputDir = optionalPath(extras, EXTRA_OUTPUT_DIR)
        val rawPaths = ArrayList<String>()
        rawPaths.addAll(stringList(extras, EXTRA_INPUT_PATHS))
        singleString(extras, EXTRA_INPUT_PATH)?.let { rawPaths.add(it) }
        val paths = mergePaths(rawPaths, streamPaths, dataPath)
        return ParsedExternalIntent(
            type = ExternalIntentType.PIPELINE,
            pipelineId = pipelineId,
            pipelineName = pipelineName,
            paths = paths,
            outputDir = outputDir,
        )
    }

    private fun parseConvert(
        extras: Map<String, Any?>,
        streamPaths: List<String>,
        dataPath: String?,
    ): ParsedExternalIntent {
        val targetFormat = requiredToken(extras, EXTRA_TARGET_FORMAT, "Укажите целевой формат target_format.")
        val outputDir = optionalPath(extras, EXTRA_OUTPUT_DIR)
        val rawPaths = ArrayList<String>()
        singleString(extras, EXTRA_SOURCE_PATH)?.let { rawPaths.add(it) }
        val paths = mergePaths(rawPaths, streamPaths, dataPath)
        return ParsedExternalIntent(
            type = ExternalIntentType.CONVERT,
            paths = paths,
            targetFormat = targetFormat,
            outputDir = outputDir,
        )
    }

    private fun parseOcr(
        extras: Map<String, Any?>,
        streamPaths: List<String>,
        dataPath: String?,
    ): ParsedExternalIntent {
        val outputFormat = optionalToken(extras, EXTRA_OUTPUT_FORMAT) ?: DEFAULT_OUTPUT_FORMAT
        val outputDir = optionalPath(extras, EXTRA_OUTPUT_DIR)
        val languages = parseLanguages(extras)
        val rawPaths = ArrayList<String>()
        singleString(extras, EXTRA_SOURCE_PATH)?.let { rawPaths.add(it) }
        val paths = mergePaths(rawPaths, streamPaths, dataPath)
        return ParsedExternalIntent(
            type = ExternalIntentType.OCR,
            paths = paths,
            outputDir = outputDir,
            languages = languages,
            outputFormat = outputFormat,
        )
    }

    private fun parseLanguages(extras: Map<String, Any?>): List<String> {
        val raw = stringList(extras, EXTRA_LANGUAGES)
        val normalized = LinkedHashSet<String>()
        for (item in raw) {
            val code = item.trim().lowercase(Locale.ROOT)
            if (code.isEmpty()) continue
            if (code.length > MAX_LANGUAGE_LENGTH || !LANGUAGE_PATTERN.matches(code)) {
                throw ParseFailure("Некорректный код языка: $item")
            }
            if (normalized.add(code) && normalized.size > MAX_LANGUAGES) {
                throw ParseFailure("Слишком много языков (максимум $MAX_LANGUAGES).")
            }
        }
        return normalized.toList()
    }

    private fun singleString(
        extras: Map<String, Any?>,
        key: String,
    ): String? {
        if (!extras.containsKey(key)) return null
        val value = extras[key] ?: return null
        if (value !is String) throw ParseFailure("Поле $key должно быть строкой.")
        return value
    }

    private fun stringList(
        extras: Map<String, Any?>,
        key: String,
    ): List<String> {
        if (!extras.containsKey(key)) return emptyList()
        val raw = extras[key] ?: return emptyList()
        val items: List<Any?> =
            when (raw) {
                is String -> listOf(raw)
                is Array<*> -> raw.toList()
                is Iterable<*> -> raw.toList()
                else -> throw ParseFailure("Поле $key должно быть строкой или массивом строк.")
            }
        val result = ArrayList<String>(items.size)
        for (item in items) {
            when (item) {
                null -> continue
                is String -> if (item.isNotBlank()) result.add(item)
                else -> throw ParseFailure("Поле $key должно содержать только строки.")
            }
        }
        return result
    }

    private fun optionalText(
        extras: Map<String, Any?>,
        key: String,
        maxLength: Int,
    ): String? {
        val raw = singleString(extras, key)?.trim() ?: return null
        if (raw.isEmpty()) return null
        if (raw.length > maxLength) {
            throw ParseFailure("Поле $key превышает допустимую длину ($maxLength символов).")
        }
        if (raw.any { it.code < 0x20 || it.code == 0x7F }) {
            throw ParseFailure("Поле $key содержит недопустимые управляющие символы.")
        }
        return raw
    }

    private fun optionalToken(
        extras: Map<String, Any?>,
        key: String,
    ): String? {
        val raw = singleString(extras, key)?.trim() ?: return null
        if (raw.isEmpty()) return null
        if (raw.length > MAX_TOKEN_LENGTH) {
            throw ParseFailure("Поле $key превышает допустимую длину ($MAX_TOKEN_LENGTH символов).")
        }
        if (raw.any { it.isWhitespace() || it.code < 0x20 || it.code == 0x7F }) {
            throw ParseFailure("Поле $key должно быть токеном без пробелов и управляющих символов.")
        }
        return raw.lowercase(Locale.ROOT)
    }

    private fun requiredToken(
        extras: Map<String, Any?>,
        key: String,
        errorMessage: String,
    ): String = optionalToken(extras, key) ?: throw ParseFailure(errorMessage)

    private fun optionalPath(
        extras: Map<String, Any?>,
        key: String,
    ): String? = singleString(extras, key)?.let { normalizePath(it) }

    private fun normalizePath(raw: String): String? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        if (trimmed.length > MAX_PATH_LENGTH) {
            throw ParseFailure("Путь превышает допустимую длину ($MAX_PATH_LENGTH символов).")
        }
        if (trimmed.any { it.code < 0x20 || it.code == 0x7F }) {
            throw ParseFailure("Путь содержит недопустимые управляющие символы.")
        }
        return trimmed
    }

    private fun mergePaths(
        rawPaths: List<String>,
        streamPaths: List<String>,
        dataPath: String?,
    ): List<String> {
        val candidates = ArrayList<String>(rawPaths.size + streamPaths.size + 1)
        candidates.addAll(rawPaths)
        candidates.addAll(streamPaths)
        if (dataPath != null) candidates.add(dataPath)
        val merged = LinkedHashSet<String>()
        for (candidate in candidates) {
            val normalized = normalizePath(candidate) ?: continue
            if (merged.add(normalized) && merged.size > MAX_PATHS) {
                throw ParseFailure("Слишком много входных файлов (максимум $MAX_PATHS).")
            }
        }
        if (merged.isEmpty()) {
            throw ParseFailure("Не указаны входные файлы.")
        }
        return merged.toList()
    }

    private class ParseFailure(
        message: String,
    ) : Exception(message)
}
