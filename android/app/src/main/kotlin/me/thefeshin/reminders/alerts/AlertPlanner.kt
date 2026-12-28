package me.thefeshin.reminders.alerts

import me.thefeshin.reminders.core.Reminder
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.time.Duration
import java.time.Instant

data class PlannedAlarm(
    val reminderId: String,
    val dueRaw: String,
    val triggerAt: Instant,
    val title: String,
    val notesFirstLine: String?,
    val requestCode: Int,
    val useAlarmClock: Boolean
)

data class AlertPlan(
    val alarms: List<PlannedAlarm>,
    val missed: List<Reminder>
)

data class MissedAlertSummary(
    val count: Int,
    val title: String,
    val body: String,
    val lines: List<String>,
    val singleReminderId: String?
)

data class ActiveSnooze(
    val reminderId: String,
    val dueRaw: String,
    val triggerAt: Instant,
    val requestCode: Int
)

/**
 * Pure, deterministic planner for Android reminder alarms and missed-alert batching.
 *
 * Given reminders (already parsed in the device's current [java.time.ZoneId]), `now`, the active
 * [AlertProfile], and the local notified ledger, computes:
 * - future alarms within [horizon] (default 60 days), with stable request codes derived from
 *   `id` + `dueRaw`, and
 * - overdue reminders that have not been notified yet (for a single combined missed-alert
 *   notification on app start / reboot).
 */
object AlertPlanner {

    val DEFAULT_HORIZON: Duration = Duration.ofDays(60)
    const val SNOOZE_DURATION_MINUTES: Long = 10L
    const val TEST_ALERT_DELAY_SECONDS: Long = 5L

    const val TEST_ALERT_REQUEST_CODE: Int = 101
    const val TEST_ALERT_NOTIFICATION_ID: Int = 101
    const val MISSED_ALERT_NOTIFICATION_ID: Int = 102
    const val ALARM_FOREGROUND_NOTIFICATION_ID: Int = 103

    private const val REQUEST_CODE_OFFSET = 1000
    private const val REQUEST_CODE_MOD = 0x7FFF_0000
    private const val MAX_NOTE_PREVIEW_LENGTH = 140

    fun plan(
        reminders: List<Reminder>,
        now: Instant,
        profile: AlertProfile,
        notifiedEntries: Set<String> = emptySet(),
        horizon: Duration = DEFAULT_HORIZON
    ): AlertPlan {
        val horizonEnd = now.plus(horizon)
        val alarms = mutableListOf<PlannedAlarm>()
        val missed = mutableListOf<Reminder>()

        for (reminder in reminders) {
            val dueDate = reminder.dueDate ?: continue
            if (NotifiedLedger.matches(reminder.id, reminder.dueRaw, notifiedEntries)) {
                continue
            }

            if (dueDate.isAfter(now)) {
                if (!dueDate.isAfter(horizonEnd)) {
                    alarms.add(
                        PlannedAlarm(
                            reminderId = reminder.id,
                            dueRaw = reminder.dueRaw,
                            triggerAt = dueDate,
                            title = reminder.title,
                            notesFirstLine = firstNoteLine(reminder.notes),
                            requestCode = requestCodeFor(reminder.id, reminder.dueRaw),
                            useAlarmClock = profile.ringWhenSilent
                        )
                    )
                }
            } else {
                missed.add(reminder)
            }
        }

        alarms.sortWith(compareBy<PlannedAlarm> { it.triggerAt }.thenBy { it.reminderId })
        missed.sortWith(compareBy<Reminder> { it.dueDate }.thenBy { it.id })

        return AlertPlan(alarms = alarms, missed = missed)
    }

    /**
     * Stable, positive request code derived from `id` + `dueRaw` via SHA-256,
     * keeping `0..999` reserved for fixed system notification/request IDs.
     */
    fun requestCodeFor(reminderId: String, dueRaw: String): Int =
        stableCode("me.thefeshin.reminders.alarm\u0000$reminderId\t$dueRaw")

    fun snoozeRequestCodeFor(reminderId: String): Int =
        stableCode("me.thefeshin.reminders.snooze\u0000$reminderId")

    fun actionRequestCodeFor(action: String, reminderId: String, dueRaw: String): Int =
        stableCode("me.thefeshin.reminders.action\u0000$action\u0000$reminderId\t$dueRaw")

    fun firstNoteLine(notes: String): String? {
        if (notes.isBlank()) return null
        val line = notes.lineSequence()
            .map { it.trim() }
            .firstOrNull { it.isNotEmpty() }
            ?: return null
        return if (line.length <= MAX_NOTE_PREVIEW_LENGTH) {
            line
        } else {
            line.take(MAX_NOTE_PREVIEW_LENGTH - 1).trimEnd() + "…"
        }
    }

    fun buildMissedAlertSummary(missed: List<Reminder>): MissedAlertSummary? {
        if (missed.isEmpty()) return null
        if (missed.size == 1) {
            val only = missed.first()
            return MissedAlertSummary(
                count = 1,
                title = "1 reminder came due",
                body = only.title,
                lines = listOf(only.title),
                singleReminderId = only.id
            )
        }
        val previewTitles = missed.take(3).map { it.title }
        val extra = missed.size - previewTitles.size
        val body = if (extra > 0) {
            "${previewTitles.joinToString(", ")} and $extra more"
        } else {
            previewTitles.joinToString(", ")
        }
        return MissedAlertSummary(
            count = missed.size,
            title = "${missed.size} reminders came due",
            body = body,
            lines = missed.take(5).map { it.title },
            singleReminderId = null
        )
    }

    /**
     * Returns active snoozes that are no longer valid because the reminder was removed,
     * its due date changed, or the snooze time has already elapsed.
     */
    fun staleSnoozes(
        activeSnoozes: List<ActiveSnooze>,
        reminders: List<Reminder>,
        now: Instant
    ): List<ActiveSnooze> {
        val activeKeys = reminders.mapTo(HashSet(reminders.size)) {
            NotifiedLedger.key(it.id, it.dueRaw)
        }
        return activeSnoozes.filter { snooze ->
            !snooze.triggerAt.isAfter(now) ||
                NotifiedLedger.key(snooze.reminderId, snooze.dueRaw) !in activeKeys
        }
    }

    private fun stableCode(input: String): Int {
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(input.toByteArray(StandardCharsets.UTF_8))
        val unsigned = ((digest[0].toLong() and 0xFFL) shl 24) or
            ((digest[1].toLong() and 0xFFL) shl 16) or
            ((digest[2].toLong() and 0xFFL) shl 8) or
            (digest[3].toLong() and 0xFFL)
        return REQUEST_CODE_OFFSET + (unsigned % REQUEST_CODE_MOD.toLong()).toInt()
    }
}
