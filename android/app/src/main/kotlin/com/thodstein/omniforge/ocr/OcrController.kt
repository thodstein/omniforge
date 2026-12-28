package com.thodstein.omniforge.ocr

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.floor

/**
 * Нативный OCR-движок Android для MethodChannel `com.thodstein.omniforge/ocr`.
 *
 * Методы:
 *  - `ping` → `{version, engine, modelsAvailable}` без тяжёлой инициализации ONNX Runtime;
 *  - `recognize` (map: `path`, опционально `language` = cyrillic|english, `maxSideLen`,
 *    `numThread`, `doAngle`, `boxThresh`, `boxScoreThresh`, `unclipRatio`, `token`) →
 *    JSON-строка результата; тяжёлая работа выполняется на одном фоновом потоке;
 *  - `cancel` (`{token}`) → выставляет флаг отмены (проверяется между стадиями и строками).
 *
 * Ошибки возвращаются через `result.error`: `BAD_ARGS`, `MODELS_MISSING`, `CANCELLED`,
 * `ENGINE_ERROR`, `UNSUPPORTED`. Приложение не падает на ошибках декодирования/инференса.
 */
class OcrController(
    context: Context,
    messenger: BinaryMessenger,
    private val resultPoster: (() -> Unit) -> Unit = createMainThreadPoster(),
) : MethodChannel.MethodCallHandler {
    private companion object {
        const val CHANNEL = "com.thodstein.omniforge/ocr"
        const val TAG = "OmniForgeOcr"
        const val ENGINE_NAME = "onnxruntime-android"
        val SUPPORTED_METHODS = setOf("ping", "recognize", "cancel")

        fun createMainThreadPoster(): (() -> Unit) -> Unit {
            val handler = Handler(Looper.getMainLooper())
            return { action -> handler.post(action) }
        }
    }

    private val channel = MethodChannel(messenger, CHANNEL)
    private val executor =
        Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "omniforge-ocr").apply { isDaemon = true }
        }
    private val cancelFlags = ConcurrentHashMap<String, AtomicBoolean>()
    private val store = OcrModelStore(context.applicationContext)
    private val pipeline = OcrPipeline(store)

    @Volatile
    private var disposed = false

    init {
        channel.setMethodCallHandler(this)
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        channel.setMethodCallHandler(null)
        for (flag in cancelFlags.values) flag.set(true)
        cancelFlags.clear()
        try {
            executor.execute { pipeline.close() }
        } catch (_: RejectedExecutionException) {
            pipeline.close()
        }
        executor.shutdown()
    }

    override fun onMethodCall(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        if (call.method !in SUPPORTED_METHODS) {
            result.error(
                "UNSUPPORTED",
                "Метод ${call.method} не поддерживается OCR-движком",
                null,
            )
            return
        }
        if (call.method == "ping") {
            result.success(pingPayload())
            return
        }
        if (disposed) {
            result.error("ENGINE_ERROR", "OCR-сервис остановлен", null)
            return
        }
        val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any?>()
        val token = (args["token"] as? String)?.takeIf { it.isNotBlank() }
        if (call.method == "cancel") {
            if (token != null) cancelFlags[token]?.set(true)
            result.success(null)
            return
        }
        val cancelFlag = if (token != null) AtomicBoolean(false) else null
        if (token != null && cancelFlag != null) cancelFlags[token] = cancelFlag
        val task =
            Runnable {
                try {
                    if (disposed) throw OcrEngineException("OCR-сервис остановлен")
                    val json = recognize(args, cancelFlag)
                    resultPoster { result.success(json) }
                } catch (error: OcrBadArgsException) {
                    resultPoster {
                        result.error("BAD_ARGS", error.message ?: "Некорректные аргументы OCR", null)
                    }
                } catch (error: OcrModelsMissingException) {
                    resultPoster {
                        result.error("MODELS_MISSING", error.message ?: "Модели OCR не найдены", null)
                    }
                } catch (error: OcrCancelledException) {
                    resultPoster {
                        result.error("CANCELLED", error.message ?: "Операция OCR отменена", null)
                    }
                } catch (error: OcrEngineException) {
                    resultPoster {
                        result.error("ENGINE_ERROR", error.message ?: "Ошибка OCR-движка", null)
                    }
                } catch (error: OutOfMemoryError) {
                    Log.w(TAG, "Недостаточно памяти при распознавании OCR", error)
                    resultPoster {
                        result.error(
                            "ENGINE_ERROR",
                            "Недостаточно памяти для распознавания изображения",
                            null,
                        )
                    }
                } catch (error: Exception) {
                    Log.w(TAG, "Непредвиденная ошибка OCR-движка", error)
                    resultPoster {
                        result.error(
                            "ENGINE_ERROR",
                            error.message ?: error.javaClass.simpleName,
                            null,
                        )
                    }
                } finally {
                    if (token != null) cancelFlags.remove(token)
                }
            }
        try {
            executor.execute(task)
        } catch (_: RejectedExecutionException) {
            if (token != null) cancelFlags.remove(token)
            result.error("ENGINE_ERROR", "OCR-сервис остановлен", null)
        }
    }

    private fun pingPayload(): Map<String, Any?> {
        val modelsAvailable =
            try {
                store.availability().modelsAvailable
            } catch (error: Exception) {
                Log.w(TAG, "Не удалось проверить наличие моделей OCR: ${error.message}")
                false
            }
        return mapOf(
            "version" to OcrEngine.ONNXRUNTIME_VERSION,
            "engine" to ENGINE_NAME,
            "modelsAvailable" to modelsAvailable,
        )
    }

    private fun recognize(
        args: Map<*, *>,
        cancel: AtomicBoolean?,
    ): String {
        checkOcrCancel(cancel)
        val path =
            (args["path"] as? String)?.takeIf { it.isNotBlank() }
                ?: throw OcrBadArgsException("Не передан путь к изображению")
        val language = parseLanguage(args["language"])
        val maxSideLen = args.optInt("maxSideLen") ?: OcrPreprocessMath.DEFAULT_MAX_SIDE_LEN
        if (maxSideLen !in OcrPreprocessMath.MIN_MAX_SIDE_LEN..OcrPreprocessMath.MAX_MAX_SIDE_LEN) {
            throw OcrBadArgsException(
                "maxSideLen должен быть в диапазоне " +
                    "${OcrPreprocessMath.MIN_MAX_SIDE_LEN}–${OcrPreprocessMath.MAX_MAX_SIDE_LEN}",
            )
        }
        val defaultThreads =
            OcrPreprocessMath.defaultNumThreads(Runtime.getRuntime().availableProcessors())
        val numThread = args.optInt("numThread") ?: defaultThreads
        if (numThread !in OcrPreprocessMath.MIN_NUM_THREADS..OcrPreprocessMath.MAX_NUM_THREADS) {
            throw OcrBadArgsException(
                "numThread должен быть в диапазоне " +
                    "${OcrPreprocessMath.MIN_NUM_THREADS}–${OcrPreprocessMath.MAX_NUM_THREADS}",
            )
        }
        val doAngle = args.optBool("doAngle", false)
        val boxThresh = args.optDouble("boxThresh") ?: OcrPreprocessMath.DEFAULT_BOX_THRESH
        if (!boxThresh.isFinite() || boxThresh < 0.0 || boxThresh > 1.0) {
            throw OcrBadArgsException("boxThresh должен быть в диапазоне 0.0–1.0")
        }
        val boxScoreThresh =
            args.optDouble("boxScoreThresh") ?: OcrPreprocessMath.DEFAULT_BOX_SCORE_THRESH
        if (!boxScoreThresh.isFinite() || boxScoreThresh < 0.0 || boxScoreThresh > 1.0) {
            throw OcrBadArgsException("boxScoreThresh должен быть в диапазоне 0.0–1.0")
        }
        val unclipRatio = args.optDouble("unclipRatio") ?: OcrPreprocessMath.DEFAULT_UNCLIP_RATIO
        if (!unclipRatio.isFinite() || unclipRatio <= 0.0 || unclipRatio > 10.0) {
            throw OcrBadArgsException("unclipRatio должен быть больше 0 и не больше 10")
        }
        val customModel = (args["customModel"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val customKeys = (args["customKeys"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        if (args["customModel"] != null && args["customModel"] !is String) {
            throw OcrBadArgsException("Параметр customModel должен быть строкой")
        }
        if (args["customKeys"] != null && args["customKeys"] !is String) {
            throw OcrBadArgsException("Параметр customKeys должен быть строкой")
        }
        if (language == OcrLanguage.CUSTOM && (customModel == null || customKeys == null)) {
            throw OcrBadArgsException(
                "Для пользовательской OCR-модели нужны customModel и customKeys",
            )
        }
        val options =
            OcrOptions(
                language = language,
                maxSideLen = maxSideLen,
                numThread = numThread,
                doAngle = doAngle,
                boxThresh = boxThresh,
                boxScoreThresh = boxScoreThresh,
                unclipRatio = unclipRatio,
                customModelPath = customModel,
                customKeysPath = customKeys,
            )
        val result = pipeline.recognize(path, options, cancel)
        return OcrJson.encode(result)
    }

    private fun parseLanguage(raw: Any?): OcrLanguage {
        if (raw == null) return OcrLanguage.CYRILLIC
        val text =
            raw as? String
                ?: throw OcrBadArgsException("Параметр language должен быть строкой")
        return OcrLanguage.fromWireOrNull(text)
            ?: throw OcrBadArgsException(
                "Неизвестный язык OCR: \"$text\" " +
                    "(поддерживаются: cyrillic, english, custom)",
            )
    }

    private fun Map<*, *>.optInt(key: String): Int? {
        val value = this[key] ?: return null
        if (value is Number) {
            val asDouble = value.toDouble()
            if (
                !asDouble.isFinite() ||
                asDouble != floor(asDouble) ||
                asDouble < Int.MIN_VALUE.toDouble() ||
                asDouble > Int.MAX_VALUE.toDouble()
            ) {
                throw OcrBadArgsException("Параметр $key должен быть целым числом")
            }
            return asDouble.toInt()
        }
        throw OcrBadArgsException("Параметр $key должен быть целым числом")
    }

    private fun Map<*, *>.optDouble(key: String): Double? {
        val value = this[key] ?: return null
        if (value is Number) return value.toDouble()
        throw OcrBadArgsException("Параметр $key должен быть числом")
    }

    private fun Map<*, *>.optBool(
        key: String,
        default: Boolean,
    ): Boolean {
        val value = this[key] ?: return default
        return value as? Boolean ?: throw OcrBadArgsException("Параметр $key должен быть логическим")
    }
}
