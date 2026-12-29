package me.thefeshin.reminders.sync

import java.io.File
import java.io.IOException
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/**
 * Writes timestamped local backups to `filesDir/Backups/` and retains the last [maxBackups]
 * files per prefix (mirroring iPhone's `ReminderFileStore.backup`).
 */
class BackupManager(
    val backupsDirectory: File,
    private val maxBackups: Int = DEFAULT_MAX_BACKUPS,
    private val maxPreWriteBackups: Int = DEFAULT_MAX_PREWRITE_BACKUPS,
    private val nowProvider: () -> Instant = Instant::now,
    private val zoneProvider: () -> ZoneId = ZoneId::systemDefault
) {
    companion object {
        const val DEFAULT_DIR_NAME = "Backups"
        const val PREWRITE_DIR_NAME = "prewrite"
        const val DEFAULT_MAX_BACKUPS = 10
        const val DEFAULT_MAX_PREWRITE_BACKUPS = 5
        private val TIMESTAMP_FORMAT: DateTimeFormatter =
            DateTimeFormatter.ofPattern("yyyyMMdd-HHmmss", Locale.ROOT)
    }

    val preWriteDirectory: File get() = File(backupsDirectory, PREWRITE_DIR_NAME)

    /**
     * Saves the existing bytes of [fileName] into `filesDir/Backups/prewrite/` before an in-place
     * overwrite, retaining the last [maxPreWriteBackups] (default 5) snapshots per file name.
     */
    fun preWriteBackup(fileName: String, bytes: ByteArray): File? {
        if (bytes.isEmpty()) return null
        val dir = preWriteDirectory
        if (!dir.exists() && !dir.mkdirs()) {
            throw IOException("Could not create prewrite backups directory: $dir")
        }

        val timestamp = TIMESTAMP_FORMAT.format(nowProvider().atZone(zoneProvider()))
        val safeKey = fileName.replace('/', '_').replace('\\', '_').trim().ifEmpty { "file" }

        var target = File(dir, "$safeKey-$timestamp.bak")
        var collision = 1
        while (target.exists()) {
            target = File(dir, "$safeKey-$timestamp-$collision.bak")
            collision++
        }

        LocalAppBackend.atomicWriteBytes(target, bytes)

        val existing = dir.listFiles { file ->
            file.isFile && file.name.startsWith("$safeKey-") && file.extension == "bak"
        }?.toList().orEmpty()

        if (existing.size > maxPreWriteBackups) {
            val sorted = existing.sortedWith(
                compareByDescending<File> { it.lastModified() }
                    .thenByDescending { it.name }
            )
            for (old in sorted.drop(maxPreWriteBackups)) {
                old.delete()
            }
        }
        return target
    }

    fun backup(text: String, label: String, prefix: String = "reminders"): File? {
        if (text.isEmpty()) return null
        if (!backupsDirectory.exists() && !backupsDirectory.mkdirs()) {
            throw IOException("Could not create backups directory: $backupsDirectory")
        }

        val timestamp = TIMESTAMP_FORMAT.format(nowProvider().atZone(zoneProvider()))
        val safeLabel = label.replace('/', '-').trim().ifEmpty { "backup" }
        val safePrefix = prefix.replace('/', '-').trim().ifEmpty { "reminders" }

        var target = File(backupsDirectory, "$safePrefix-$safeLabel-$timestamp.tsv")
        var collision = 1
        while (target.exists()) {
            target = File(backupsDirectory, "$safePrefix-$safeLabel-$timestamp-$collision.tsv")
            collision++
        }

        LocalAppBackend.atomicWriteBytes(target, Utf8Strict.encode(text))

        val existing = backupsDirectory.listFiles { file ->
            file.isFile && file.name.startsWith("$safePrefix-") && file.extension == "tsv"
        }?.toList().orEmpty()

        if (existing.size > maxBackups) {
            val sorted = existing.sortedWith(
                compareByDescending<File> { it.lastModified() }
                    .thenByDescending { it.name }
            )
            for (old in sorted.drop(maxBackups)) {
                old.delete()
            }
        }
        return target
    }
}
