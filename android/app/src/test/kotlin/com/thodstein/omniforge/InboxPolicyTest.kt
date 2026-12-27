package com.thodstein.omniforge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files

class InboxPolicyTest {
    @Test
    fun constantsMatchLimits() {
        assertEquals(200L * 1024L * 1024L, InboxPolicy.MAX_EXTERNAL_FILE_BYTES)
        assertEquals(256L * 1024L * 1024L, InboxPolicy.MAX_EXTERNAL_TOTAL_BYTES)
        assertEquals(100, InboxPolicy.MAX_EXTERNAL_FILES)
        assertEquals(128L * 1024L * 1024L, InboxPolicy.MAX_SHARE_FILE_BYTES)
        assertEquals(256L * 1024L * 1024L, InboxPolicy.MAX_SHARE_TOTAL_BYTES)
        assertEquals(100, InboxPolicy.MAX_SHARE_FILES)
        assertEquals(24L * 60L * 60L * 1000L, InboxPolicy.STALE_INBOX_AGE_MS)
    }

    @Test
    fun copyBudgetEnforcesPerFileTotalAndFileCount() {
        val perFile = InboxPolicy.CopyBudget(maxFileBytes = 10, maxTotalBytes = 100, maxFiles = 5)
        val tooBig = ByteArrayOutputStream()
        assertFalse(InboxPolicy.copyWithBudget(ByteArrayInputStream(ByteArray(11)), tooBig, perFile))
        assertEquals(0, perFile.fileCount)
        assertEquals(0L, perFile.totalBytes)

        val ok = ByteArrayOutputStream()
        assertTrue(InboxPolicy.copyWithBudget(ByteArrayInputStream(ByteArray(10)), ok, perFile))
        assertEquals(10, ok.size())
        assertEquals(1, perFile.fileCount)
        assertEquals(10L, perFile.totalBytes)

        val total = InboxPolicy.CopyBudget(maxFileBytes = 100, maxTotalBytes = 15, maxFiles = 5)
        val first = ByteArrayOutputStream()
        assertTrue(InboxPolicy.copyWithBudget(ByteArrayInputStream(ByteArray(10)), first, total))
        val second = ByteArrayOutputStream()
        assertFalse(InboxPolicy.copyWithBudget(ByteArrayInputStream(ByteArray(6)), second, total))
        assertEquals(10L, total.totalBytes)
        assertEquals(1, total.fileCount)

        val exactRemaining = ByteArrayOutputStream()
        assertTrue(InboxPolicy.copyWithBudget(ByteArrayInputStream(ByteArray(5)), exactRemaining, total))
        assertEquals(15L, total.totalBytes)
        assertEquals(2, total.fileCount)
        assertFalse(total.canAcceptFile())
        assertFalse(InboxPolicy.copyWithBudget(ByteArrayInputStream(ByteArray(1)), ByteArrayOutputStream(), total))

        val count = InboxPolicy.CopyBudget(maxFileBytes = 10, maxTotalBytes = 1000, maxFiles = 2)
        assertTrue(InboxPolicy.copyWithBudget(ByteArrayInputStream(ByteArray(0)), ByteArrayOutputStream(), count))
        assertTrue(InboxPolicy.copyWithBudget(ByteArrayInputStream(ByteArray(1)), ByteArrayOutputStream(), count))
        assertEquals(2, count.fileCount)
        assertFalse(count.canAcceptFile())
        assertFalse(InboxPolicy.copyWithBudget(ByteArrayInputStream(ByteArray(1)), ByteArrayOutputStream(), count))
    }

    @Test
    fun copyWithBudgetHandlesEmptyStreamAndRejectsNegativeRecord() {
        val budget = InboxPolicy.externalBudget()
        val output = ByteArrayOutputStream()
        assertTrue(InboxPolicy.copyWithBudget(ByteArrayInputStream(ByteArray(0)), output, budget))
        assertEquals(1, budget.fileCount)
        assertEquals(0L, budget.totalBytes)
        assertTrue(budget.record(10L))
        assertFalse(budget.record(-1L))
        assertEquals(10L, budget.totalBytes)
        assertEquals(
            InboxPolicy.MAX_EXTERNAL_TOTAL_BYTES - 10L,
            budget.remainingTotalBytes,
        )
        assertEquals(InboxPolicy.MAX_EXTERNAL_FILE_BYTES, budget.fileLimitForNext())
    }

    @Test
    fun isStaleUsesInclusiveBoundaryAndRejectsNonPositiveAge() {
        val now = 100L * InboxPolicy.STALE_INBOX_AGE_MS
        assertFalse(InboxPolicy.isStale(now, now))
        assertFalse(InboxPolicy.isStale(now - InboxPolicy.STALE_INBOX_AGE_MS + 1, now))
        assertTrue(InboxPolicy.isStale(now - InboxPolicy.STALE_INBOX_AGE_MS, now))
        assertTrue(InboxPolicy.isStale(0L, now))
        assertFalse(InboxPolicy.isStale(now, now, maxAgeMs = 0L))
        assertFalse(InboxPolicy.isStale(now - 100L, now, maxAgeMs = -5L))
    }

    @Test
    fun cleanupStaleEntriesRemovesOnlyOldChildrenRecursively() {
        val root = Files.createTempDirectory("omniforge_inbox_test_").toFile()
        try {
            val now = System.currentTimeMillis()
            val oldDir = File(root, "old").apply { mkdirs() }
            val nested =
                File(oldDir, "nested/file.txt").apply {
                    parentFile?.mkdirs()
                    writeText("old")
                }
            val freshDir = File(root, "fresh").apply { mkdirs() }
            val freshFile = File(freshDir, "keep.pdf").apply { writeText("fresh") }
            val oldTime = now - InboxPolicy.STALE_INBOX_AGE_MS - 1000L
            nested.setLastModified(oldTime)
            oldDir.setLastModified(oldTime)
            freshFile.setLastModified(now)
            freshDir.setLastModified(now)

            val removed = InboxPolicy.cleanupStaleEntries(root, now)
            assertEquals(1, removed)
            assertFalse(oldDir.exists())
            assertTrue(freshDir.exists())
            assertTrue(freshFile.exists())
            assertEquals(0, InboxPolicy.cleanupStaleEntries(File(root, "missing"), now))
        } finally {
            root.deleteRecursively()
        }
    }
}
