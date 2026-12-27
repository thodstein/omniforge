package com.thodstein.omniforge

import java.io.File
import java.io.InputStream
import java.io.OutputStream

/**
 * Политика ограничений и очистки временных Inbox-каталогов Android
 * (`cache/external_inbox`, `cache/shared_inbox`).
 *
 * Чистая Kotlin-логика без Android API (проверяется JVM-тестами): лимиты
 * копирования (на файл, суммарный объём и число файлов), потоковое копирование
 * с проверкой бюджета и удаление устаревших (старше [STALE_INBOX_AGE_MS]) входов.
 */
object InboxPolicy {
    const val MAX_EXTERNAL_FILE_BYTES = 200L * 1024L * 1024L
    const val MAX_EXTERNAL_TOTAL_BYTES = 256L * 1024L * 1024L
    const val MAX_EXTERNAL_FILES = 100

    const val MAX_SHARE_FILE_BYTES = 128L * 1024L * 1024L
    const val MAX_SHARE_TOTAL_BYTES = 256L * 1024L * 1024L
    const val MAX_SHARE_FILES = 100

    const val STALE_INBOX_AGE_MS = 24L * 60L * 60L * 1000L
    const val COPY_BUFFER_SIZE = 64 * 1024

    /**
     * Бюджет копирования файлов одного Intent: не более [maxFiles] файлов,
     * каждый не больше [maxFileBytes] и суммарно не больше [maxTotalBytes].
     */
    class CopyBudget(
        val maxFileBytes: Long,
        val maxTotalBytes: Long,
        val maxFiles: Int,
    ) {
        var totalBytes: Long = 0L
            private set

        var fileCount: Int = 0
            private set

        val remainingTotalBytes: Long
            get() = (maxTotalBytes - totalBytes).coerceAtLeast(0L)

        /** Можно ли начинать копирование следующего файла. */
        fun canAcceptFile(): Boolean = fileCount < maxFiles && remainingTotalBytes > 0L

        /** Предел размера для очередного файла с учётом остатка общего бюджета. */
        fun fileLimitForNext(): Long = minOf(maxFileBytes, remainingTotalBytes)

        /** Учитывает записанные байты; `false`, если превышен общий лимит. */
        fun record(bytes: Long): Boolean {
            if (bytes < 0) return false
            if (totalBytes + bytes > maxTotalBytes) return false
            totalBytes += bytes
            return true
        }

        /** Фиксирует успешно скопированный файл. */
        fun onFileCompleted() {
            fileCount += 1
        }
    }

    fun externalBudget(): CopyBudget =
        CopyBudget(
            maxFileBytes = MAX_EXTERNAL_FILE_BYTES,
            maxTotalBytes = MAX_EXTERNAL_TOTAL_BYTES,
            maxFiles = MAX_EXTERNAL_FILES,
        )

    fun shareBudget(): CopyBudget =
        CopyBudget(
            maxFileBytes = MAX_SHARE_FILE_BYTES,
            maxTotalBytes = MAX_SHARE_TOTAL_BYTES,
            maxFiles = MAX_SHARE_FILES,
        )

    /**
     * Потоково копирует [source] в [target] с учётом [budget].
     *
     * Возвращает `false` при превышении лимита файла/объёма/числа файлов или
     * прерывании потока; частично записанные данные остаются на вызывающем
     * (который обязан удалить целевой файл). При успехе учитывает файл в бюджете.
     */
    fun copyWithBudget(
        source: InputStream,
        target: OutputStream,
        budget: CopyBudget,
    ): Boolean {
        if (!budget.canAcceptFile()) return false
        val fileLimit = budget.fileLimitForNext()
        val buffer = ByteArray(COPY_BUFFER_SIZE)
        var copied = 0L
        while (true) {
            if (Thread.currentThread().isInterrupted) return false
            val read = source.read(buffer)
            if (read < 0) break
            if (read == 0) continue
            copied += read
            if (copied > fileLimit) return false
            if (!budget.record(read.toLong())) return false
            target.write(buffer, 0, read)
        }
        budget.onFileCompleted()
        return true
    }

    /** `true`, если элемент изменён не позднее чем [maxAgeMs] назад. */
    fun isStale(
        lastModifiedMs: Long,
        nowMs: Long,
        maxAgeMs: Long = STALE_INBOX_AGE_MS,
    ): Boolean {
        if (maxAgeMs <= 0L) return false
        return nowMs - lastModifiedMs >= maxAgeMs
    }

    /**
     * Удаляет устаревшие непосредственные дочерние элементы [root]
     * (рекурсивно). Возвращает число удалённых элементов; ошибки отдельных
     * файлов не прерывают очистку остальных.
     */
    fun cleanupStaleEntries(
        root: File,
        nowMs: Long,
        maxAgeMs: Long = STALE_INBOX_AGE_MS,
    ): Int {
        if (!root.isDirectory) return 0
        val children = root.listFiles() ?: return 0
        var removed = 0
        for (child in children) {
            try {
                if (isStale(child.lastModified(), nowMs, maxAgeMs) && deleteRecursively(child)) {
                    removed++
                }
            } catch (_: Exception) {
                continue
            }
        }
        return removed
    }

    private fun deleteRecursively(target: File): Boolean {
        if (target.isDirectory) {
            val children = target.listFiles()
            if (children != null) {
                for (child in children) {
                    deleteRecursively(child)
                }
            }
        }
        return target.delete()
    }
}
