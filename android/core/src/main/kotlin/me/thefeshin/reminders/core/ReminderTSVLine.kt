package me.thefeshin.reminders.core

import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZonedDateTime
import java.util.Locale

/**
 * Result of advancing a repeating reminder upon completion (`docs/FORMAT.md` §6.1).
 */
public data class AdvancedCompletion(
    val line: ReminderTSVLine,
    val nextDue: Instant
)

/**
 * Parsed representation of a single TSV v2 line in `reminders.tsv` or `completed.tsv`.
 *
 * Implements `docs/FORMAT.md` §1.2–§1.3, §2 (Line Format v2), §6.1 (Mark Done),
 * §7 (Subtasks), and §12 (Forward Compatibility).
 */
public class ReminderTSVLine(
    public val id: String,
    due: String,
    public val title: String,
    public val notesField: String = "",
    public val meta: ReminderMeta = ReminderMeta.EMPTY,
    public val extraColumns: List<String> = emptyList()
) {
    /**
     * Due string; an empty input is normalized to [UNDATED_DUE] (`"someday"`) per `docs/FORMAT.md` §2.2.
     */
    public val due: String = due.ifEmpty { UNDATED_DUE }

    /**
     * Decoded multiline markdown notes (`docs/FORMAT.md` §2.2 & §3.2).
     */
    public val notes: String
        get() = NotesCodec.notes(fromField = notesField)

    /**
     * Encodes this line into its canonical TSV v2 string (`docs/FORMAT.md` §2.3).
     */
    public val text: String
        get() {
            val metaField = meta.encodedField
            if (extraColumns.isNotEmpty()) {
                val suffix = extraColumns.joinToString(separator = "\t")
                return "$id\t$due\t$title\t$notesField\t$metaField\t$suffix"
            }
            if (metaField.isEmpty()) {
                if (notesField.isEmpty()) {
                    return "$id\t$due\t$title"
                }
                return "$id\t$due\t$title\t$notesField"
            }
            return "$id\t$due\t$title\t$notesField\t$metaField"
        }

    public fun copy(
        id: String = this.id,
        due: String = this.due,
        title: String = this.title,
        notesField: String = this.notesField,
        meta: ReminderMeta = this.meta,
        extraColumns: List<String> = this.extraColumns
    ): ReminderTSVLine = ReminderTSVLine(
        id = id,
        due = due,
        title = title,
        notesField = notesField,
        meta = meta,
        extraColumns = extraColumns
    )

    /**
     * Advances a repeating reminder with a valid due date to its next occurrence after [now],
     * resetting all subtasks to `done = false` and clearing `completedAt` while preserving
     * `id`, `title`, `notesField`, `repeatRule`, `unknownFields`, and `extraColumns`
     * (`docs/FORMAT.md` §6.1).
     *
     * Returns `null` if the reminder is non-repeating or has an unparseable/`"someday"` due date.
     */
    public fun advancedForCompletion(
        now: Instant,
        zone: ZoneId = ZoneId.systemDefault()
    ): AdvancedCompletion? {
        val rule = meta.repeatRule ?: return null
        val currentDue = parseDue(due, zone = zone) ?: return null
        val nextDue = rule.nextDue(after = currentDue, now = now, zone = zone)
        val resetSubtasks = meta.subtasks.map { Subtask(id = it.id, title = it.title, done = false) }
        val nextMeta = meta.copy(
            repeatRule = rule,
            subtasks = resetSubtasks,
            completedAt = null
        )
        val updated = copy(
            due = formatDue(nextDue, zone = zone),
            meta = nextMeta
        )
        return AdvancedCompletion(line = updated, nextDue = nextDue)
    }

    /**
     * Flips `done` on the first subtask matching [subtaskID] (`docs/FORMAT.md` §7).
     * Returns `null` if [subtaskID] is not present.
     */
    public fun togglingSubtask(id: String): ReminderTSVLine? {
        val index = meta.subtasks.indexOfFirst { it.id == id }
        if (index < 0) return null
        val updatedSubtasks = meta.subtasks.toMutableList()
        val current = updatedSubtasks[index]
        updatedSubtasks[index] = current.copy(done = !current.done)
        return copy(meta = meta.copy(subtasks = updatedSubtasks))
    }

    /**
     * Sets `done` on the first subtask matching [id] (`docs/FORMAT.md` §7).
     * Returns `null` if [id] is not present.
     */
    public fun settingSubtask(id: String, done: Boolean): ReminderTSVLine? {
        val index = meta.subtasks.indexOfFirst { it.id == id }
        if (index < 0) return null
        val updatedSubtasks = meta.subtasks.toMutableList()
        updatedSubtasks[index] = updatedSubtasks[index].copy(done = done)
        return copy(meta = meta.copy(subtasks = updatedSubtasks))
    }

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is ReminderTSVLine) return false
        return id == other.id &&
            due == other.due &&
            title == other.title &&
            notesField == other.notesField &&
            meta == other.meta &&
            extraColumns == other.extraColumns
    }

    override fun hashCode(): Int {
        var result = id.hashCode()
        result = 31 * result + due.hashCode()
        result = 31 * result + title.hashCode()
        result = 31 * result + notesField.hashCode()
        result = 31 * result + meta.hashCode()
        result = 31 * result + extraColumns.hashCode()
        return result
    }

    override fun toString(): String =
        "ReminderTSVLine(id='$id', due='$due', title='$title', notesField='$notesField', meta=$meta, extraColumns=$extraColumns)"

    public companion object {
        public const val UNDATED_DUE: String = "someday"

        /**
         * Parses a single TSV line (without line terminator) per `docs/FORMAT.md` §2.2.
         * Returns `null` if fewer than 3 tab-separated fields, or if `id` or `title` is empty.
         */
        public fun parse(line: String): ReminderTSVLine? {
            val fields = line.split('\t')
            if (fields.size < 3 || fields[0].isEmpty() || fields[2].isEmpty()) {
                return null
            }
            val id = fields[0]
            val due = fields[1].ifEmpty { UNDATED_DUE }
            val title = fields[2]
            val notesField = if (fields.size >= 4) fields[3] else ""
            val meta = if (fields.size >= 5) ReminderMeta.decode(fields[4]) else ReminderMeta.EMPTY
            val extraColumns = if (fields.size >= 6) fields.subList(5, fields.size).toList() else emptyList()
            return ReminderTSVLine(
                id = id,
                due = due,
                title = title,
                notesField = notesField,
                meta = meta,
                extraColumns = extraColumns
            )
        }

        /**
         * Canonical line splitter (`docs/FORMAT.md` §1.2–§1.3).
         */
        public fun splitLines(text: String): List<String> = FileCodec.splitLines(text)

        private fun asciiDigit(ch: Char): Int {
            val d = ch.code - '0'.code
            return if (d in 0..9) d else -1
        }

        private fun daysInGregorianMonth(year: Int, month: Int): Int = when (month) {
            1, 3, 5, 7, 8, 10, 12 -> 31
            4, 6, 9, 11 -> 30
            2 -> if ((year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)) 29 else 28
            else -> 0
        }

        /**
         * Strictly parses `yyyy-MM-dd HH:mm` (16 ASCII bytes, zero-padded ASCII digits,
         * valid proleptic Gregorian date with year `0001..9999`, hour `00..23`, minute `00..59`)
         * in [zone] (`docs/FORMAT.md` §2.6).
         *
         * DST resolution:
         * - Spring-forward gap: shifts forward by the gap duration.
         * - Fall-back overlap: resolves to the earlier (pre-transition) instant.
         */
        public fun parseDue(raw: String, zone: ZoneId = ZoneId.systemDefault()): Instant? {
            if (raw.length != 16) return null
            if (raw[4] != '-' || raw[7] != '-' || raw[10] != ' ' || raw[13] != ':') return null

            val y0 = asciiDigit(raw[0]); val y1 = asciiDigit(raw[1])
            val y2 = asciiDigit(raw[2]); val y3 = asciiDigit(raw[3])
            val m0 = asciiDigit(raw[5]); val m1 = asciiDigit(raw[6])
            val d0 = asciiDigit(raw[8]); val d1 = asciiDigit(raw[9])
            val h0 = asciiDigit(raw[11]); val h1 = asciiDigit(raw[12])
            val min0 = asciiDigit(raw[14]); val min1 = asciiDigit(raw[15])
            if (y0 < 0 || y1 < 0 || y2 < 0 || y3 < 0 ||
                m0 < 0 || m1 < 0 || d0 < 0 || d1 < 0 ||
                h0 < 0 || h1 < 0 || min0 < 0 || min1 < 0
            ) {
                return null
            }

            val year = y0 * 1000 + y1 * 100 + y2 * 10 + y3
            val month = m0 * 10 + m1
            val day = d0 * 10 + d1
            val hour = h0 * 10 + h1
            val minute = min0 * 10 + min1

            if (year < 1 ||
                month !in 1..12 ||
                day !in 1..daysInGregorianMonth(year, month) ||
                hour !in 0..23 ||
                minute !in 0..59
            ) {
                return null
            }

            val local = LocalDateTime.of(year, month, day, hour, minute, 0)
            // ZonedDateTime.of(local, zone) moves gaps forward by the gap duration and
            // chooses the earlier offset for overlaps, matching FORMAT.md §2.6.
            return ZonedDateTime.of(local, zone).toInstant()
        }

        /**
         * Formats [instant] as `"yyyy-MM-dd HH:mm"` in [zone] on the proleptic Gregorian calendar
         * (`docs/FORMAT.md` §2.6).
         */
        public fun formatDue(instant: Instant, zone: ZoneId = ZoneId.systemDefault()): String {
            val zdt = instant.atZone(zone)
            return String.format(
                Locale.ROOT,
                "%04d-%02d-%02d %02d:%02d",
                zdt.year,
                zdt.monthValue,
                zdt.dayOfMonth,
                zdt.hour,
                zdt.minute
            )
        }
    }
}
