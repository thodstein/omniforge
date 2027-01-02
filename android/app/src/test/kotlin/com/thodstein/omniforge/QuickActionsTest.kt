package com.thodstein.omniforge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class QuickActionsTest {
    @Test
    fun normalizeToolAcceptsKnownToolsCaseInsensitively() {
        assertEquals(QuickActions.TOOL_OCR, QuickActions.normalizeTool("  OCR "))
        assertEquals(QuickActions.TOOL_SCANNER, QuickActions.normalizeTool("scanner"))
        assertEquals(QuickActions.TOOL_IMAGE, QuickActions.normalizeTool("Image"))
        assertEquals(QuickActions.TOOL_TOOLS, QuickActions.normalizeTool("TOOLS"))
    }

    @Test
    fun normalizeToolRejectsUnknownEmptyAndOversizedValues() {
        assertNull(QuickActions.normalizeTool(null))
        assertNull(QuickActions.normalizeTool(""))
        assertNull(QuickActions.normalizeTool("   "))
        assertNull(QuickActions.normalizeTool("unknown"))
        assertNull(QuickActions.normalizeTool("ocr;shell"))
        assertNull(QuickActions.normalizeTool("a".repeat(QuickActions.MAX_TOOL_LENGTH + 1)))
    }

    @Test
    fun parseOpenToolRequiresExactActionAndValidExtra() {
        assertEquals(
            QuickActions.TOOL_OCR,
            QuickActions.parseOpenTool(QuickActions.ACTION_OPEN_TOOL, "ocr"),
        )
        assertNull(QuickActions.parseOpenTool("android.intent.action.VIEW", "ocr"))
        assertNull(QuickActions.parseOpenTool(QuickActions.ACTION_OPEN_TOOL, null))
        assertNull(QuickActions.parseOpenTool(QuickActions.ACTION_OPEN_TOOL, "shell"))
        assertNull(QuickActions.parseOpenTool(null, "ocr"))
    }

    @Test
    fun contractConstantsStayStable() {
        assertEquals("com.thodstein.omniforge.action.OPEN_TOOL", QuickActions.ACTION_OPEN_TOOL)
        assertEquals("open_tool", QuickActions.EXTRA_OPEN_TOOL)
        assertEquals("com.thodstein.omniforge/quick_actions", QuickActions.CHANNEL)
        assertEquals(
            setOf("scanner", "ocr", "image", "tools"),
            QuickActions.SUPPORTED_TOOLS,
        )
    }
}
