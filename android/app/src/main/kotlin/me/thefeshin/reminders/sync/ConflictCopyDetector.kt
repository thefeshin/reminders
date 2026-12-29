package me.thefeshin.reminders.sync

enum class ConflictTarget {
    REMINDERS,
    COMPLETED
}

data class ConflictCopy(
    val fileName: String,
    val target: ConflictTarget
)

/**
 * Detects sync-client conflict copies such as:
 * - `reminders (1).tsv`, `reminders (conflicted copy 2026-12-28).tsv`
 * - `reminders-DESKTOP-X.tsv`, `reminders-Pixel.tsv`
 * - `reminders.conflict.tsv`, `reminders.conflict-2026.tsv`, `reminders.sync-conflict-20261228-120000-ABC.tsv`
 * (and analogous `completed` conflict copies).
 */
object ConflictCopyDetector {
    const val CONFLICTS_SUBFOLDER = "Conflicts"

    private val REMINDERS_PATTERNS = listOf(
        Regex("""^reminders\s*\(.+\)\.tsv$""", RegexOption.IGNORE_CASE),
        Regex("""^reminders-.+\.tsv$""", RegexOption.IGNORE_CASE),
        Regex("""^reminders[._](?:sync-)?conflict.*\.tsv$""", RegexOption.IGNORE_CASE)
    )

    private val COMPLETED_PATTERNS = listOf(
        Regex("""^completed\s*\(.+\)\.tsv$""", RegexOption.IGNORE_CASE),
        Regex("""^completed-.+\.tsv$""", RegexOption.IGNORE_CASE),
        Regex("""^completed[._](?:sync-)?conflict.*\.tsv$""", RegexOption.IGNORE_CASE)
    )

    fun classify(fileName: String): ConflictCopy? {
        if (fileName.equals("reminders.tsv", ignoreCase = true) ||
            fileName.equals("completed.tsv", ignoreCase = true)
        ) {
            return null
        }
        if (REMINDERS_PATTERNS.any { it.matches(fileName) }) {
            return ConflictCopy(fileName = fileName, target = ConflictTarget.REMINDERS)
        }
        if (COMPLETED_PATTERNS.any { it.matches(fileName) }) {
            return ConflictCopy(fileName = fileName, target = ConflictTarget.COMPLETED)
        }
        return null
    }

    fun detect(fileNames: Collection<String>): List<ConflictCopy> =
        fileNames.mapNotNull(::classify)
            .sortedWith(compareBy<ConflictCopy> { it.target.ordinal }.thenBy { it.fileName })

    /**
     * Generates a filename that does not collide with [existingNames] (case-insensitive),
     * inserting `-1`, `-2`, ... before `.tsv` when necessary.
     */
    fun nonCollidingName(desiredName: String, existingNames: Set<String>): String {
        val lowerExisting = existingNames.mapTo(mutableSetOf()) { it.lowercase() }
        if (desiredName.lowercase() !in lowerExisting) return desiredName

        val dotIdx = desiredName.lastIndexOf('.')
        val base = if (dotIdx > 0) desiredName.substring(0, dotIdx) else desiredName
        val ext = if (dotIdx > 0) desiredName.substring(dotIdx) else ""
        var index = 1
        while (true) {
            val candidate = "$base-$index$ext"
            if (candidate.lowercase() !in lowerExisting) {
                return candidate
            }
            index++
        }
    }
}
