package me.thefeshin.reminders.data

import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import me.thefeshin.reminders.core.CompletedEntry
import me.thefeshin.reminders.core.CompletedLog
import me.thefeshin.reminders.core.Reminder
import me.thefeshin.reminders.core.ReminderLine
import me.thefeshin.reminders.core.ReminderParser
import me.thefeshin.reminders.core.ReminderTSVLine
import me.thefeshin.reminders.core.appendReminder
import me.thefeshin.reminders.core.mutateReminderLine
import me.thefeshin.reminders.core.reinsert
import me.thefeshin.reminders.core.removeReminder
import me.thefeshin.reminders.core.replaceReminder
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/**
 * Local file-backed implementation of [ReminderRepository].
 *
 * Reads and writes `reminders.tsv` and `completed.tsv` atomically (sibling temp file + fsync +
 * atomic move) using read-modify-write on the freshly read file for every mutation.
 * All parsing, encoding, repeat math, and completed-log rules delegate to `:core`.
 */
class LocalReminderRepository(
    private val directory: File,
    private val backupsDirectory: File = File(directory, "backups"),
    private val zoneProvider: () -> ZoneId = ZoneId::systemDefault,
    private val nowProvider: () -> Instant = Instant::now,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO
) : ReminderRepository {

    companion object {
        const val REMINDERS_FILE_NAME = "reminders.tsv"
        const val COMPLETED_FILE_NAME = "completed.tsv"
        private const val MAX_BACKUPS = 10
        private val BACKUP_TIMESTAMP_FORMAT: DateTimeFormatter =
            DateTimeFormatter.ofPattern("yyyyMMdd-HHmmss", Locale.ROOT)
    }

    override val storageDescriptor: StorageDescriptor = StorageDescriptor(
        displayLabel = "Stored on this phone",
        isLocal = true
    )

    private val mutex = Mutex()

    /**
     * Test-only seam invoked between step 1 (writing `completed.tsv`) and step 2 (updating
     * `reminders.tsv`) inside [completeKeeping], allowing deterministic rollback tests.
     */
    internal var onBeforeCompleteKeepingActiveWrite: (() -> Unit)? = null

    private val remindersFile: File get() = File(directory, REMINDERS_FILE_NAME)
    private val completedFile: File get() = File(directory, COMPLETED_FILE_NAME)

    override suspend fun loadReminders(): List<Reminder> = withIoLock {
        val text = readUtf8StrictOrEmpty(remindersFile)
        ReminderParser.parseReminders(from = text, zone = zoneProvider())
    }

    override suspend fun loadCompleted(): List<CompletedEntry> = withIoLock {
        val text = readUtf8StrictOrEmpty(completedFile)
        if (text.isEmpty()) emptyList() else CompletedLog.entries(inText = text, zone = zoneProvider())
    }

    override suspend fun addReminder(line: String): List<Reminder> = withIoLock {
        val zone = zoneProvider()
        val currentText = readUtf8StrictOrEmpty(remindersFile)
        val existingLines = ReminderParser.splitLines(currentText)
        val existingIds = existingLines
            .map { ReminderParser.firstField(it) }
            .filter { it.isNotEmpty() }
            .toSet()

        var lineToAppend = line
        val fields = line.split('\t')
        val currentId = fields.firstOrNull()
        if (!currentId.isNullOrEmpty() && currentId in existingIds) {
            val title = if (fields.size >= 3) fields[2] else ""
            val newId = ReminderLine.makeID(title = title, existingIDs = existingIds)
            val updatedFields = fields.toMutableList()
            updatedFields[0] = newId
            lineToAppend = updatedFields.joinToString("\t")
        }

        val updatedText = appendReminder(line = lineToAppend, to = currentText)
        if (updatedText != currentText) {
            atomicWriteUtf8(remindersFile, updatedText)
        }
        ReminderParser.parseReminders(from = updatedText, zone = zone)
    }

    override suspend fun updateReminder(id: String, line: String): List<Reminder> = withIoLock {
        val zone = zoneProvider()
        val currentText = readUtf8StrictOrEmpty(remindersFile)
        val updatedText = replaceReminder(id = id, with = line, inText = currentText)
            ?: appendReminder(line = line, to = currentText)
        if (updatedText != currentText) {
            atomicWriteUtf8(remindersFile, updatedText)
        }
        ReminderParser.parseReminders(from = updatedText, zone = zone)
    }

    override suspend fun mutateReminder(
        id: String,
        transform: (ReminderTSVLine) -> ReminderTSVLine?
    ): MutatedReminderResult? = withIoLock {
        val zone = zoneProvider()
        val currentText = readUtf8StrictOrEmpty(remindersFile)
        val mutated = mutateReminderLine(id = id, inText = currentText, transform = transform)
            ?: return@withIoLock null
        if (mutated.text != currentText) {
            atomicWriteUtf8(remindersFile, mutated.text)
        }
        MutatedReminderResult(
            reminders = ReminderParser.parseReminders(from = mutated.text, zone = zone),
            oldLine = mutated.oldLine,
            newLine = mutated.newLine
        )
    }

    override suspend fun deleteReminder(id: String): RemovedReminderResult? = withIoLock {
        val zone = zoneProvider()
        val currentText = readUtf8StrictOrEmpty(remindersFile)
        val removal = removeReminder(id = id, from = currentText) ?: return@withIoLock null
        if (removal.text != currentText) {
            atomicWriteUtf8(remindersFile, removal.text)
        }
        RemovedReminderResult(
            removedLine = removal.removedLine,
            index = removal.index,
            reminders = ReminderParser.parseReminders(from = removal.text, zone = zone)
        )
    }

    override suspend fun reinsertReminder(line: String, index: Int): List<Reminder> = withIoLock {
        val zone = zoneProvider()
        val currentText = readUtf8StrictOrEmpty(remindersFile)
        val updatedText = reinsert(line = line, at = index, into = currentText)
        if (updatedText != currentText) {
            atomicWriteUtf8(remindersFile, updatedText)
        }
        ReminderParser.parseReminders(from = updatedText, zone = zone)
    }

    override suspend fun completeKeeping(id: String, now: Instant): CompletedKeepingResult? = withIoLock {
        val zone = zoneProvider()
        val initialActiveText = readUtf8StrictOrEmpty(remindersFile)
        val targetLine = ReminderParser.splitLines(initialActiveText)
            .firstOrNull { ReminderParser.firstField(it) == id }
            ?: return@withIoLock null
        val targetTSV = ReminderTSVLine.parse(targetLine) ?: return@withIoLock null

        val entryLine = CompletedLog.entry(forLine = targetTSV, completedAt = now, zone = zone).text

        // Step 1: Append snapshot to completed.tsv FIRST (`docs/FORMAT.md` §6.2).
        val currentCompleted = readUtf8StrictOrEmpty(completedFile)
        val updatedCompletedText = CompletedLog.appending(entryLine = entryLine, to = currentCompleted)
        atomicWriteUtf8(completedFile, updatedCompletedText)
        val updatedCompleted = CompletedLog.entries(inText = updatedCompletedText, zone = zone)

        // Step 2: Advance (repeating) or remove (non-repeating) in reminders.tsv SECOND.
        // If step 2 fails or the reminder disappeared concurrently, roll back completed.tsv.
        try {
            onBeforeCompleteKeepingActiveWrite?.invoke()

            val freshActiveText = readUtf8StrictOrEmpty(remindersFile)
            val freshMatch = ReminderParser.splitLines(freshActiveText)
                .firstOrNull { ReminderParser.firstField(it) == id }
            val freshTSV = freshMatch?.let { ReminderTSVLine.parse(it) }
            if (freshTSV == null) {
                bestEffortRemoveCompleted(entryLine)
                return@withIoLock null
            }

            val advanced = freshTSV.advancedForCompletion(now = now, zone = zone)
            if (advanced != null) {
                val mutated = mutateReminderLine(id = id, inText = freshActiveText) { advanced.line }
                if (mutated == null) {
                    bestEffortRemoveCompleted(entryLine)
                    return@withIoLock null
                }
                if (mutated.text != freshActiveText) {
                    atomicWriteUtf8(remindersFile, mutated.text)
                }
                return@withIoLock CompletedKeepingResult(
                    action = CompletedKeepingAction.Advanced(
                        oldLine = mutated.oldLine,
                        newLine = mutated.newLine,
                        nextDue = advanced.nextDue
                    ),
                    completedLine = entryLine,
                    reminders = ReminderParser.parseReminders(from = mutated.text, zone = zone),
                    completed = updatedCompleted
                )
            }

            val removal = removeReminder(id = id, from = freshActiveText)
            if (removal == null) {
                bestEffortRemoveCompleted(entryLine)
                return@withIoLock null
            }
            if (removal.text != freshActiveText) {
                atomicWriteUtf8(remindersFile, removal.text)
            }
            CompletedKeepingResult(
                action = CompletedKeepingAction.Removed(
                    removedLine = removal.removedLine,
                    index = removal.index
                ),
                completedLine = entryLine,
                reminders = ReminderParser.parseReminders(from = removal.text, zone = zone),
                completed = updatedCompleted
            )
        } catch (t: Throwable) {
            bestEffortRemoveCompleted(entryLine)
            throw t
        }
    }

    override suspend fun undoCompleteKeeping(
        completedLine: String,
        restoreAction: UndoCompleteRestoreAction
    ): RemindersAndCompleted = withIoLock {
        val zone = zoneProvider()
        // Restore reminders.tsv first so the active reminder is never lost.
        val currentActive = readUtf8StrictOrEmpty(remindersFile)
        val restoredActiveText = when (restoreAction) {
            is UndoCompleteRestoreAction.Reinsert ->
                reinsert(line = restoreAction.line, at = restoreAction.index, into = currentActive)
            is UndoCompleteRestoreAction.Replace ->
                replaceReminder(id = restoreAction.id, with = restoreAction.line, inText = currentActive)
                    ?: appendReminder(line = restoreAction.line, to = currentActive)
        }
        if (restoredActiveText != currentActive) {
            atomicWriteUtf8(remindersFile, restoredActiveText)
        }
        val reminders = ReminderParser.parseReminders(from = restoredActiveText, zone = zone)

        val currentCompleted = readUtf8StrictOrEmpty(completedFile)
        val removed = CompletedLog.removing(exactLine = completedLine, from = currentCompleted)
        if (removed.text != currentCompleted) {
            atomicWriteUtf8(completedFile, removed.text)
        }
        val completed = CompletedLog.entries(inText = removed.text, zone = zone)

        RemindersAndCompleted(reminders = reminders, completed = completed)
    }

    override suspend fun restoreCompleted(exactLine: String): RemindersAndCompleted? = withIoLock {
        val zone = zoneProvider()
        val entryTSV = ReminderTSVLine.parse(exactLine) ?: return@withIoLock null

        // Step 1: Append restored line to reminders.tsv.
        val currentActive = readUtf8StrictOrEmpty(remindersFile)
        val existingIds = ReminderParser.splitLines(currentActive)
            .map { ReminderParser.firstField(it) }
            .filter { it.isNotEmpty() }
            .toSet()
        val restoredLine = CompletedLog.restoredLine(from = entryTSV, existingIDs = existingIds)
        val updatedActiveText = appendReminder(line = restoredLine, to = currentActive)
        atomicWriteUtf8(remindersFile, updatedActiveText)
        val reminders = ReminderParser.parseReminders(from = updatedActiveText, zone = zone)

        // Step 2: Remove entry from completed.tsv.
        val currentCompleted = readUtf8StrictOrEmpty(completedFile)
        val removed = CompletedLog.removing(exactLine = exactLine, from = currentCompleted)
        if (removed.text != currentCompleted) {
            atomicWriteUtf8(completedFile, removed.text)
        }
        val completed = CompletedLog.entries(inText = removed.text, zone = zone)

        RemindersAndCompleted(reminders = reminders, completed = completed)
    }

    override suspend fun deleteCompleted(exactLine: String): DeleteCompletedResult = withIoLock {
        val zone = zoneProvider()
        val currentCompleted = readUtf8StrictOrEmpty(completedFile)
        val result = CompletedLog.removing(exactLine = exactLine, from = currentCompleted)
        if (result.text != currentCompleted) {
            atomicWriteUtf8(completedFile, result.text)
        }
        DeleteCompletedResult(
            completed = CompletedLog.entries(inText = result.text, zone = zone),
            removed = result.removed
        )
    }

    override suspend fun appendCompleted(exactLine: String): List<CompletedEntry> = withIoLock {
        val zone = zoneProvider()
        val currentCompleted = readUtf8StrictOrEmpty(completedFile)
        val updatedText = CompletedLog.appending(entryLine = exactLine, to = currentCompleted)
        atomicWriteUtf8(completedFile, updatedText)
        CompletedLog.entries(inText = updatedText, zone = zone)
    }

    override suspend fun clearCompleted(): List<CompletedEntry> = withIoLock {
        val currentCompleted = readUtf8StrictOrEmpty(completedFile)
        if (currentCompleted.isEmpty()) {
            return@withIoLock emptyList()
        }
        writeBackup(text = currentCompleted, label = "clear", prefix = "completed")
        atomicWriteUtf8(completedFile, "")
        emptyList()
    }

    override suspend fun seedFrom(remindersFile: File?, completedFile: File?) = withIoLock {
        if (remindersFile != null && remindersFile.exists() && remindersFile.isFile) {
            val content = readUtf8StrictOrEmpty(remindersFile)
            atomicWriteUtf8(this.remindersFile, content)
        }
        if (completedFile != null && completedFile.exists() && completedFile.isFile) {
            val content = readUtf8StrictOrEmpty(completedFile)
            atomicWriteUtf8(this.completedFile, content)
        }
    }

    private fun bestEffortRemoveCompleted(exactLine: String) {
        try {
            val current = readUtf8StrictOrEmpty(completedFile)
            val removed = CompletedLog.removing(exactLine = exactLine, from = current)
            if (removed.removed && removed.text != current) {
                atomicWriteUtf8(completedFile, removed.text)
            }
        } catch (_: Throwable) {
            // Best-effort rollback only.
        }
    }

    internal fun writeBackup(text: String, label: String, prefix: String = "reminders"): File? {
        if (text.isEmpty()) return null
        if (!backupsDirectory.exists() && !backupsDirectory.mkdirs()) {
            throw IOException("Could not create backups directory: $backupsDirectory")
        }

        val timestamp = BACKUP_TIMESTAMP_FORMAT.format(nowProvider().atZone(zoneProvider()))
        val safeLabel = label.replace('/', '-').trim().ifEmpty { "backup" }
        val safePrefix = prefix.replace('/', '-').trim().ifEmpty { "reminders" }

        var target = File(backupsDirectory, "$safePrefix-$safeLabel-$timestamp.tsv")
        var collision = 1
        while (target.exists()) {
            target = File(backupsDirectory, "$safePrefix-$safeLabel-$timestamp-$collision.tsv")
            collision++
        }

        atomicWriteUtf8(target, text)

        val existing = backupsDirectory.listFiles { file ->
            file.isFile && file.name.startsWith("$safePrefix-") && file.extension == "tsv"
        }?.toList().orEmpty()

        if (existing.size > MAX_BACKUPS) {
            val sorted = existing.sortedWith(
                compareByDescending<File> { it.lastModified() }
                    .thenByDescending { it.name }
            )
            for (old in sorted.drop(MAX_BACKUPS)) {
                old.delete()
            }
        }
        return target
    }

    private suspend fun <T> withIoLock(block: () -> T): T = withContext(ioDispatcher) {
        mutex.withLock {
            block()
        }
    }

    /**
     * Reads UTF-8 strictly (`docs/FORMAT.md` §1.2): invalid UTF-8 throws [IOException] so
     * callers abort writes and never overwrite corrupted bytes. Missing files return `""`.
     */
    private fun readUtf8StrictOrEmpty(file: File): String {
        if (!file.exists()) return ""
        val bytes = file.readBytes()
        val decoder = StandardCharsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
        return try {
            decoder.decode(ByteBuffer.wrap(bytes)).toString()
        } catch (e: CharacterCodingException) {
            throw IOException("Invalid UTF-8 in ${file.name}", e)
        }
    }

    private fun atomicWriteUtf8(target: File, content: String) {
        val parent = target.parentFile
        if (parent != null && !parent.exists() && !parent.mkdirs()) {
            throw IOException("Could not create directory: $parent")
        }
        val tempFile = File.createTempFile(".${target.name}.", ".tmp", parent)
        try {
            FileOutputStream(tempFile).use { fos ->
                fos.write(content.toByteArray(StandardCharsets.UTF_8))
                fos.flush()
                try {
                    fos.fd.sync()
                } catch (_: Throwable) {
                    // Ignore fsync failure on filesystems that don't support it.
                }
            }
            try {
                Files.move(
                    tempFile.toPath(),
                    target.toPath(),
                    StandardCopyOption.ATOMIC_MOVE,
                    StandardCopyOption.REPLACE_EXISTING
                )
            } catch (_: UnsupportedOperationException) {
                Files.move(
                    tempFile.toPath(),
                    target.toPath(),
                    StandardCopyOption.REPLACE_EXISTING
                )
            }
        } catch (t: Throwable) {
            tempFile.delete()
            throw t
        }
    }
}
