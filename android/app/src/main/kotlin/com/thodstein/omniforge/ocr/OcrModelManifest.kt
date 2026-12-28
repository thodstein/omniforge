package com.thodstein.omniforge.ocr

/**
 * Язык OCR, поддерживаемый нативным Android-движком.
 *
 * [wireName] — значение, которое передаёт Dart-адаптер (`cyrillic` по умолчанию, `english`);
 * [manifestCode] — код языка в `assets/models/manifest.json` (`cyrillic`, `en`).
 */
enum class OcrLanguage(
    val wireName: String,
    val manifestCode: String,
) {
    CYRILLIC("cyrillic", "cyrillic"),
    ENGLISH("english", "en"),
    CUSTOM("custom", "custom"),
    ;

    companion object {
        /**
         * Строгое сопоставление значения из MethodChannel (без регистра и крайних пробелов).
         * Возвращает null для неизвестного языка и для null (null означает «аргумент не передан»,
         * значение по умолчанию выбирает вызывающая сторона).
         */
        fun fromWireOrNull(value: String?): OcrLanguage? {
            if (value == null) return null
            val normalized = value.trim().lowercase()
            return entries.firstOrNull { it.wireName == normalized }
        }
    }
}

/** Описание языковой rec-модели и словаря из manifest.json. */
data class OcrLanguageSpec(
    val code: String,
    val model: String,
    val dictionary: String,
)

/** Разобранный манифест OCR-моделей (`assets/models/manifest.json`). */
data class OcrManifest(
    val manifestVersion: String?,
    val pipelineName: String?,
    val detectionModel: String,
    val classifierModel: String,
    val languages: Map<String, OcrLanguageSpec>,
    val tableModel: String?,
) {
    fun languageSpec(language: OcrLanguage): OcrLanguageSpec =
        languages[language.manifestCode]
            ?: languages[language.wireName]
            ?: throw IllegalStateException("В манифесте OCR нет модели для языка ${language.wireName}")
}

/** Результат проверки наличия файлов моделей (без копирования и загрузки в ONNX Runtime). */
data class ModelAvailability(
    val missingCore: List<String>,
    val missingEnglish: List<String>,
) {
    /** Базовый OCR (детектор + распознаватель cyrillic + словарь) доступен. */
    val modelsAvailable: Boolean get() = missingCore.isEmpty()

    /** Дополнительно доступен английский распознаватель (en опционален для базового ping). */
    val englishAvailable: Boolean get() = missingCore.isEmpty() && missingEnglish.isEmpty()
}

/**
 * Чистый разбор manifest.json / models.sha256 и проверка наличия файлов моделей.
 * Не зависит от Android и ONNX Runtime, покрывается JVM-юнит-тестами.
 */
object OcrModelManifest {
    const val MODELS_ASSET_DIR = "models"
    const val MANIFEST_FILE = "manifest.json"
    const val SHA256_FILE = "models.sha256"

    const val DETECTION_MODEL = "ch_PP-OCRv4_det_infer.onnx"
    const val CLASSIFIER_MODEL = "ch_ppocr_mobile_v2.0_cls_infer.onnx"
    const val CYRILLIC_MODEL = "cyrillic_PP-OCRv3_rec_infer.onnx"
    const val CYRILLIC_DICTIONARY = "cyrillic_dict.txt"
    const val ENGLISH_MODEL = "en_PP-OCRv4_rec_infer.onnx"
    const val ENGLISH_DICTIONARY = "en_dict.txt"
    const val TABLE_MODEL = "slanet_plus.onnx"

    const val CYRILLIC_CODE = "cyrillic"
    const val ENGLISH_CODE = "en"

    /** Значения по умолчанию: используются, если manifest.json отсутствует или повреждён. */
    val DEFAULT: OcrManifest =
        OcrManifest(
            manifestVersion = null,
            pipelineName = null,
            detectionModel = DETECTION_MODEL,
            classifierModel = CLASSIFIER_MODEL,
            languages =
                mapOf(
                    CYRILLIC_CODE to
                        OcrLanguageSpec(
                            code = CYRILLIC_CODE,
                            model = CYRILLIC_MODEL,
                            dictionary = CYRILLIC_DICTIONARY,
                        ),
                    ENGLISH_CODE to
                        OcrLanguageSpec(
                            code = ENGLISH_CODE,
                            model = ENGLISH_MODEL,
                            dictionary = ENGLISH_DICTIONARY,
                        ),
                ),
            tableModel = TABLE_MODEL,
        )

    /**
     * Строгий разбор manifest.json. Бросает IllegalArgumentException на повреждённый JSON
     * и некорректные записи; для устойчивого чтения из ассетов используйте [resolve].
     */
    fun parse(json: String): OcrManifest {
        val root =
            JsonReader(json).parseDocument() as? Map<*, *>
                ?: throw IllegalArgumentException("Корень manifest.json должен быть JSON-объектом")
        val manifestVersion = root.optNonBlankString("manifest_version")
        val pipelineName = root.optNonBlankString("pipeline_name")
        val detectionModel =
            (root["detection"] as? Map<*, *>)?.optNonBlankString("model") ?: DETECTION_MODEL
        val classifierModel =
            (root["classifier"] as? Map<*, *>)?.optNonBlankString("model") ?: CLASSIFIER_MODEL
        val tableModel =
            (root["table_structure"] as? Map<*, *>)?.optNonBlankString("model") ?: TABLE_MODEL
        val languages = LinkedHashMap<String, OcrLanguageSpec>()
        languages.putAll(DEFAULT.languages)
        val rawLanguages = root["languages"]
        if (rawLanguages != null) {
            if (rawLanguages !is List<*>) {
                throw IllegalArgumentException("Поле languages в manifest.json должно быть массивом")
            }
            for (item in rawLanguages) {
                val entry =
                    item as? Map<*, *>
                        ?: throw IllegalArgumentException("Элемент languages[] в manifest.json должен быть объектом")
                val code =
                    entry.optNonBlankString("code")
                        ?: throw IllegalArgumentException("В элементе languages[] отсутствует code")
                val model =
                    entry.optNonBlankString("model")
                        ?: throw IllegalArgumentException("В languages[$code] отсутствует model")
                val dictionary =
                    entry.optNonBlankString("dictionary")
                        ?: throw IllegalArgumentException("В languages[$code] отсутствует dictionary")
                languages[code] = OcrLanguageSpec(code, model, dictionary)
            }
        }
        return OcrManifest(
            manifestVersion = manifestVersion,
            pipelineName = pipelineName,
            detectionModel = detectionModel,
            classifierModel = classifierModel,
            languages = languages,
            tableModel = tableModel,
        )
    }

    /** Мягкое чтение манифеста: при отсутствии/повреждении JSON возвращает [DEFAULT]. */
    fun resolve(json: String?): OcrManifest {
        if (json.isNullOrBlank()) return DEFAULT
        return try {
            parse(json)
        } catch (_: IllegalArgumentException) {
            DEFAULT
        }
    }

    /**
     * Разбор models.sha256 в формате `sha256sum`: `<64 hex> *<имя файла>` или `<64 hex>  <имя>`.
     * Некорректные строки и комментарии пропускаются.
     */
    fun parseSha256(text: String): Map<String, String> {
        val result = LinkedHashMap<String, String>()
        val lineRegex = Regex("^([0-9a-fA-F]{64})\\s+\\*?(.+)$")
        for (rawLine in text.lineSequence()) {
            val line = rawLine.trim()
            if (line.isEmpty() || line.startsWith("#")) continue
            val match = lineRegex.matchEntire(line) ?: continue
            val name = match.groupValues[2].trim()
            if (name.isNotEmpty()) {
                result[name] = match.groupValues[1].lowercase()
            }
        }
        return result
    }

    /**
     * Базовый набор для ping (`modelsAvailable`): детектор + cyrillic rec-модель + её словарь.
     * Классификатор нужен только при `doAngle=true`, английские модели опциональны.
     */
    fun requiredCoreFiles(manifest: OcrManifest): List<String> =
        listOf(
            manifest.detectionModel,
            manifest.languageSpec(OcrLanguage.CYRILLIC).model,
            manifest.languageSpec(OcrLanguage.CYRILLIC).dictionary,
        )

    /** Файлы, необходимые для распознавания на указанном языке (с классификатором при doAngle). */
    fun requiredLanguageFiles(
        manifest: OcrManifest,
        language: OcrLanguage,
        includeClassifier: Boolean,
    ): List<String> {
        val spec = manifest.languageSpec(language)
        val files = ArrayList<String>(4)
        files.add(manifest.detectionModel)
        files.add(spec.model)
        files.add(spec.dictionary)
        if (includeClassifier) files.add(manifest.classifierModel)
        return files.distinct()
    }

    /** Проверка наличия файлов по объединённому списку имён ассетов и уже скопированных файлов. */
    fun checkAvailability(
        manifest: OcrManifest,
        availableNames: Set<String>,
    ): ModelAvailability {
        val missingCore = requiredCoreFiles(manifest).filter { it !in availableNames }
        val englishSpec = manifest.languageSpec(OcrLanguage.ENGLISH)
        val missingEnglish =
            listOf(englishSpec.model, englishSpec.dictionary).filter { it !in availableNames }
        return ModelAvailability(missingCore = missingCore, missingEnglish = missingEnglish)
    }

    private fun Map<*, *>.optNonBlankString(key: String): String? =
        (this[key] as? String)?.trim()?.takeIf { it.isNotEmpty() }
}

/**
 * Минимальный рекурсивный JSON-парсер (без зависимостей от Android org.json,
 * чтобы разбор manifest.json проверялся обычными JVM-тестами).
 */
private class JsonReader(
    private val text: String,
) {
    private var position = 0

    fun parseDocument(): Any? {
        skipWhitespace()
        val value = parseValue()
        skipWhitespace()
        if (position != text.length) {
            fail("лишние символы после JSON-значения")
        }
        return value
    }

    private fun parseValue(): Any? {
        skipWhitespace()
        if (position >= text.length) fail("неожиданный конец JSON")
        return when (val ch = text[position]) {
            '{' -> parseObject()
            '[' -> parseArray()
            '"' -> parseString()
            't' -> parseLiteral("true", true)
            'f' -> parseLiteral("false", false)
            'n' -> parseLiteral("null", null)
            else -> if (ch == '-' || ch.isDigit()) parseNumber() else fail("неожиданный символ '$ch'")
        }
    }

    private fun parseObject(): Map<String, Any?> {
        expect('{')
        val result = LinkedHashMap<String, Any?>()
        skipWhitespace()
        if (peek() == '}') {
            position++
            return result
        }
        while (true) {
            skipWhitespace()
            if (peek() != '"') fail("ожидалось имя поля в объекте")
            val key = parseString()
            skipWhitespace()
            expect(':')
            val value = parseValue()
            result[key] = value
            skipWhitespace()
            when (peek()) {
                ',' -> position++
                '}' -> {
                    position++
                    return result
                }
                else -> fail("ожидалось ',' или '}' в объекте")
            }
        }
    }

    private fun parseArray(): List<Any?> {
        expect('[')
        val result = ArrayList<Any?>()
        skipWhitespace()
        if (peek() == ']') {
            position++
            return result
        }
        while (true) {
            result.add(parseValue())
            skipWhitespace()
            when (peek()) {
                ',' -> position++
                ']' -> {
                    position++
                    return result
                }
                else -> fail("ожидалось ',' или ']' в массиве")
            }
        }
    }

    private fun parseString(): String {
        expect('"')
        val sb = StringBuilder()
        while (position < text.length) {
            val ch = text[position++]
            when {
                ch == '"' -> return sb.toString()
                ch == '\\' -> {
                    if (position >= text.length) fail("обрыв escape-последовательности")
                    when (val esc = text[position++]) {
                        '"' -> sb.append('"')
                        '\\' -> sb.append('\\')
                        '/' -> sb.append('/')
                        'b' -> sb.append('\b')
                        'f' -> sb.append('\u000C')
                        'n' -> sb.append('\n')
                        'r' -> sb.append('\r')
                        't' -> sb.append('\t')
                        'u' -> {
                            if (position + 4 > text.length) fail("неполный \\uXXXX")
                            var code = 0
                            for (i in 0 until 4) {
                                val digit = Character.digit(text[position + i], 16)
                                if (digit < 0) fail("некорректная цифра в \\uXXXX")
                                code = code * 16 + digit
                            }
                            position += 4
                            sb.append(code.toChar())
                        }
                        else -> fail("неизвестная escape-последовательность '\\$esc'")
                    }
                }
                ch.code < 0x20 -> fail("неэкранированный управляющий символ в строке")
                else -> sb.append(ch)
            }
        }
        fail("незакрытая строка")
    }

    private fun parseNumber(): Double {
        val start = position
        if (peek() == '-') position++
        while (position < text.length && text[position].isDigit()) position++
        if (peek() == '.') {
            position++
            while (position < text.length && text[position].isDigit()) position++
        }
        if (peek() == 'e' || peek() == 'E') {
            position++
            if (peek() == '+' || peek() == '-') position++
            while (position < text.length && text[position].isDigit()) position++
        }
        val token = text.substring(start, position)
        return token.toDoubleOrNull() ?: fail("некорректное число '$token'")
    }

    private fun parseLiteral(
        literal: String,
        value: Any?,
    ): Any? {
        if (!text.startsWith(literal, position)) fail("ожидалось '$literal'")
        position += literal.length
        return value
    }

    private fun skipWhitespace() {
        while (position < text.length) {
            val ch = text[position]
            if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') position++ else break
        }
    }

    private fun peek(): Char? = if (position < text.length) text[position] else null

    private fun expect(expected: Char) {
        if (position >= text.length || text[position] != expected) fail("ожидался символ '$expected'")
        position++
    }

    private fun fail(message: String): Nothing =
        throw IllegalArgumentException("Некорректный JSON (позиция $position): $message")
}
