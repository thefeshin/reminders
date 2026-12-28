package me.thefeshin.reminders.data

import me.thefeshin.reminders.core.CompletedEntry
import me.thefeshin.reminders.core.Reminder
import me.thefeshin.reminders.core.ReminderTSVLine
import java.io.File
import java.time.Instant

/**
 * Describes the active storage backend for UI footers and future Phase 1d sync backends.
 */
data class StorageDescriptor(
    val displayLabel: String,
    val isLocal: Boolean
)

data class RemovedReminderResult(
    val removedLine: String,
    val index: Int,
    val reminders: List<Reminder>
)

data class MutatedReminderResult(
    val reminders: List<Reminder>,
    val oldLine: String,
    val newLine: String
)

sealed interface CompletedKeepingAction {
    data class Removed(val removedLine: String, val index: Int) : CompletedKeepingAction
    data class Advanced(val oldLine: String, val newLine: String, val nextDue: Instant) : CompletedKeepingAction
}

data class CompletedKeepingResult(
    val action: CompletedKeepingAction,
    val completedLine: String,
    val reminders: List<Reminder>,
    val completed: List<CompletedEntry>
)

sealed interface UndoCompleteRestoreAction {
    data class Reinsert(val line: String, val index: Int) : UndoCompleteRestoreAction
    data class Replace(val id: String, val line: String) : UndoCompleteRestoreAction
}

data class RemindersAndCompleted(
    val reminders: List<Reminder>,
    val completed: List<CompletedEntry>
)

data class DeleteCompletedResult(
    val completed: List<CompletedEntry>,
    val removed: Boolean
)

/**
 * Storage contract for reminders and completed history.
 *
 * Designed so a folder/cloud backend (SAF, OneDrive, Google Drive in Phase 1d) can be
 * swapped in behind this interface without changing ViewModel or UI code.
 */
interface ReminderRepository {
    val storageDescriptor: StorageDescriptor

    suspend fun loadReminders(): List<Reminder>
    suspend fun loadCompleted(): List<CompletedEntry>

    suspend fun addReminder(line: String): List<Reminder>
    suspend fun updateReminder(id: String, line: String): List<Reminder>
    suspend fun mutateReminder(
        id: String,
        transform: (ReminderTSVLine) -> ReminderTSVLine?
    ): MutatedReminderResult?

    suspend fun deleteReminder(id: String): RemovedReminderResult?
    suspend fun reinsertReminder(line: String, index: Int): List<Reminder>

    suspend fun completeKeeping(id: String, now: Instant): CompletedKeepingResult?
    suspend fun undoCompleteKeeping(
        completedLine: String,
        restoreAction: UndoCompleteRestoreAction
    ): RemindersAndCompleted

    suspend fun restoreCompleted(exactLine: String): RemindersAndCompleted?
    suspend fun deleteCompleted(exactLine: String): DeleteCompletedResult
    suspend fun appendCompleted(exactLine: String): List<CompletedEntry>
    suspend fun clearCompleted(): List<CompletedEntry>

    suspend fun seedFrom(remindersFile: File?, completedFile: File?)
}
