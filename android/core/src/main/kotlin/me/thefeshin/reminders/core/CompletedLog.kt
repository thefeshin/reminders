package me.thefeshin.reminders.core

import java.time.Instant
import java.time.ZoneId

/**
 * A parsed entry from `completed.tsv` (`docs/FORMAT.md` §8).
 */
public data class CompletedEntry(
    val line: String,
    val tsv: ReminderTSVLine,
    val completedAt: Instant?
) {
    public val id: String get() = line
    public val title: String get() = tsv.title
    public val notes: String get() = tsv.notes
    public val subtasks: List<Subtask> get() = tsv.meta.subtasks
    public val dueRaw: String get() = tsv.due

    public fun dueDate(zone: ZoneId = ZoneId.systemDefault()): Instant? =
        ReminderTSVLine.parseDue(tsv.due, zone = zone)
}

/**
 * Result of [CompletedLog.removing] (`docs/FORMAT.md` §8.3).
 */
public data class CompletedRemoveResult(
    val text: String,
    val removed: Boolean
)

/**
 * Operations on the append-only `completed.tsv` log (`docs/FORMAT.md` §6.2 & §8).
 */
public object CompletedLog {
    public fun splitLines(text: String): List<String> = ReminderTSVLine.splitLines(text)

    /**
     * Builds a completed-log snapshot of a reminder line (`docs/FORMAT.md` §6.2 & §8.1):
     * preserves original `due`, `subtasks` (with exact `done` states), `unknownFields`, and
     * `extraColumns`; drops `repeatRule`; sets `completedAt`.
     */
    public fun entry(
        forLine: ReminderTSVLine,
        completedAt: Instant,
        zone: ZoneId = ZoneId.systemDefault()
    ): ReminderTSVLine {
        val meta = forLine.meta.copy(
            repeatRule = null,
            completedAt = ReminderTSVLine.formatDue(completedAt, zone = zone)
        )
        return ReminderTSVLine(
            id = forLine.id,
            due = forLine.due,
            title = forLine.title,
            notesField = forLine.notesField,
            meta = meta,
            extraColumns = forLine.extraColumns
        )
    }

    /**
     * Appends [entryLine] to the end of [to] (`docs/FORMAT.md` §8.2).
     */
    public fun appending(entryLine: String, to: String): String {
        val lines = splitLines(to).toMutableList()
        lines.add(entryLine)
        return FileCodec.joinLines(lines)
    }

    /**
     * Removes the first exact match of [exactLine] from [from] (`docs/FORMAT.md` §8.3).
     * When not found, returns [from] unchanged with `removed = false`.
     */
    public fun removing(exactLine: String, from: String): CompletedRemoveResult {
        val lines = splitLines(from).toMutableList()
        val index = lines.indexOf(exactLine)
        if (index < 0) {
            return CompletedRemoveResult(text = from, removed = false)
        }
        lines.removeAt(index)
        return CompletedRemoveResult(text = FileCodec.joinLines(lines), removed = true)
    }

    /**
     * Parses all valid completed entries sorted by `completedAt` descending, breaking ties
     * by later file index first and placing unparseable/missing timestamps last (`docs/FORMAT.md` §8.4).
     */
    public fun entries(
        inText: String,
        zone: ZoneId = ZoneId.systemDefault()
    ): List<CompletedEntry> {
        data class Indexed(val index: Int, val entry: CompletedEntry)

        val indexed = ArrayList<Indexed>()
        val lines = splitLines(inText)
        for (index in lines.indices) {
            val line = lines[index]
            val tsv = ReminderTSVLine.parse(line) ?: continue
            val completedAt = tsv.meta.normalizedCompletedAt?.let {
                ReminderTSVLine.parseDue(it, zone = zone)
            }
            indexed.add(Indexed(index, CompletedEntry(line = line, tsv = tsv, completedAt = completedAt)))
        }

        indexed.sortWith { lhs, rhs ->
            val l = lhs.entry.completedAt
            val r = rhs.entry.completedAt
            when {
                l != null && r != null -> {
                    val cmp = r.compareTo(l) // descending
                    if (cmp != 0) cmp else rhs.index.compareTo(lhs.index)
                }
                l != null -> -1
                r != null -> 1
                else -> rhs.index.compareTo(lhs.index)
            }
        }
        return indexed.map { it.entry }
    }

    /**
     * Builds an active `reminders.tsv` line from a completed [entry] (`docs/FORMAT.md` §8.5):
     * strips `completedAt`, keeps `id` unless colliding with [existingIDs] (in which case a fresh
     * slugged ID is generated), and preserves `due`, `title`, `notesField`, `subtasks`, `repeatRule`,
     * `unknownFields`, and `extraColumns`.
     */
    public fun restoredLine(
        from: ReminderTSVLine,
        existingIDs: Set<String>,
        randomSuffix: () -> String = ReminderLine::defaultRandomSuffix
    ): String {
        val restoredID = if (from.id.isNotEmpty() && from.id !in existingIDs) {
            from.id
        } else {
            ReminderLine.makeID(
                title = from.title,
                existingIDs = existingIDs,
                randomSuffix = randomSuffix
            )
        }
        val restoredMeta = from.meta.copy(completedAt = null)
        return ReminderTSVLine(
            id = restoredID,
            due = from.due,
            title = from.title,
            notesField = from.notesField,
            meta = restoredMeta,
            extraColumns = from.extraColumns
        ).text
    }

    /**
     * Merges two `completed.tsv` texts as the ordered union of non-empty lines, deduplicating
     * by exact line equality (`docs/FORMAT.md` §8.6).
     */
    public fun merging(folder: String, device: String): String {
        val seen = HashSet<String>()
        val result = ArrayList<String>()
        for (line in splitLines(folder)) {
            if (line.isNotEmpty() && seen.add(line)) {
                result.add(line)
            }
        }
        for (line in splitLines(device)) {
            if (line.isNotEmpty() && seen.add(line)) {
                result.add(line)
            }
        }
        return FileCodec.joinLines(result)
    }
}
