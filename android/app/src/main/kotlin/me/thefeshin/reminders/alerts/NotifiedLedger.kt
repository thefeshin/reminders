package me.thefeshin.reminders.alerts

import me.thefeshin.reminders.core.Reminder

/**
 * Pure logic for Android's per-device local notified ledger (`id\tdue` entries).
 *
 * Per `docs/FORMAT.md` §10, Android keeps its own local notified state in app-private storage
 * and NEVER reads or writes the Mac-only shared `notified` file.
 */
object NotifiedLedger {

    fun key(id: String, dueRaw: String): String = "$id\t$dueRaw"

    fun belongsTo(id: String, entry: String): Boolean {
        val tabIndex = entry.indexOf('\t')
        return if (tabIndex >= 0) {
            entry.substring(0, tabIndex) == id
        } else {
            entry == id
        }
    }

    fun matches(id: String, dueRaw: String, entries: Set<String>): Boolean =
        key(id, dueRaw) in entries

    fun withRecorded(entries: Set<String>, id: String, dueRaw: String): Set<String> =
        entries + key(id, dueRaw)

    fun withRecordedAll(entries: Set<String>, reminders: Iterable<Reminder>): Set<String> {
        val next = entries.toMutableSet()
        for (reminder in reminders) {
            next.add(key(reminder.id, reminder.dueRaw))
        }
        return next
    }

    fun withoutReminder(entries: Set<String>, id: String): Set<String> =
        entries.filterNotTo(mutableSetOf()) { belongsTo(id, it) }

    /**
     * Keeps only entries that still correspond to an active reminder with the same `(id, dueRaw)`.
     * Removing a reminder, marking it done, advancing a repeat, or changing its due date
     * automatically drops stale entries.
     */
    fun prunedForReminders(entries: Set<String>, activeReminders: List<Reminder>): Set<String> {
        if (entries.isEmpty()) return emptySet()
        val activeKeys = activeReminders.mapTo(HashSet(activeReminders.size)) {
            key(it.id, it.dueRaw)
        }
        return entries.filterTo(mutableSetOf()) { it in activeKeys }
    }
}
