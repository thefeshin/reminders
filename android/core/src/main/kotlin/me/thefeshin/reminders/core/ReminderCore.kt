package me.thefeshin.reminders.core

import java.security.SecureRandom
import java.time.Instant
import java.time.ZoneId

/**
 * In-memory representation of a parsed active reminder from `reminders.tsv`.
 *
 * Implements `docs/FORMAT.md` §1.5, §2.2, and §2.6.
 */
public data class Reminder(
    val id: String,
    val dueRaw: String,
    val dueDate: Instant?,
    val title: String,
    val notes: String = "",
    val meta: ReminderMeta = ReminderMeta.EMPTY,
    val extraColumns: List<String> = emptyList()
) {
    public val repeatRule: RepeatRule?
        get() = meta.repeatRule

    public val subtasks: List<Subtask>
        get() = meta.subtasks

    public val hasDetails: Boolean
        get() = notes.isNotEmpty() || subtasks.isNotEmpty()

    public val codeCommands: List<String>
        get() = MDParser.codeCommands(MDParser.parse(notes))

    /**
     * Returns `true` iff [dueDate] is non-null and `<= now` (`docs/FORMAT.md` §2.6).
     * Always `false` for `"someday"`, empty due fields, and free-text due strings.
     */
    public fun isDue(at: Instant): Boolean = dueDate != null && !dueDate.isAfter(at)
}

/**
 * Parses `reminders.tsv` files into sorted [Reminder] lists and extracts first tab fields.
 *
 * Implements `docs/FORMAT.md` §1.4, §1.5, and §2.2.
 */
public object ReminderParser {
    private val displayOrderComparator: Comparator<Reminder> = Comparator { lhs, rhs ->
        val l = lhs.dueDate
        val r = rhs.dueDate
        if (l != null && r != null) {
            l.compareTo(r)
        } else {
            compareByCodePoints(lhs.dueRaw, rhs.dueRaw)
        }
    }

    /**
     * Parses all valid reminder lines from [text] and sorts them for display (`docs/FORMAT.md` §1.5):
     * - Both dated: `lhs.dueDate < rhs.dueDate`.
     * - Otherwise: `lhs.dueRaw < rhs.dueRaw` in Unicode scalar / UTF-8 code-unit order.
     */
    public fun parseReminders(
        from: String,
        zone: ZoneId = ZoneId.systemDefault()
    ): List<Reminder> {
        val result = ArrayList<Reminder>()
        for (line in splitLines(from)) {
            val tsv = ReminderTSVLine.parse(line) ?: continue
            result.add(
                Reminder(
                    id = tsv.id,
                    dueRaw = tsv.due,
                    dueDate = ReminderTSVLine.parseDue(tsv.due, zone = zone),
                    title = tsv.title,
                    notes = tsv.notes,
                    meta = tsv.meta,
                    extraColumns = tsv.extraColumns
                )
            )
        }
        return result.sortedWith(displayOrderComparator)
    }

    public fun splitLines(text: String): List<String> = ReminderTSVLine.splitLines(text)

    public fun firstField(of: String): String {
        val tabIndex = of.indexOf('\t')
        return if (tabIndex < 0) of else of.substring(0, tabIndex)
    }
}

/**
 * Field sanitization, ID generation, and active line construction (`docs/FORMAT.md` §2.4–§2.5).
 */
public object ReminderLine {
    public const val UNDATED_DUE: String = ReminderTSVLine.UNDATED_DUE
    private const val ID_ALPHABET: String = "abcdefghijklmnopqrstuvwxyz0123456789"
    private const val SUFFIX_LENGTH: Int = 6
    private const val MAX_SLUG_LENGTH: Int = 32
    private val secureRandom = SecureRandom()

    public fun defaultRandomSuffix(): String = buildString(SUFFIX_LENGTH) {
        repeat(SUFFIX_LENGTH) {
            append(ID_ALPHABET[secureRandom.nextInt(ID_ALPHABET.length)])
        }
    }

    /**
     * Splits [s] on Unicode whitespace and newline characters, drops empty components,
     * and joins remaining pieces with a single ASCII space (`docs/FORMAT.md` §2.4).
     */
    public fun sanitizeField(s: String): String {
        val result = StringBuilder(s.length)
        var i = 0
        val len = s.length
        var inToken = false
        var hasWrittenToken = false

        while (i < len) {
            val cp = s.codePointAt(i)
            val charCount = Character.charCount(cp)
            if (isUnicodeWhitespace(cp)) {
                inToken = false
            } else {
                if (!inToken && hasWrittenToken) {
                    result.append(' ')
                }
                result.appendCodePoint(cp)
                inToken = true
                hasWrittenToken = true
            }
            i += charCount
        }
        return result.toString()
    }

    /**
     * Generates a unique slugged ID from [title] (`docs/FORMAT.md` §2.5).
     */
    public fun makeID(
        title: String,
        existingIDs: Set<String>,
        randomSuffix: () -> String = ::defaultRandomSuffix
    ): String {
        val slugBuilder = StringBuilder()
        var lastWasHyphen = false
        var i = 0
        val len = title.length
        while (i < len) {
            val cp = title.codePointAt(i)
            val lowerCp = if (cp in 'A'.code..'Z'.code) cp + 32 else cp
            if ((lowerCp in 'a'.code..'z'.code) || (lowerCp in '0'.code..'9'.code)) {
                slugBuilder.append(lowerCp.toChar())
                lastWasHyphen = false
            } else if (!lastWasHyphen) {
                slugBuilder.append('-')
                lastWasHyphen = true
            }
            i += Character.charCount(cp)
        }

        var slug = slugBuilder.toString().trim('-')
        if (slug.length > MAX_SLUG_LENGTH) {
            slug = slug.substring(0, MAX_SLUG_LENGTH).trimEnd('-')
        }
        if (slug.isEmpty()) {
            slug = "reminder"
        }

        while (true) {
            val candidate = "$slug-${randomSuffix()}"
            if (candidate !in existingIDs) {
                return candidate
            }
        }
    }

    public fun dueField(forInstant: Instant?, zone: ZoneId = ZoneId.systemDefault()): String =
        if (forInstant != null) ReminderTSVLine.formatDue(forInstant, zone = zone) else UNDATED_DUE

    public fun detailsField(fromNotes: String): String = NotesCodec.field(fromNotes)

    /**
     * Constructs a canonical active `reminders.tsv` line, sanitizing fields, normalizing
     * empty due to `"someday"`, and stripping `completedAt` (`docs/FORMAT.md` §2.4).
     */
    public fun make(
        id: String,
        dueRaw: String,
        title: String,
        notes: String = "",
        meta: ReminderMeta = ReminderMeta.EMPTY,
        extraColumns: List<String> = emptyList()
    ): String {
        val cleanID = sanitizeField(id)
        val cleanDue = sanitizeField(dueRaw)
        val dueStr = cleanDue.ifEmpty { UNDATED_DUE }
        val cleanTitle = sanitizeField(title)
        val detailsStr = detailsField(notes)
        val activeMeta = meta.copy(completedAt = null)
        return ReminderTSVLine(
            id = cleanID,
            due = dueStr,
            title = cleanTitle,
            notesField = detailsStr,
            meta = activeMeta,
            extraColumns = extraColumns
        ).text
    }

    public fun make(
        id: String,
        due: Instant?,
        title: String,
        notes: String = "",
        meta: ReminderMeta = ReminderMeta.EMPTY,
        extraColumns: List<String> = emptyList(),
        zone: ZoneId = ZoneId.systemDefault()
    ): String = make(
        id = id,
        dueRaw = dueField(due, zone = zone),
        title = title,
        notes = notes,
        meta = meta,
        extraColumns = extraColumns
    )
}

/**
 * Result of [removeReminder] (`docs/FORMAT.md` §9.3).
 */
public data class RemoveResult(
    val text: String,
    val removedLine: String,
    val index: Int
)

/**
 * Result of [mutateReminderLine] (`docs/FORMAT.md` §9.3).
 */
public data class MutateResult(
    val text: String,
    val oldLine: String,
    val newLine: String
)

/**
 * Result of [mergeReminderTexts] (`docs/FORMAT.md` §9.1).
 */
public data class MergeResult(
    val text: String,
    val addedFromDevice: Int
)

private data class ReminderContentKey(
    val due: String,
    val title: String,
    val details: String,
    val meta: String,
    val extraColumns: List<String>
)

private data class CanonicalReminderKey(
    val id: String,
    val due: String,
    val title: String,
    val details: String,
    val meta: String,
    val extraColumns: List<String>
)

/**
 * Removes the first line whose first tab-field equals [id] (`docs/FORMAT.md` §9.3).
 * Returns `null` if [id] is not present.
 */
public fun removeReminder(id: String, from: String): RemoveResult? {
    val lines = ReminderParser.splitLines(from).toMutableList()
    val index = lines.indexOfFirst { ReminderParser.firstField(it) == id }
    if (index < 0) return null
    val removedLine = lines.removeAt(index)
    return RemoveResult(
        text = FileCodec.joinLines(lines),
        removedLine = removedLine,
        index = index
    )
}

/**
 * Reinserts [line] at [index] (clamped to `0..lines.size`) unless a line with the same
 * non-empty ID already exists in [into] (`docs/FORMAT.md` §9.3).
 */
public fun reinsert(line: String, at: Int, into: String): String {
    val lines = ReminderParser.splitLines(into).toMutableList()
    val id = ReminderParser.firstField(line)
    if (id.isNotEmpty() && lines.any { ReminderParser.firstField(it) == id }) {
        return into
    }
    val clampedIndex = at.coerceIn(0, lines.size)
    lines.add(clampedIndex, line)
    return FileCodec.joinLines(lines)
}

/**
 * Appends [line] to the end of [to] (`docs/FORMAT.md` §9.3).
 */
public fun appendReminder(line: String, to: String): String {
    val lines = ReminderParser.splitLines(to).toMutableList()
    lines.add(line)
    return FileCodec.joinLines(lines)
}

/**
 * Replaces the first line matching [id] in place (`docs/FORMAT.md` §9.3).
 * Returns `null` if [id] is not present.
 */
public fun replaceReminder(id: String, with: String, inText: String): String? {
    val lines = ReminderParser.splitLines(inText).toMutableList()
    val index = lines.indexOfFirst { ReminderParser.firstField(it) == id }
    if (index < 0) return null
    lines[index] = with
    return FileCodec.joinLines(lines)
}

/**
 * Parses the first line matching [id] as [ReminderTSVLine], applies [transform],
 * and replaces it in place with the re-encoded line (`docs/FORMAT.md` §9.3).
 */
public fun mutateReminderLine(
    id: String,
    inText: String,
    transform: (ReminderTSVLine) -> ReminderTSVLine?
): MutateResult? {
    val lines = ReminderParser.splitLines(inText).toMutableList()
    val index = lines.indexOfFirst { ReminderParser.firstField(it) == id }
    if (index < 0) return null
    val oldLine = lines[index]
    val parsed = ReminderTSVLine.parse(oldLine) ?: return null
    val updated = transform(parsed) ?: return null
    val newLine = updated.text
    lines[index] = newLine
    return MutateResult(
        text = FileCodec.joinLines(lines),
        oldLine = oldLine,
        newLine = newLine
    )
}

/**
 * Merges a folder copy (authoritative) and a device copy of `reminders.tsv` (`docs/FORMAT.md` §9.1).
 *
 * All folder lines are preserved verbatim. Valid device lines whose ID and canonical content
 * are not already present are appended verbatim.
 */
public fun mergeReminderTexts(folder: String, device: String): MergeResult {
    val resultLines = ReminderParser.splitLines(folder).toMutableList()
    val existingIDs = HashSet<String>()
    val existingContents = HashSet<ReminderContentKey>()

    for (line in resultLines) {
        val first = ReminderParser.firstField(line)
        if (first.isNotEmpty()) {
            existingIDs.add(first)
        }
        val tsv = ReminderTSVLine.parse(line)
        if (tsv != null) {
            existingContents.add(
                ReminderContentKey(
                    due = tsv.due,
                    title = tsv.title,
                    details = tsv.notesField,
                    meta = tsv.meta.encodedField,
                    extraColumns = tsv.extraColumns
                )
            )
        }
    }

    var addedFromDevice = 0
    for (line in ReminderParser.splitLines(device)) {
        val tsv = ReminderTSVLine.parse(line) ?: continue
        val contentKey = ReminderContentKey(
            due = tsv.due,
            title = tsv.title,
            details = tsv.notesField,
            meta = tsv.meta.encodedField,
            extraColumns = tsv.extraColumns
        )
        if (tsv.id in existingIDs || contentKey in existingContents) {
            continue
        }
        resultLines.add(line)
        existingIDs.add(tsv.id)
        existingContents.add(contentKey)
        addedFromDevice++
    }

    return MergeResult(
        text = FileCodec.joinLines(resultLines),
        addedFromDevice = addedFromDevice
    )
}

private fun canonicalReminderSet(inText: String): Set<CanonicalReminderKey> {
    val set = HashSet<CanonicalReminderKey>()
    for (line in ReminderParser.splitLines(inText)) {
        val tsv = ReminderTSVLine.parse(line) ?: continue
        set.add(
            CanonicalReminderKey(
                id = tsv.id,
                due = tsv.due,
                title = tsv.title,
                details = tsv.notesField,
                meta = tsv.meta.encodedField,
                extraColumns = tsv.extraColumns
            )
        )
    }
    return set
}

/**
 * Checks whether two `reminders.tsv` texts contain the exact same canonical set of reminders
 * (`docs/FORMAT.md` §9.2).
 */
public fun sameReminders(a: String, b: String): Boolean =
    canonicalReminderSet(a) == canonicalReminderSet(b)
