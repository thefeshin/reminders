package me.thefeshin.reminders.data

import me.thefeshin.reminders.core.Reminder
import java.time.Instant

/**
 * Seam for local reminder alerts & alarms (Phase 1c).
 */
interface AlertScheduler {
    suspend fun reconcile(reminders: List<Reminder>, now: Instant)
}

object NoOpAlertScheduler : AlertScheduler {
    override suspend fun reconcile(reminders: List<Reminder>, now: Instant) = Unit
}
