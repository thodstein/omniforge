package com.thodstein.omniforge.ocr

import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import ai.onnxruntime.TensorInfo
import android.content.Context
import android.content.res.AssetManager
import android.util.Log
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean

/** Некорректные аргументы вызова MethodChannel OCR (PlatformException BAD_ARGS). */
class OcrBadArgsException(
    message: String,
) : IllegalArgumentException(message)

/** Модели/словари отсутствуют в ассетах и не были скопированы ранее (PlatformException MODELS_MISSING). */
class OcrModelsMissingException(
    message: String,
) : RuntimeException(message)

/** Операция прервана по токену cancel (PlatformException CANCELLED). */
class OcrCancelledException : RuntimeException("Операция OCR отменена")

/** Ошибка декодирования изображения или инференса OCR (PlatformException ENGINE_ERROR). */
class OcrEngineException(
    message: String,
    cause: Throwable? = null,
) : RuntimeException(message, cause)

internal fun checkOcrCancel(cancel: AtomicBoolean?) {
    if (cancel?.get() == true) throw OcrCancelledException()
}

/**
 * Хранилище OCR-моделей: читает manifest.json/models.sha256 из `assets/models/`,
 * лениво копирует нужные модели и словари в приватный каталог `filesDir/ocr_models/`
 * (только чтение ассетов приложения, никаких сетевых операций и разрешений).
 * Целостность скопированных файлов проверяется по SHA-256 из models.sha256.
 */
class OcrModelStore(
    context: Context,
) {
    private companion object {
        const val TAG = "OmniForgeOcr"
        const val STORE_DIR_NAME = "ocr_models"
        const val COPY_BUFFER_SIZE = 64 * 1024
    }

    private val assets: AssetManager = context.applicationContext.assets
    private val storeDir = File(context.applicationContext.filesDir, STORE_DIR_NAME)
    private val verifiedNames = ConcurrentHashMap.newKeySet<String>()
    private val dictionaryCache = ConcurrentHashMap<String, List<String>>()

    @Volatile
    private var cachedAssetNames: Set<String>? = null

    /** Манифест моделей; при отсутствии/повреждении manifest.json действуют значения по умолчанию. */
    val manifest: OcrManifest by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        val json =
            readAssetText("${OcrModelManifest.MODELS_ASSET_DIR}/${OcrModelManifest.MANIFEST_FILE}")
        OcrModelManifest.resolve(json)
    }

    /** Ожидаемые SHA-256 файлов моделей из `assets/models/models.sha256` (может быть пустым). */
    val sha256ByName: Map<String, String> by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        val text =
            readAssetText("${OcrModelManifest.MODELS_ASSET_DIR}/${OcrModelManifest.SHA256_FILE}")
        if (text == null) emptyMap() else OcrModelManifest.parseSha256(text)
    }

    private fun readAssetText(assetPath: String): String? =
        try {
            assets.open(assetPath).bufferedReader(Charsets.UTF_8).use { it.readText() }
        } catch (_: IOException) {
            // Ассет отсутствует или нечитаем (например, пакет моделей не установлен) — используем значения по умолчанию.
            null
        }

    /** Имена файлов в каталоге `assets/models/` (кэшируются: ассеты неизменны в рамках процесса). */
    fun assetNames(): Set<String> {
        val cached = cachedAssetNames
        if (cached != null) return cached
        val loaded =
            try {
                assets
                    .list(OcrModelManifest.MODELS_ASSET_DIR)
                    ?.filterNotNull()
                    ?.filter { it.isNotBlank() }
                    ?.toSet()
                    ?: emptySet()
            } catch (error: IOException) {
                Log.w(TAG, "Не удалось прочитать список ассетов моделей OCR: ${error.message}")
                emptySet()
            }
        cachedAssetNames = loaded
        return loaded
    }

    /** Объединение имён ассетов и уже скопированных непустых файлов моделей. */
    fun availableNames(): Set<String> {
        val names = LinkedHashSet<String>()
        names.addAll(assetNames())
        val localFiles = storeDir.listFiles()
        if (localFiles != null) {
            for (file in localFiles) {
                if (file.isFile && !file.name.endsWith(".tmp") && file.length() > 0L) {
                    names.add(file.name)
                }
            }
        }
        return names
    }

    /** Проверка наличия моделей для `ping` (без копирования и загрузки в ONNX Runtime). */
    fun availability(): ModelAvailability = OcrModelManifest.checkAvailability(manifest, availableNames())

    /**
     * Гарантирует наличие локальных копий всех файлов, нужных для распознавания языка
     * (детектор, rec-модель, словарь и, при doAngle, классификатор).
     */
    fun ensureRequiredFiles(
        language: OcrLanguage,
        includeClassifier: Boolean,
        cancel: AtomicBoolean?,
    ): Map<String, File> {
        checkOcrCancel(cancel)
        val required =
            OcrModelManifest.requiredLanguageFiles(manifest, language, includeClassifier)
        val available = availableNames()
        val missing = required.filter { it !in available }
        if (missing.isNotEmpty()) {
            throw OcrModelsMissingException(
                "Не найдены файлы моделей OCR (${language.wireName}): ${missing.joinToString(", ")}. " +
                    "Установите пакет моделей командой scripts/fetch_android_models.sh.",
            )
        }
        val result = LinkedHashMap<String, File>(required.size)
        for (name in required) {
            checkOcrCancel(cancel)
            result[name] = ensureLocalFile(name, cancel)
        }
        return result
    }

    /**
     * Возвращает локальный файл модели/словаря, при необходимости копируя его из ассетов.
     * Существующая копия проверяется по SHA-256 (если хеш есть в models.sha256) и при
     * повреждении перекопируется; копирование идёт во временный `.tmp` с атомарной заменой.
     */
    fun ensureLocalFile(
        name: String,
        cancel: AtomicBoolean?,
    ): File {
        checkOcrCancel(cancel)
        if (!isValidModelName(name)) {
            throw OcrEngineException("Некорректное имя файла модели OCR: $name")
        }
        val target = File(storeDir, name)
        val expectedSha = sha256ByName[name]
        if (target.isFile && target.length() > 0L) {
            if (verifiedNames.contains(name)) return target
            if (expectedSha == null) {
                verifiedNames.add(name)
                return target
            }
            val existingSha =
                try {
                    sha256Hex(target)
                } catch (error: IOException) {
                    throw OcrEngineException(
                        "Не удалось прочитать локальную копию модели $name: ${error.message}",
                        error,
                    )
                }
            if (existingSha.equals(expectedSha, ignoreCase = true)) {
                verifiedNames.add(name)
                return target
            }
            Log.w(TAG, "Контрольная сумма локальной копии $name не совпала, перекопирую из ассетов")
        }
        if (name !in assetNames()) {
            throw OcrModelsMissingException(
                "Файл модели $name отсутствует в ассетах приложения. " +
                    "Установите пакет моделей командой scripts/fetch_android_models.sh.",
            )
        }
        checkOcrCancel(cancel)
        if (!storeDir.isDirectory && !storeDir.mkdirs()) {
            throw OcrEngineException("Не удалось создать каталог моделей OCR: ${storeDir.absolutePath}")
        }
        val temp = File(storeDir, "$name.tmp")
        try {
            assets.open("${OcrModelManifest.MODELS_ASSET_DIR}/$name").use { input ->
                FileOutputStream(temp).use { output ->
                    val buffer = ByteArray(COPY_BUFFER_SIZE)
                    while (true) {
                        checkOcrCancel(cancel)
                        val read = input.read(buffer)
                        if (read < 0) break
                        if (read > 0) output.write(buffer, 0, read)
                    }
                    output.flush()
                }
            }
            if (temp.length() <= 0L) {
                throw OcrEngineException("Скопированный ассет модели $name пуст")
            }
            if (expectedSha != null) {
                checkOcrCancel(cancel)
                val actualSha = sha256Hex(temp)
                if (!actualSha.equals(expectedSha, ignoreCase = true)) {
                    throw OcrEngineException(
                        "Контрольная сумма модели $name не совпадает с models.sha256: ассет повреждён",
                    )
                }
            }
            try {
                Files.move(
                    temp.toPath(),
                    target.toPath(),
                    StandardCopyOption.REPLACE_EXISTING,
                    StandardCopyOption.ATOMIC_MOVE,
                )
            } catch (_: AtomicMoveNotSupportedException) {
                Files.move(temp.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING)
            } catch (_: UnsupportedOperationException) {
                Files.move(temp.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING)
            }
            verifiedNames.add(name)
            return target
        } catch (error: OcrCancelledException) {
            deleteTempQuietly(temp, name)
            throw error
        } catch (error: OcrEngineException) {
            deleteTempQuietly(temp, name)
            throw error
        } catch (error: OcrModelsMissingException) {
            deleteTempQuietly(temp, name)
            throw error
        } catch (error: IOException) {
            deleteTempQuietly(temp, name)
            throw OcrEngineException(
                "Не удалось скопировать модель $name из ассетов: ${error.message}",
                error,
            )
        } catch (error: RuntimeException) {
            deleteTempQuietly(temp, name)
            throw error
        } catch (error: Error) {
            deleteTempQuietly(temp, name)
            throw error
        }
    }

    /** Читает словарь (по строкам UTF-8) из локальной копии; результат кэшируется. */
    fun loadDictionary(
        name: String,
        cancel: AtomicBoolean?,
    ): List<String> {
        checkOcrCancel(cancel)
        val cached = dictionaryCache[name]
        if (cached != null) return cached
        val file = ensureLocalFile(name, cancel)
        checkOcrCancel(cancel)
        val result = parseDictionaryLines(file, name, cancel)
        dictionaryCache[name] = result
        return result
    }

    /** Читает пользовательский словарь OCR (TXT, UTF-8) без копирования в assets-store. */
    fun loadDictionaryFile(
        file: File,
        cancel: AtomicBoolean?,
    ): List<String> {
        checkOcrCancel(cancel)
        if (!file.isFile || file.length() <= 0L) {
            throw OcrModelsMissingException("Файл словаря OCR не найден или пуст: ${file.name}")
        }
        val key = "file:${file.absolutePath}"
        dictionaryCache[key]?.let { return it }
        val result = parseDictionaryLines(file, file.name, cancel)
        dictionaryCache[key] = result
        return result
    }

    private fun parseDictionaryLines(
        file: File,
        name: String,
        cancel: AtomicBoolean?,
    ): List<String> {
        checkOcrCancel(cancel)
        val lines =
            try {
                file.readLines(Charsets.UTF_8).map { it.trimEnd('\r') }.toMutableList()
            } catch (error: IOException) {
                throw OcrEngineException("Не удалось прочитать словарь OCR $name: ${error.message}", error)
            }
        if (lines.isNotEmpty()) {
            lines[0] = lines[0].removePrefix("\uFEFF")
        }
        while (lines.isNotEmpty() && lines.last().isEmpty()) {
            lines.removeAt(lines.size - 1)
        }
        if (lines.isEmpty()) {
            throw OcrEngineException("Словарь OCR $name пуст")
        }
        return lines.toList()
    }

    private fun isValidModelName(name: String): Boolean =
        name.isNotBlank() &&
            name != "." &&
            name != ".." &&
            !name.contains('/') &&
            !name.contains('\\') &&
            File(name).name == name

    private fun deleteTempQuietly(
        temp: File,
        name: String,
    ) {
        try {
            if (temp.exists() && !temp.delete()) {
                Log.w(TAG, "Не удалось удалить временный файл модели $name")
            }
        } catch (error: Exception) {
            Log.w(TAG, "Не удалось удалить временный файл модели $name: ${error.message}")
        }
    }

    private fun sha256Hex(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        FileInputStream(file).use { input ->
            val buffer = ByteArray(COPY_BUFFER_SIZE)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                if (read > 0) digest.update(buffer, 0, read)
            }
        }
        val bytes = digest.digest()
        val builder = StringBuilder(bytes.size * 2)
        for (byte in bytes) {
            builder.append(String.format(Locale.ROOT, "%02x", byte.toInt() and 0xFF))
        }
        return builder.toString()
    }
}

/**
 * Владелец сессий ONNX Runtime (детектор, классификатор, rec-модели по языкам).
 * Все методы вызываются строго из одного фонового потока [OcrController];
 * при смене numThread соответствующая сессия пересоздаётся.
 *
 * Телеметрия ONNX Runtime отключена двумя рубежами: переменная окружения
 * ORT_DISABLE_TELEMETRY=1 до инициализации нативной библиотеки и setTelemetry(false)
 * после создания окружения; ContentProvider телеметрии удалён из манифеста приложения.
 */
class OcrEngine(
    private val store: OcrModelStore,
) : AutoCloseable {
    companion object {
        private const val TAG = "OmniForgeOcr"
        const val ONNXRUNTIME_VERSION = "1.32.0"
        private const val TELEMETRY_ENV_VAR = "ORT_DISABLE_TELEMETRY"
    }

    private var environment: OrtEnvironment? = null
    private var detSession: OrtSession? = null
    private var detThreads = -1
    private var clsSession: OrtSession? = null
    private var clsThreads = -1
    private val recSessions = HashMap<OcrLanguage, OrtSession>()
    private val recThreads = HashMap<OcrLanguage, Int>()
    private val customRecSessions = HashMap<String, OrtSession>()
    private val customRecThreads = HashMap<String, Int>()
    private var closed = false

    init {
        disableOnnxTelemetryEnv()
    }

    private fun disableOnnxTelemetryEnv() {
        try {
            android.system.Os.setenv(TELEMETRY_ENV_VAR, "1", true)
        } catch (error: Exception) {
            Log.w(TAG, "Не удалось выставить $TELEMETRY_ENV_VAR=1: ${error.message}")
        }
    }

    /** Ленивая инициализация ONNX Runtime (нативная библиотека загружается при первом обращении). */
    fun environment(): OrtEnvironment {
        if (closed) throw OcrEngineException("OCR-движок остановлен")
        val existing = environment
        if (existing != null) return existing
        val created =
            try {
                OrtEnvironment.getEnvironment()
            } catch (error: Exception) {
                throw OcrEngineException("Не удалось инициализировать ONNX Runtime: ${error.message}", error)
            } catch (error: LinkageError) {
                throw OcrEngineException("Не удалось загрузить нативную библиотеку ONNX Runtime", error)
            }
        try {
            created.setTelemetry(false)
        } catch (error: Exception) {
            Log.w(TAG, "Не удалось отключить телеметрию ONNX Runtime через API: ${error.message}")
        }
        environment = created
        return created
    }

    fun detSession(
        file: File,
        threads: Int,
        cancel: AtomicBoolean?,
    ): OrtSession {
        if (closed) throw OcrEngineException("OCR-движок остановлен")
        checkOcrCancel(cancel)
        val existing = detSession
        if (existing != null && detThreads == threads) return existing
        val created = createSession(file, threads)
        if (existing != null && existing !== created) closeQuietly(existing, "детектора")
        detSession = created
        detThreads = threads
        checkOcrCancel(cancel)
        return created
    }

    fun clsSession(
        file: File,
        threads: Int,
        cancel: AtomicBoolean?,
    ): OrtSession {
        if (closed) throw OcrEngineException("OCR-движок остановлен")
        checkOcrCancel(cancel)
        val existing = clsSession
        if (existing != null && clsThreads == threads) return existing
        val created = createSession(file, threads)
        if (existing != null && existing !== created) closeQuietly(existing, "классификатора")
        clsSession = created
        clsThreads = threads
        checkOcrCancel(cancel)
        return created
    }

    fun recSession(
        language: OcrLanguage,
        file: File,
        threads: Int,
        cancel: AtomicBoolean?,
    ): OrtSession {
        if (closed) throw OcrEngineException("OCR-движок остановлен")
        checkOcrCancel(cancel)
        if (language == OcrLanguage.CUSTOM) {
            val key = file.absolutePath
            val existing = customRecSessions[key]
            if (existing != null && customRecThreads[key] == threads) return existing
            val created = createSession(file, threads)
            if (existing != null && existing !== created) {
                closeQuietly(existing, "пользовательского распознавателя")
            }
            customRecSessions[key] = created
            customRecThreads[key] = threads
            checkOcrCancel(cancel)
            return created
        }
        val existing = recSessions[language]
        if (existing != null && recThreads[language] == threads) return existing
        val created = createSession(file, threads)
        if (existing != null && existing !== created) {
            closeQuietly(existing, "распознавателя ${language.wireName}")
        }
        recSessions[language] = created
        recThreads[language] = threads
        checkOcrCancel(cancel)
        return created
    }

    /** Имя единственного входа модели (не хардкодим `x`). */
    fun inputName(session: OrtSession): String =
        session.inputNames.firstOrNull()
            ?: throw OcrEngineException("Модель ONNX не содержит входных тензоров")

    /** Форма входа модели (отрицательные значения — динамические оси). */
    fun inputShape(session: OrtSession): LongArray {
        val name = inputName(session)
        val info =
            try {
                session.inputInfo[name]?.info as? TensorInfo
            } catch (error: Exception) {
                throw OcrEngineException("Не удалось прочитать вход модели ONNX: ${error.message}", error)
            }
        return info?.shape?.copyOf() ?: LongArray(0)
    }

    private fun createSession(
        file: File,
        threads: Int,
    ): OrtSession {
        val options = OrtSession.SessionOptions()
        try {
            options.setIntraOpNumThreads(threads)
            options.setInterOpNumThreads(1)
            options.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            return environment().createSession(file.absolutePath, options)
        } catch (error: OcrEngineException) {
            throw error
        } catch (error: Exception) {
            throw OcrEngineException(
                "Не удалось загрузить модель OCR ${file.name}: ${error.message}",
                error,
            )
        } catch (error: OutOfMemoryError) {
            throw OcrEngineException("Недостаточно памяти для загрузки модели OCR ${file.name}", error)
        } finally {
            try {
                options.close()
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось закрыть SessionOptions OCR: ${error.message}")
            }
        }
    }

    override fun close() {
        if (closed) return
        closed = true
        val classifier = clsSession
        clsSession = null
        clsThreads = -1
        if (classifier != null) closeQuietly(classifier, "классификатора")
        for ((language, session) in recSessions) {
            closeQuietly(session, "распознавателя ${language.wireName}")
        }
        recSessions.clear()
        recThreads.clear()
        for ((key, session) in customRecSessions) {
            closeQuietly(session, "пользовательского распознавателя $key")
        }
        customRecSessions.clear()
        customRecThreads.clear()
        val detector = detSession
        detSession = null
        detThreads = -1
        if (detector != null) closeQuietly(detector, "детектора")
        // OrtEnvironment — процессный синглтон; не закрываем его, чтобы не ломать повторную инициализацию.
        environment = null
    }

    private fun closeQuietly(
        session: OrtSession,
        label: String,
    ) {
        try {
            session.close()
        } catch (error: Exception) {
            Log.w(TAG, "Не удалось закрыть сессию $label: ${error.message}")
        }
    }
}
