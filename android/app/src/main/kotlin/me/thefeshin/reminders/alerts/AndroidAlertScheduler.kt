package me.thefeshin.reminders.alerts

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.os.Build
import kotlinx.coroutines.flow.first
import me.thefeshin.reminders.core.Reminder
import me.thefeshin.reminders.data.AlertScheduler
import me.thefeshin.reminders.data.SettingsRepository
import java.time.Duration
import java.time.Instant

/**
 * Android implementation of [AlertScheduler].
 *
 * Uses [AlarmManager.setExactAndAllowWhileIdle] for regular alerts (falling back to
 * [AlarmManager.setAndAllowWhileIdle] if exact alarms are unavailable), and
 * [AlarmManager.setAlarmClock] when "Ring even when Silent" is enabled.
 */
class AndroidAlertScheduler(
    context: Context,
    private val settingsRepository: SettingsRepository,
    private val stateStore: LocalAlertStateStore = LocalAlertStateStore(context)
) : AlertScheduler {

    private val appContext = context.applicationContext
    private val alarmManager = appContext.getSystemService(AlarmManager::class.java)

    override suspend fun reconcile(
        reminders: List<Reminder>,
        now: Instant,
        reportMissed: Boolean
    ) {
        val settings = settingsRepository.settings.first()
        val profile = settings.alertProfile

        NotificationChannelManager.ensureChannels(appContext, profile)

        // Drop notified entries for reminders that were deleted, completed, or rescheduled.
        val notifiedEntries = stateStore.pruneNotifiedForActiveReminders(reminders)

        // Cancel snoozes whose reminder disappeared, changed due time, or already elapsed.
        val existingSnoozes = stateStore.activeSnoozes()
        val staleSnoozes = AlertPlanner.staleSnoozes(existingSnoozes, reminders, now)
        if (staleSnoozes.isNotEmpty()) {
            for (snooze in staleSnoozes) {
                cancelSnoozeAlarm(snooze.requestCode)
            }
            val staleIds = staleSnoozes.mapTo(HashSet()) { it.reminderId }
            stateStore.replaceActiveSnoozes(existingSnoozes.filterNot { it.reminderId in staleIds })
        }

        // Plan future alarms and un-notified missed reminders.
        val plan = AlertPlanner.plan(
            reminders = reminders,
            now = now,
            profile = profile,
            notifiedEntries = notifiedEntries
        )

        // Cancel all previously tracked reminder alarms, then schedule the exact planned set.
        val previousCodes = stateStore.scheduledRequestCodes()
        val desiredCodes = plan.alarms.mapTo(HashSet(plan.alarms.size)) { it.requestCode }
        for (oldCode in previousCodes) {
            if (oldCode !in desiredCodes) {
                cancelReminderAlarm(oldCode)
            }
        }

        for (alarm in plan.alarms) {
            val pi = AlertIntents.reminderAlarmPendingIntent(
                context = appContext,
                requestCode = alarm.requestCode,
                reminderId = alarm.reminderId,
                dueRaw = alarm.dueRaw
            ) ?: continue
            scheduleAlarm(
                triggerAtMillis = alarm.triggerAt.toEpochMilli(),
                operation = pi,
                useAlarmClock = alarm.useAlarmClock,
                focusReminderId = alarm.reminderId,
                showRequestCode = alarm.requestCode
            )
        }
        stateStore.setScheduledRequestCodes(desiredCodes)

        if (reportMissed && plan.missed.isNotEmpty()) {
            stateStore.recordAllNotified(plan.missed)
            ReminderNotifier.postMissedNotification(
                context = appContext,
                missed = plan.missed,
                profile = profile
            )
        }
    }

    override suspend fun scheduleTestAlert(profile: AlertProfile) {
        NotificationChannelManager.ensureChannels(appContext, profile)
        val pi = AlertIntents.testAlarmPendingIntent(appContext) ?: return
        alarmManager.cancel(pi)

        val triggerAtMillis = Instant.now()
            .plusSeconds(AlertPlanner.TEST_ALERT_DELAY_SECONDS)
            .toEpochMilli()

        scheduleAlarm(
            triggerAtMillis = triggerAtMillis,
            operation = pi,
            useAlarmClock = profile.ringWhenSilent,
            focusReminderId = null,
            showRequestCode = AlertPlanner.TEST_ALERT_REQUEST_CODE
        )
    }

    fun scheduleSnooze(
        reminderId: String,
        dueRaw: String,
        profile: AlertProfile,
        now: Instant = Instant.now()
    ) {
        NotificationChannelManager.ensureChannels(appContext, profile)
        val triggerAt = now.plus(Duration.ofMinutes(AlertPlanner.SNOOZE_DURATION_MINUTES))
        val requestCode = AlertPlanner.snoozeRequestCodeFor(reminderId)
        val pi = AlertIntents.snoozeAlarmPendingIntent(
            context = appContext,
            requestCode = requestCode,
            reminderId = reminderId,
            dueRaw = dueRaw
        ) ?: return

        scheduleAlarm(
            triggerAtMillis = triggerAt.toEpochMilli(),
            operation = pi,
            useAlarmClock = profile.ringWhenSilent,
            focusReminderId = reminderId,
            showRequestCode = requestCode
        )
        stateStore.saveSnooze(
            ActiveSnooze(
                reminderId = reminderId,
                dueRaw = dueRaw,
                triggerAt = triggerAt,
                requestCode = requestCode
            )
        )
    }

    fun cancelSnoozeForReminder(reminderId: String) {
        val removed = stateStore.removeSnoozeForReminder(reminderId)
        val code = removed?.requestCode ?: AlertPlanner.snoozeRequestCodeFor(reminderId)
        cancelSnoozeAlarm(code)
    }

    override fun clearNotifiedForReminder(id: String) {
        stateStore.clearNotifiedForReminder(id)
        cancelSnoozeForReminder(id)
    }

    private fun cancelReminderAlarm(requestCode: Int) {
        val existing = AlertIntents.reminderAlarmLookupIntent(appContext, requestCode)
        if (existing != null) {
            alarmManager.cancel(existing)
            existing.cancel()
        }
    }

    private fun cancelSnoozeAlarm(requestCode: Int) {
        val existing = AlertIntents.snoozeAlarmLookupIntent(appContext, requestCode)
        if (existing != null) {
            alarmManager.cancel(existing)
            existing.cancel()
        }
    }

    private fun canScheduleExact(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            try {
                alarmManager.canScheduleExactAlarms()
            } catch (_: Throwable) {
                false
            }
        } else {
            true
        }
    }

    @android.annotation.SuppressLint("MissingPermission")
    private fun scheduleAlarm(
        triggerAtMillis: Long,
        operation: PendingIntent,
        useAlarmClock: Boolean,
        focusReminderId: String?,
        showRequestCode: Int
    ) {
        if (useAlarmClock && canScheduleExact()) {
            try {
                val showIntent = AlertIntents.openAppPendingIntent(
                    context = appContext,
                    focusReminderId = focusReminderId,
                    requestCode = showRequestCode
                )
                val info = AlarmManager.AlarmClockInfo(triggerAtMillis, showIntent)
                alarmManager.setAlarmClock(info, operation)
                return
            } catch (_: SecurityException) {
                // Fall through to exact/inexact scheduling.
            }
        }

        if (canScheduleExact()) {
            try {
                alarmManager.setExactAndAllowWhileIdle(
                    AlarmManager.RTC_WAKEUP,
                    triggerAtMillis,
                    operation
                )
                return
            } catch (_: SecurityException) {
                // Fall through to inexact scheduling.
            }
        }

        alarmManager.setAndAllowWhileIdle(
            AlarmManager.RTC_WAKEUP,
            triggerAtMillis,
            operation
        )
    }
}
