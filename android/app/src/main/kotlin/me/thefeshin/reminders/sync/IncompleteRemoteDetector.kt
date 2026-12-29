package me.thefeshin.reminders.sync

import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import me.thefeshin.reminders.core.ReminderParser
import java.io.File
import java.time.ZoneId

/**
 * Result of inspecting a freshly read remote `reminders.tsv` against the last synced local cache.
 */
data class IncompleteRemoteCheck(
    val isSuspicious: Boolean,
    val remoteCount: Int,
    val localCount: Int,
    val reason: String? = null
)

/**
 * Simple, deterministic heuristic guarding against adopting a truncated or partially-written
 * remote `reminders.tsv` (for example after a mid-write crash on another device or SAF provider).
 *
 * Given a non-empty `lastSyncedText` baseline (`localCount >= 1`), flags `remoteText` as
 * suspiciously incomplete if EITHER:
 * 1. **Mid-line truncation:** `remoteText` is non-empty, shorter in characters than
 *    `lastSyncedText`, and does **not** end with a line terminator (`\n` or `\r`). All Work
 *    Reminders clients write a trailing LF on non-empty files (`docs/FORMAT.md` §1.3), so a
 *    shorter file missing its trailing newline strongly indicates a truncated write.
 * 2. **Sudden drop to fewer than half the reminders:** adjusting the baseline for any local
 *    deletes (`effectiveBaseline = (localCount - localDeletes).coerceAtLeast(0)`), when
 *    `effectiveBaseline >= 2` and `remoteCount * 2 < effectiveBaseline` (strictly fewer than
 *    half, including an unexpected 0-byte wipe). Single-item clears (`1 -> 0`) and deleting
 *    half (`2 -> 1`, `4 -> 2`) are intentionally allowed without false positives.
 */
object IncompleteRemoteDetector {

    fun inspect(
        remoteText: String,
        lastSyncedText: String,
        localDeletes: Int = 0,
        zone: ZoneId = ZoneId.systemDefault()
    ): IncompleteRemoteCheck {
        val localCount = ReminderParser.parseReminders(from = lastSyncedText, zone = zone).size
        val remoteCount = ReminderParser.parseReminders(from = remoteText, zone = zone).size

        if (lastSyncedText.isEmpty() || localCount == 0) {
            return IncompleteRemoteCheck(
                isSuspicious = false,
                remoteCount = remoteCount,
                localCount = localCount
            )
        }

        // Rule 1: Shorter non-empty file ending mid-line without a trailing newline.
        if (remoteText.isNotEmpty() &&
            remoteText.length < lastSyncedText.length &&
            !remoteText.endsWith('\n') &&
            !remoteText.endsWith('\r')
        ) {
            return IncompleteRemoteCheck(
                isSuspicious = true,
                remoteCount = remoteCount,
                localCount = localCount,
                reason = "The file in the folder ended mid-line ($remoteCount vs $localCount on this phone)."
            )
        }

        // Rule 2: Sudden drop to strictly fewer than half the reminders (adjusted for local deletes).
        val effectiveBaseline = (localCount - localDeletes.coerceAtLeast(0)).coerceAtLeast(0)
        if (effectiveBaseline >= 2 && remoteCount * 2 < effectiveBaseline) {
            val folderWord = if (remoteCount == 1) "1 reminder" else "$remoteCount reminders"
            val phoneWord = if (localCount == 1) "1 reminder" else "$localCount reminders"
            return IncompleteRemoteCheck(
                isSuspicious = true,
                remoteCount = remoteCount,
                localCount = localCount,
                reason = "The folder has $folderWord while this phone has $phoneWord."
            )
        }

        return IncompleteRemoteCheck(
            isSuspicious = false,
            remoteCount = remoteCount,
            localCount = localCount
        )
    }
}

@Serializable
private data class RecoveryStateFile(
    val pendingCachePushFiles: List<String> = emptyList()
)

/**
 * Persists filenames whose last remote write could not be verified after read-back + retry.
 * On the next sync, those files are pushed from the local cache instead of reading the
 * potentially truncated remote copy as truth.
 */
class RecoveryStateStore(private val file: File) {
    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
    }

    fun readPendingPushFiles(): Set<String> {
        if (!file.exists() || !file.isFile) return emptySet()
        val raw = file.readText(Charsets.UTF_8)
        if (raw.isBlank()) return emptySet()
        return try {
            json.decodeFromString<RecoveryStateFile>(raw).pendingCachePushFiles.toSet()
        } catch (_: Throwable) {
            emptySet()
        }
    }

    fun markPendingPush(fileName: String): Set<String> {
        val updated = readPendingPushFiles() + fileName
        writeAll(updated)
        return updated
    }

    fun clearPendingPush(fileName: String): Set<String> {
        val updated = readPendingPushFiles() - fileName
        writeAll(updated)
        return updated
    }

    fun clearAll() {
        if (file.exists()) {
            file.delete()
        }
    }

    private fun writeAll(files: Set<String>) {
        if (files.isEmpty()) {
            clearAll()
            return
        }
        val encoded = json.encodeToString(RecoveryStateFile(files.sorted()))
        LocalAppBackend.atomicWriteBytes(file, Utf8Strict.encode(encoded))
    }
}
