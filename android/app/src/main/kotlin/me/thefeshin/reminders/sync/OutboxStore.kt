package me.thefeshin.reminders.sync

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File

/**
 * Serializable domain mutations queued in the offline outbox when the active [FolderBackend]
 * is unreachable, then replayed strictly in FIFO order when the backend returns.
 */
@Serializable
sealed interface SyncOperation {
    @Serializable
    @SerialName("add_reminder")
    data class AddReminder(val line: String) : SyncOperation

    @Serializable
    @SerialName("update_reminder")
    data class UpdateReminder(val id: String, val line: String) : SyncOperation

    @Serializable
    @SerialName("set_subtask")
    data class SetSubtask(
        val reminderId: String,
        val subtaskId: String,
        val done: Boolean
    ) : SyncOperation

    @Serializable
    @SerialName("advance_repeating")
    data class AdvanceRepeating(
        val id: String,
        val nowEpochMillis: Long,
        val zoneId: String
    ) : SyncOperation

    @Serializable
    @SerialName("delete_reminder")
    data class DeleteReminder(val id: String) : SyncOperation

    @Serializable
    @SerialName("reinsert_reminder")
    data class ReinsertReminder(val line: String, val index: Int) : SyncOperation

    @Serializable
    @SerialName("complete_keeping")
    data class CompleteKeeping(
        val id: String,
        val nowEpochMillis: Long,
        val zoneId: String
    ) : SyncOperation

    @Serializable
    @SerialName("undo_complete_keeping_reinsert")
    data class UndoCompleteKeepingReinsert(
        val completedLine: String,
        val line: String,
        val index: Int
    ) : SyncOperation

    @Serializable
    @SerialName("undo_complete_keeping_replace")
    data class UndoCompleteKeepingReplace(
        val completedLine: String,
        val id: String,
        val line: String
    ) : SyncOperation

    @Serializable
    @SerialName("restore_completed")
    data class RestoreCompleted(val exactLine: String) : SyncOperation

    @Serializable
    @SerialName("delete_completed")
    data class DeleteCompleted(val exactLine: String) : SyncOperation

    @Serializable
    @SerialName("append_completed")
    data class AppendCompleted(val exactLine: String) : SyncOperation

    @Serializable
    @SerialName("clear_completed")
    data object ClearCompleted : SyncOperation
}

/**
 * Atomic, file-backed FIFO queue of [SyncOperation]s.
 */
class OutboxStore(private val file: File) {
    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
    }

    fun readAll(): List<SyncOperation> {
        if (!file.exists() || !file.isFile) return emptyList()
        val raw = file.readText(Charsets.UTF_8)
        if (raw.isBlank()) return emptyList()
        return try {
            json.decodeFromString<List<SyncOperation>>(raw)
        } catch (_: Throwable) {
            emptyList()
        }
    }

    fun enqueue(operation: SyncOperation): List<SyncOperation> {
        val updated = readAll() + operation
        writeAll(updated)
        return updated
    }

    fun dropFirst(): List<SyncOperation> {
        val current = readAll()
        if (current.isEmpty()) return emptyList()
        val remaining = current.drop(1)
        writeAll(remaining)
        return remaining
    }

    fun clear() {
        if (file.exists()) {
            file.delete()
        }
    }

    fun size(): Int = readAll().size

    private fun writeAll(ops: List<SyncOperation>) {
        if (ops.isEmpty()) {
            clear()
            return
        }
        val encoded = json.encodeToString(ops)
        LocalAppBackend.atomicWriteBytes(file, Utf8Strict.encode(encoded))
    }
}
