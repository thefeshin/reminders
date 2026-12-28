package me.thefeshin.reminders.data

import me.thefeshin.reminders.alerts.AlertProfile
import me.thefeshin.reminders.core.Reminder
import java.time.Instant

/**
 * Seam for local reminder alerts & alarms (Phase 1c).
 */
interface AlertScheduler {
    suspend fun reconcile(
        reminders: List<Reminder>,
        now: Instant,
        reportMissed: Boolean = false
    )

    suspend fun scheduleTestAlert(profile: AlertProfile) = Unit

    fun clearNotifiedForReminder(id: String) = Unit
}

object NoOpAlertScheduler : AlertScheduler {
    override suspend fun reconcile(
        reminders: List<Reminder>,
        now: Instant,
        reportMissed: Boolean
    ) = Unit
}
