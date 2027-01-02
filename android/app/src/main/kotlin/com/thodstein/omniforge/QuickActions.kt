package com.thodstein.omniforge

import java.util.Locale

/**
 * Контракт быстрых действий Android: статические ярлыки приложения и плитка
 * быстрых настроек передают инструмент через action [ACTION_OPEN_TOOL] и extra
 * [EXTRA_OPEN_TOOL]; [MainActivity] доставляет его в Dart по MethodChannel
 * [CHANNEL] (событие `onOpenTool`, а при холодном запуске — `takePendingTool`).
 *
 * Чистые функции разбора покрываются JVM-тестами без Android API.
 */
object QuickActions {
    const val ACTION_OPEN_TOOL = "com.thodstein.omniforge.action.OPEN_TOOL"
    const val EXTRA_OPEN_TOOL = "open_tool"
    const val CHANNEL = "com.thodstein.omniforge/quick_actions"

    const val TOOL_SCANNER = "scanner"
    const val TOOL_OCR = "ocr"
    const val TOOL_IMAGE = "image"
    const val TOOL_TOOLS = "tools"

    const val MAX_TOOL_LENGTH = 16

    /** Поддерживаемые значения `open_tool`. */
    val SUPPORTED_TOOLS: Set<String> = setOf(TOOL_SCANNER, TOOL_OCR, TOOL_IMAGE, TOOL_TOOLS)

    /** Нормализует значение инструмента (trim + lower-case); `null`, если неизвестно. */
    fun normalizeTool(raw: String?): String? {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty() || trimmed.length > MAX_TOOL_LENGTH) return null
        val normalized = trimmed.lowercase(Locale.ROOT)
        return normalized.takeIf { it in SUPPORTED_TOOLS }
    }

    /** Разбирает Intent быстрого действия: нужен точный action и валидный extra. */
    fun parseOpenTool(
        action: String?,
        extra: String?,
    ): String? {
        if (action != ACTION_OPEN_TOOL) return null
        return normalizeTool(extra)
    }
}
