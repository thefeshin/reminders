package me.thefeshin.reminders.core

/**
 * Single-line TSV notes codec using `" ;; "` as the line separator.
 *
 * Implements `docs/FORMAT.md` §3 (`NotesCodec`).
 */
public object NotesCodec {
    public const val SEPARATOR: String = " ;; "

    /**
     * Encodes markdown notes into a single-line TSV field (`docs/FORMAT.md` §3.1):
     * - normalizes `\r\n` and `\r` to `\n`,
     * - replaces each tab with 4 ASCII spaces,
     * - strips trailing Unicode whitespace from each line while preserving leading/internal spaces,
     * - drops leading and trailing empty lines,
     * - collapses runs of 2+ consecutive empty lines to a single empty line,
     * - joins remaining lines with `" ;; "`.
     */
    public fun field(fromNotes: String): String {
        if (fromNotes.isEmpty()) return ""

        val normalized = fromNotes
            .replace("\r\n", "\n")
            .replace("\r", "\n")

        val rawLines = normalized.split('\n')
        val cleaned = ArrayList<String>(rawLines.size)
        for (rawLine in rawLines) {
            val detabbed = rawLine.replace("\t", "    ")
            cleaned.add(trimTrailingUnicodeWhitespace(detabbed))
        }

        var firstNonEmpty = 0
        while (firstNonEmpty < cleaned.size && cleaned[firstNonEmpty].isEmpty()) {
            firstNonEmpty++
        }
        if (firstNonEmpty >= cleaned.size) return ""

        var lastNonEmpty = cleaned.size - 1
        while (lastNonEmpty >= firstNonEmpty && cleaned[lastNonEmpty].isEmpty()) {
            lastNonEmpty--
        }

        val collapsed = ArrayList<String>(lastNonEmpty - firstNonEmpty + 1)
        var previousWasBlank = false
        for (i in firstNonEmpty..lastNonEmpty) {
            val line = cleaned[i]
            if (line.isEmpty()) {
                if (!previousWasBlank) {
                    collapsed.add("")
                    previousWasBlank = true
                }
            } else {
                collapsed.add(line)
                previousWasBlank = false
            }
        }

        return collapsed.joinToString(separator = SEPARATOR)
    }

    /**
     * Decodes a TSV notes field back into markdown notes, keeping empty chunks as blank lines
     * (`docs/FORMAT.md` §3.2).
     */
    public fun notes(fromField: String): String {
        if (fromField.isEmpty()) return ""
        return fromField.split(SEPARATOR).joinToString(separator = "\n")
    }
}
