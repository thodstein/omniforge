package com.thodstein.omniforge

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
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
    val requestId: String? = null,
    val returnText: Boolean = false,
) {
    /**
     * JSON вида
     * `{"type":"pipeline|convert|ocr","pipeline_id"?:...,"pipeline_name"?:...,
     *   "paths":[...],"target_format"?:...,"output_dir"?:...,
     *   "languages"?:[...],"output_format"?:...,"request_id"?:...,
     *   "return_text"?:true}`.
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
        if (requestId != null) fields["request_id"] = requestId
        if (returnText) fields["return_text"] = true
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
 * Чистый Kotlin-парсер пользовательских Intent Actions OmniForge и Deep Links
 * (без Android API, покрывается JVM-тестами).
 *
 * Поддерживаемые действия (и их легаси-aliases из INTEGRATION_API §2.3):
 *  - [ACTION_RUN_PIPELINE] (`com.omniforge.action.RUN_PIPELINE`):
 *    `pipeline_id` (alias `extra_preset_id`) или `pipeline_name`; входы —
 *    `input_paths` (`String[]`/`ArrayList<String>`, alias `extra_stream_list`),
 *    `input_path` (`String`), `EXTRA_STREAM`/`intent.data` (уже разрешённые
 *    MainActivity в локальные пути [streamPaths]/[dataPath]); опционально
 *    `output_dir`;
 *  - [ACTION_CONVERT] (`com.omniforge.action.CONVERT`): `source_path` или
 *    `EXTRA_STREAM`; обязательный `target_format`; опционально `output_dir`;
 *  - [ACTION_OCR] (`com.omniforge.action.OCR`): `source_path` или
 *    `EXTRA_STREAM`; опционально `output_format` (alias `extra_output_mode`,
 *    по умолчанию `text`; нормализуются `text`/`searchable_pdf`/`tables`/`md`),
 *    `output_dir`, `languages` (alias `extra_lang`; принимает массив или
 *    строку с разделителями `,`/пробел/`;`/`+`, лимит [MAX_LANGUAGES]),
 *    `extra_return_text` (`true` → `output_format = text` и `return_text`
 *    в JSON; результат возвращается через ActivityResult-трамплин
 *    [ExternalActionActivity]).
 *
 * Для всех действий поддерживается внутренний `request_id`
 * ([EXTRA_REQUEST_ID]): трамплин [ExternalActionActivity] кладёт его в Intent
 * при запуске через `startActivityForResult`, а Dart после выполнения задания
 * возвращает результат через `completeExternalAction`.
 *
 * Deep Link (`Intent.ACTION_VIEW`, `omniforge://pipeline/<id|name>?...`):
 * чистая функция [parseDeepLink] / [parse] с параметром `data`; пути берутся
 * из query-параметров `uri`/`input`/`file`/`path`, каталог — из
 * `output`/`output_dir`, `callback` не вызывается (зарезервирован контрактом).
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
    const val ACTION_VIEW = "android.intent.action.VIEW"

    const val ACTION_RUN_PIPELINE_LEGACY = "com.omniforge.action.RUN_PIPELINE"
    const val ACTION_CONVERT_LEGACY = "com.omniforge.action.CONVERT"
    const val ACTION_OCR_LEGACY = "com.omniforge.action.OCR"
    const val ACTION_SCAN_DOCUMENT = "com.thodstein.omniforge.action.SCAN_DOCUMENT"
    const val ACTION_SCAN_DOCUMENT_LEGACY = "com.omniforge.action.SCAN_DOCUMENT"

    const val DEEP_LINK_SCHEME = "omniforge"
    const val DEEP_LINK_HOST_PIPELINE = "pipeline"
    const val QUERY_PARAM_CALLBACK = "callback"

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

    const val EXTRA_PRESET_ID = "extra_preset_id"
    const val EXTRA_STREAM_LIST = "extra_stream_list"
    const val EXTRA_LANG = "extra_lang"
    const val EXTRA_OUTPUT_MODE = "extra_output_mode"
    const val EXTRA_RETURN_TEXT = "extra_return_text"

    /** Внутренний идентификатор запроса ActivityResult (задаёт трамплин). */
    const val EXTRA_REQUEST_ID = "omniforge_request_id"

    const val ERROR_BAD_ARGS = "BAD_ARGS"
    const val DEFAULT_OUTPUT_FORMAT = "text"
    const val MAX_PATHS = 100
    const val MAX_LANGUAGES = 16

    private const val MAX_PATH_LENGTH = 4096
    private const val MAX_TOKEN_LENGTH = 32
    private const val MAX_NAME_LENGTH = 256
    private const val MAX_LANGUAGE_LENGTH = 16
    private const val MAX_DEEP_LINK_LENGTH = 8192
    private const val MAX_DEEP_LINK_PARAMS = 64

    private const val OUTPUT_TEXT = "text"
    private const val OUTPUT_SEARCHABLE_PDF = "searchable_pdf"
    private const val OUTPUT_TABLES = "tables"
    private const val OUTPUT_MARKDOWN = "md"

    private val LANGUAGE_PATTERN = Regex("^[a-z]{2,8}([_-][a-z0-9]{1,8})?$")
    private val LANGUAGE_SEPARATOR = Regex("[\\s,;+]+")
    private val REQUEST_ID_PATTERN = Regex("^[A-Za-z0-9_-]{1,64}$")

    val HANDLED_ACTIONS: Set<String> = setOf(ACTION_RUN_PIPELINE, ACTION_CONVERT, ACTION_OCR)

    /** Легаси-aliases действий `com.omniforge.action.*` → канонические действия. */
    val ACTION_ALIASES: Map<String, String> =
        mapOf(
            ACTION_RUN_PIPELINE_LEGACY to ACTION_RUN_PIPELINE,
            ACTION_CONVERT_LEGACY to ACTION_CONVERT,
            ACTION_OCR_LEGACY to ACTION_OCR,
        )

    /**
     * Известные extras внешних Intent: MainActivity читает только их (типизированно,
     * с перехватом ошибок Parcelable), остальные ключи игнорируются.
     */
    val EXTERNAL_EXTRA_KEYS: Set<String> =
        setOf(
            EXTRA_PIPELINE_ID,
            EXTRA_PIPELINE_NAME,
            EXTRA_INPUT_PATHS,
            EXTRA_INPUT_PATH,
            EXTRA_STREAM,
            EXTRA_SOURCE_PATH,
            EXTRA_TARGET_FORMAT,
            EXTRA_OUTPUT_FORMAT,
            EXTRA_OUTPUT_DIR,
            EXTRA_LANGUAGES,
            EXTRA_PRESET_ID,
            EXTRA_STREAM_LIST,
            EXTRA_LANG,
            EXTRA_OUTPUT_MODE,
            EXTRA_RETURN_TEXT,
            EXTRA_REQUEST_ID,
        )

    private val OPEN_SCANNER_ACTIONS: Set<String> =
        setOf(
            ACTION_OPEN_SCANNER,
            ACTION_SCAN_DOCUMENT,
            ACTION_SCAN_DOCUMENT_LEGACY,
        )

    /** Каноническое действие для action или его легаси-alias; иначе `null`. */
    fun canonicalAction(action: String?): String? {
        if (action == null) return null
        if (action in HANDLED_ACTIONS) return action
        return ACTION_ALIASES[action]
    }

    fun isHandledAction(action: String?): Boolean = canonicalAction(action) != null

    /** Действия, открывающие мобильный сканер (`OPEN_SCANNER`/`SCAN_DOCUMENT`). */
    fun isOpenScannerAction(action: String?): Boolean = action != null && action in OPEN_SCANNER_ACTIONS

    /** `true`, если строка — Deep Link OmniForge (`omniforge://...`). */
    fun isDeepLinkData(data: String?): Boolean {
        val trimmed = data?.trim() ?: return false
        return trimmed.startsWith("$DEEP_LINK_SCHEME://", ignoreCase = true)
    }

    /**
     * Разбирает внешний Intent.
     *
     * @param action значение `Intent.action`.
     * @param extras сырая карта extras (значения `String`, `Array<String>`, `ArrayList<String>`, `Boolean` и т.п.).
     * @param streamPaths уже разрешённые локальные пути из `Intent.EXTRA_STREAM`.
     * @param dataPath уже разрешённый локальный путь из `Intent.data`.
     * @param data сырая строка `Intent.data` для Deep Link (`ACTION_VIEW` + `omniforge://`).
     */
    fun parse(
        action: String?,
        extras: Map<String, Any?>,
        streamPaths: List<String> = emptyList(),
        dataPath: String? = null,
        data: String? = null,
    ): ExternalIntentParseResult {
        if (action == ACTION_VIEW) {
            return parseDeepLink(data)
        }
        val canonical = canonicalAction(action) ?: return ExternalIntentParseResult.NotHandled
        return try {
            val intent =
                when (canonical) {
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

    /**
     * Разбирает Deep Link `omniforge://pipeline/<id|name>?uri=...&output=...`.
     *
     * Поддерживаются query-параметры: `uri`/`input`/`file`/`path`/`input_path`/`input_paths`
     * (повторяемые, пути или `content://`/`file://` URI), `output`/`output_dir`/`out`,
     * `pipeline`/`preset`/`pipeline_id`/`id`, `pipeline_name`/`name`; `callback`
     * игнорируется. Чужой scheme → [ExternalIntentParseResult.NotHandled],
     * ошибки формата → [ExternalIntentParseResult.Invalid] (`BAD_ARGS`).
     */
    fun parseDeepLink(data: String?): ExternalIntentParseResult {
        val raw = data?.trim()
        if (raw.isNullOrEmpty()) return ExternalIntentParseResult.NotHandled
        if (!isDeepLinkData(raw)) return ExternalIntentParseResult.NotHandled
        if (raw.length > MAX_DEEP_LINK_LENGTH) {
            return invalidDeepLink("Ссылка OmniForge превышает допустимую длину ($MAX_DEEP_LINK_LENGTH символов).")
        }
        if (raw.any { it.code < 0x20 || it.code == 0x7F }) {
            return invalidDeepLink("Ссылка OmniForge содержит недопустимые управляющие символы.")
        }
        val prefixLength = "$DEEP_LINK_SCHEME://".length
        return try {
            ExternalIntentParseResult.Parsed(parseDeepLinkInternal(raw.substring(prefixLength)))
        } catch (failure: ParseFailure) {
            invalidDeepLink(failure.message ?: "Некорректная ссылка OmniForge.")
        }
    }

    private fun invalidDeepLink(message: String): ExternalIntentParseResult.Invalid =
        ExternalIntentParseResult.Invalid(ERROR_BAD_ARGS, message)

    private fun parseDeepLinkInternal(afterScheme: String): ParsedExternalIntent {
        var rest = afterScheme
        val hashIndex = rest.indexOf('#')
        if (hashIndex >= 0) rest = rest.substring(0, hashIndex)
        val queryIndex = rest.indexOf('?')
        val authorityAndPath = if (queryIndex >= 0) rest.substring(0, queryIndex) else rest
        val rawQuery = if (queryIndex >= 0) rest.substring(queryIndex + 1) else ""
        val slashIndex = authorityAndPath.indexOf('/')
        val rawAuthority = if (slashIndex >= 0) authorityAndPath.substring(0, slashIndex) else authorityAndPath
        val rawPath = if (slashIndex >= 0) authorityAndPath.substring(slashIndex + 1) else ""
        val authority =
            decodeLinkComponent(rawAuthority, plusAsSpace = false)
                ?.trim()
                ?.lowercase(Locale.ROOT)
                .orEmpty()
        if (authority.isEmpty()) throw ParseFailure("Не указан хост ссылки OmniForge.")
        if (authority != DEEP_LINK_HOST_PIPELINE) {
            throw ParseFailure("Неподдерживаемый адрес ссылки OmniForge: $authority.")
        }
        var pipelineId: String? = null
        var pipelineName: String? = null
        var outputDir: String? = null
        val rawPaths = ArrayList<String>()
        if (rawPath.isNotEmpty()) {
            val segments = rawPath.split('/')
            if (segments.size != 1) throw ParseFailure("Лишние сегменты пути в ссылке OmniForge.")
            val decoded =
                decodeLinkComponent(segments[0], plusAsSpace = false)
                    ?: throw ParseFailure("Некорректное кодирование пути в ссылке OmniForge.")
            pipelineId =
                normalizeDeepLinkName(decoded, "Идентификатор пайплайна в ссылке")
                    ?: throw ParseFailure("Пустой идентификатор пайплайна в ссылке OmniForge.")
        }
        for ((key, value) in parseQueryParams(rawQuery)) {
            when (key) {
                "pipeline", "preset", "pipeline_id", "id" -> {
                    if (pipelineId == null) {
                        pipelineId = normalizeDeepLinkName(value, "Идентификатор пайплайна в ссылке")
                    }
                }
                "pipeline_name", "name" -> {
                    if (pipelineName == null) {
                        pipelineName = normalizeDeepLinkName(value, "Имя пайплайна в ссылке")
                    }
                }
                "uri", "input", "file", "path", "input_path", "input_paths" -> rawPaths.add(value)
                "output", "output_dir", "out" -> {
                    if (outputDir == null) outputDir = normalizePath(value)
                }
                QUERY_PARAM_CALLBACK -> Unit
                else -> Unit
            }
        }
        if (pipelineId == null && pipelineName == null) {
            throw ParseFailure("Не указан пайплайн в ссылке OmniForge.")
        }
        return ParsedExternalIntent(
            type = ExternalIntentType.PIPELINE,
            pipelineId = pipelineId,
            pipelineName = pipelineName,
            paths = mergeOptionalPaths(rawPaths),
            outputDir = outputDir,
        )
    }

    private fun parseQueryParams(rawQuery: String): List<Pair<String, String>> {
        if (rawQuery.isEmpty()) return emptyList()
        val parts = rawQuery.split('&')
        if (parts.size > MAX_DEEP_LINK_PARAMS) {
            throw ParseFailure("Слишком много параметров в ссылке OmniForge (максимум $MAX_DEEP_LINK_PARAMS).")
        }
        val params = ArrayList<Pair<String, String>>(parts.size)
        for (part in parts) {
            if (part.isEmpty()) continue
            val eqIndex = part.indexOf('=')
            val rawKey = if (eqIndex >= 0) part.substring(0, eqIndex) else part
            val rawValue = if (eqIndex >= 0) part.substring(eqIndex + 1) else ""
            val key =
                decodeLinkComponent(rawKey, plusAsSpace = true)
                    ?.trim()
                    ?.lowercase(Locale.ROOT)
                    ?: throw ParseFailure("Некорректное кодирование параметра ссылки OmniForge.")
            if (key.isEmpty()) continue
            val value =
                decodeLinkComponent(rawValue, plusAsSpace = true)
                    ?: throw ParseFailure("Некорректное кодирование значения параметра «$key» в ссылке OmniForge.")
            params.add(key to value)
        }
        return params
    }

    private fun normalizeDeepLinkName(
        raw: String,
        label: String,
    ): String? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        if (trimmed.length > MAX_NAME_LENGTH) {
            throw ParseFailure("$label превышает допустимую длину ($MAX_NAME_LENGTH символов).")
        }
        if (trimmed.any { it.code < 0x20 || it.code == 0x7F }) {
            throw ParseFailure("$label содержит недопустимые управляющие символы.")
        }
        return trimmed
    }

    private fun mergeOptionalPaths(rawPaths: List<String>): List<String> {
        val merged = LinkedHashSet<String>()
        for (candidate in rawPaths) {
            val normalized = normalizePath(candidate) ?: continue
            if (merged.add(normalized) && merged.size > MAX_PATHS) {
                throw ParseFailure("Слишком много входных файлов (максимум $MAX_PATHS).")
            }
        }
        return merged.toList()
    }

    private fun parsePipeline(
        extras: Map<String, Any?>,
        streamPaths: List<String>,
        dataPath: String?,
    ): ParsedExternalIntent {
        val pipelineId = optionalAliasedText(extras, EXTRA_PIPELINE_ID, EXTRA_PRESET_ID, MAX_NAME_LENGTH)
        val pipelineName = optionalText(extras, EXTRA_PIPELINE_NAME, MAX_NAME_LENGTH)
        if (pipelineId == null && pipelineName == null) {
            throw ParseFailure("Укажите pipeline_id или pipeline_name.")
        }
        val outputDir = optionalPath(extras, EXTRA_OUTPUT_DIR)
        val rawPaths = ArrayList<String>()
        rawPaths.addAll(stringList(extras, EXTRA_INPUT_PATHS))
        rawPaths.addAll(stringList(extras, EXTRA_STREAM_LIST))
        singleString(extras, EXTRA_INPUT_PATH)?.let { rawPaths.add(it) }
        val paths = mergePaths(rawPaths, streamPaths, dataPath)
        return ParsedExternalIntent(
            type = ExternalIntentType.PIPELINE,
            pipelineId = pipelineId,
            pipelineName = pipelineName,
            paths = paths,
            outputDir = outputDir,
            requestId = parseRequestId(extras),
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
        rawPaths.addAll(stringList(extras, EXTRA_STREAM_LIST))
        val paths = mergePaths(rawPaths, streamPaths, dataPath)
        return ParsedExternalIntent(
            type = ExternalIntentType.CONVERT,
            paths = paths,
            targetFormat = targetFormat,
            outputDir = outputDir,
            requestId = parseRequestId(extras),
        )
    }

    private fun parseOcr(
        extras: Map<String, Any?>,
        streamPaths: List<String>,
        dataPath: String?,
    ): ParsedExternalIntent {
        val returnText = parseReturnText(extras)
        var outputFormat = parseOutputFormat(extras) ?: DEFAULT_OUTPUT_FORMAT
        if (returnText) outputFormat = OUTPUT_TEXT
        val outputDir = optionalPath(extras, EXTRA_OUTPUT_DIR)
        val languages = parseLanguages(extras)
        val rawPaths = ArrayList<String>()
        singleString(extras, EXTRA_SOURCE_PATH)?.let { rawPaths.add(it) }
        rawPaths.addAll(stringList(extras, EXTRA_STREAM_LIST))
        val paths = mergePaths(rawPaths, streamPaths, dataPath)
        return ParsedExternalIntent(
            type = ExternalIntentType.OCR,
            paths = paths,
            outputDir = outputDir,
            languages = languages,
            outputFormat = outputFormat,
            requestId = parseRequestId(extras),
            returnText = returnText,
        )
    }

    private fun parseRequestId(extras: Map<String, Any?>): String? {
        if (!extras.containsKey(EXTRA_REQUEST_ID)) return null
        val raw = extras[EXTRA_REQUEST_ID] ?: return null
        if (raw !is String) {
            throw ParseFailure("Поле $EXTRA_REQUEST_ID должно быть строкой.")
        }
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        if (!REQUEST_ID_PATTERN.matches(trimmed)) {
            throw ParseFailure("Некорректный идентификатор запроса $EXTRA_REQUEST_ID.")
        }
        return trimmed
    }

    private fun parseOutputFormat(extras: Map<String, Any?>): String? {
        val primary = optionalToken(extras, EXTRA_OUTPUT_FORMAT)
        val legacy = optionalToken(extras, EXTRA_OUTPUT_MODE)
        val raw = primary ?: legacy ?: return null
        return normalizeOutputFormat(raw)
    }

    private fun normalizeOutputFormat(token: String): String {
        val value = token.trim().lowercase(Locale.ROOT).replace('-', '_')
        return when (value) {
            "text", "txt", "plain", "plain_text", "plaintext" -> OUTPUT_TEXT
            "searchable_pdf", "searchablepdf", "searchable" -> OUTPUT_SEARCHABLE_PDF
            "tables", "table", "xlsx", "structured_json", "structuredjson", "json" -> OUTPUT_TABLES
            "md", "markdown" -> OUTPUT_MARKDOWN
            else -> value
        }
    }

    private fun parseReturnText(extras: Map<String, Any?>): Boolean {
        if (!extras.containsKey(EXTRA_RETURN_TEXT)) return false
        return when (val raw = extras[EXTRA_RETURN_TEXT]) {
            null -> false
            is Boolean -> raw
            is Number -> raw.toInt() != 0
            is String ->
                when (raw.trim().lowercase(Locale.ROOT)) {
                    "", "false", "0", "no", "нет" -> false
                    "true", "1", "yes", "да" -> true
                    else -> throw ParseFailure("Поле $EXTRA_RETURN_TEXT должно быть логическим значением.")
                }
            else -> throw ParseFailure("Поле $EXTRA_RETURN_TEXT должно быть логическим значением.")
        }
    }

    private fun parseLanguages(extras: Map<String, Any?>): List<String> {
        val raw = ArrayList<String>()
        raw.addAll(stringList(extras, EXTRA_LANGUAGES))
        raw.addAll(stringList(extras, EXTRA_LANG))
        val normalized = LinkedHashSet<String>()
        for (item in raw) {
            for (part in item.split(LANGUAGE_SEPARATOR)) {
                val code = part.trim().lowercase(Locale.ROOT)
                if (code.isEmpty()) continue
                if (code.length > MAX_LANGUAGE_LENGTH || !LANGUAGE_PATTERN.matches(code)) {
                    throw ParseFailure("Некорректный код языка: $part")
                }
                if (normalized.add(code) && normalized.size > MAX_LANGUAGES) {
                    throw ParseFailure("Слишком много языков (максимум $MAX_LANGUAGES).")
                }
            }
        }
        return normalized.toList()
    }

    private fun optionalAliasedText(
        extras: Map<String, Any?>,
        primaryKey: String,
        aliasKey: String,
        maxLength: Int,
    ): String? = optionalText(extras, primaryKey, maxLength) ?: optionalText(extras, aliasKey, maxLength)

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

    private fun decodeLinkComponent(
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
        return try {
            Charsets.UTF_8
                .newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(bytes.toByteArray()))
                .toString()
        } catch (_: CharacterCodingException) {
            null
        }
    }

    private fun hexDigit(ch: Char): Int? =
        when (ch) {
            in '0'..'9' -> ch - '0'
            in 'a'..'f' -> ch - 'a' + 10
            in 'A'..'F' -> ch - 'A' + 10
            else -> null
        }

    private class ParseFailure(
        message: String,
    ) : Exception(message)
}
