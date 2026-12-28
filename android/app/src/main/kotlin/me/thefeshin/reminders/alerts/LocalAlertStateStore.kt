package me.thefeshin.reminders.alerts

import android.content.Context
import me.thefeshin.reminders.core.Reminder
import java.time.Instant

/**
 * Per-device local alert state stored in app-private [android.content.SharedPreferences].
 *
 * Strictly device-local per `docs/FORMAT.md` §10 — never reads or writes the Mac-only shared
 * `notified` file in the reminders folder.
 */
class LocalAlertStateStore(context: Context) {

    private val prefs = context.applicationContext.getSharedPreferences(
        PREFS_NAME,
        Context.MODE_PRIVATE
    )

    fun notifiedEntries(): Set<String> = synchronized(LOCK) {
        prefs.getStringSet(KEY_NOTIFIED, emptySet())?.toSet().orEmpty()
    }

    fun isNotified(id: String, dueRaw: String): Boolean =
        NotifiedLedger.matches(id, dueRaw, notifiedEntries())

    fun recordNotified(id: String, dueRaw: String) {
        synchronized(LOCK) {
            val updated = NotifiedLedger.withRecorded(notifiedEntries(), id, dueRaw)
            prefs.edit().putStringSet(KEY_NOTIFIED, updated).commit()
        }
    }

    fun recordAllNotified(reminders: Iterable<Reminder>) {
        synchronized(LOCK) {
            val updated = NotifiedLedger.withRecordedAll(notifiedEntries(), reminders)
            prefs.edit().putStringSet(KEY_NOTIFIED, updated).commit()
        }
    }

    fun clearNotifiedForReminder(id: String) {
        synchronized(LOCK) {
            val current = notifiedEntries()
            val updated = NotifiedLedger.withoutReminder(current, id)
            if (updated != current) {
                prefs.edit().putStringSet(KEY_NOTIFIED, updated).commit()
            }
        }
    }

    fun pruneNotifiedForActiveReminders(activeReminders: List<Reminder>): Set<String> =
        synchronized(LOCK) {
            val current = notifiedEntries()
            val pruned = NotifiedLedger.prunedForReminders(current, activeReminders)
            if (pruned != current) {
                prefs.edit().putStringSet(KEY_NOTIFIED, pruned).commit()
            }
            pruned
        }

    fun scheduledRequestCodes(): Set<Int> = synchronized(LOCK) {
        prefs.getStringSet(KEY_SCHEDULED_CODES, emptySet())
            ?.mapNotNull { it.toIntOrNull() }
            ?.toSet()
            .orEmpty()
    }

    fun setScheduledRequestCodes(codes: Set<Int>) {
        synchronized(LOCK) {
            prefs.edit()
                .putStringSet(KEY_SCHEDULED_CODES, codes.mapTo(mutableSetOf()) { it.toString() })
                .commit()
        }
    }

    fun activeSnoozes(): List<ActiveSnooze> = synchronized(LOCK) {
        prefs.getStringSet(KEY_ACTIVE_SNOOZES, emptySet())
            ?.mapNotNull(::decodeSnooze)
            .orEmpty()
    }

    fun saveSnooze(snooze: ActiveSnooze) {
        synchronized(LOCK) {
            val next = activeSnoozes()
                .filterNot { it.reminderId == snooze.reminderId } + snooze
            prefs.edit()
                .putStringSet(KEY_ACTIVE_SNOOZES, next.mapTo(mutableSetOf(), ::encodeSnooze))
                .commit()
        }
    }

    fun removeSnoozeForReminder(reminderId: String): ActiveSnooze? = synchronized(LOCK) {
        val current = activeSnoozes()
        val match = current.firstOrNull { it.reminderId == reminderId } ?: return@synchronized null
        val remaining = current.filterNot { it.reminderId == reminderId }
        prefs.edit()
            .putStringSet(KEY_ACTIVE_SNOOZES, remaining.mapTo(mutableSetOf(), ::encodeSnooze))
            .commit()
        match
    }

    fun replaceActiveSnoozes(snoozes: List<ActiveSnooze>) {
        synchronized(LOCK) {
            prefs.edit()
                .putStringSet(KEY_ACTIVE_SNOOZES, snoozes.mapTo(mutableSetOf(), ::encodeSnooze))
                .commit()
        }
    }

    private fun encodeSnooze(snooze: ActiveSnooze): String =
        "${snooze.requestCode}\t${snooze.triggerAt.toEpochMilli()}\t${snooze.reminderId}\t${snooze.dueRaw}"

    private fun decodeSnooze(raw: String): ActiveSnooze? {
        val parts = raw.split('\t')
        if (parts.size < 4) return null
        val code = parts[0].toIntOrNull() ?: return null
        val millis = parts[1].toLongOrNull() ?: return null
        val reminderId = parts[2]
        val dueRaw = parts[3]
        if (reminderId.isEmpty() || dueRaw.isEmpty()) return null
        return ActiveSnooze(
            reminderId = reminderId,
            dueRaw = dueRaw,
            triggerAt = Instant.ofEpochMilli(millis),
            requestCode = code
        )
    }

    companion object {
        private const val PREFS_NAME = "wr_device_alert_state"
        private const val KEY_NOTIFIED = "notified_entries"
        private const val KEY_SCHEDULED_CODES = "scheduled_request_codes"
        private const val KEY_ACTIVE_SNOOZES = "active_snoozes"
        private val LOCK = Any()
    }
}
