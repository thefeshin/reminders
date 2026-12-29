package me.thefeshin.reminders.alerts

import android.content.Context
import kotlinx.coroutines.flow.first
import me.thefeshin.reminders.AppGraph
import me.thefeshin.reminders.core.Reminder
import me.thefeshin.reminders.data.DataStoreSettingsRepository
import me.thefeshin.reminders.data.ReminderRepository
import me.thefeshin.reminders.data.SettingsRepository
import me.thefeshin.reminders.model.ReminderFormat
import java.time.Instant
import java.time.ZoneId

/**
 * Shared domain execution for background notification actions (Mark Done, Snooze) and
 * alarm firing/rescheduling, used by [AlarmReceiver], [NotificationActionReceiver],
 * [RescheduleReceiver], and [AlarmActivity].
 */
object ReminderAlertActions {

    suspend fun markDone(
        context: Context,
        reminderId: String,
        repository: ReminderRepository? = null,
        settingsRepository: SettingsRepository? = null,
        scheduler: AndroidAlertScheduler? = null,
        now: Instant = Instant.now(),
        zone: ZoneId = ZoneId.systemDefault()
    ): List<Reminder> {
        val graph = AppGraph.get(context.applicationContext)
        if (repository == null) {
            graph.ensureBackendInitialized()
        }
        val activeRepo = repository ?: graph.repository
        val activeSettingsRepo = settingsRepository ?: graph.settingsRepository
        val activeScheduler = scheduler ?: graph.alertScheduler

        val settings = activeSettingsRepo.settings.first()
        val updated = if (settings.keepCompleted) {
            activeRepo.completeKeeping(id = reminderId, now = now)?.reminders
                ?: activeRepo.loadCachedReminders()
        } else {
            val current = activeRepo.loadCachedReminders().firstOrNull { it.id == reminderId }
            if (current != null && current.repeatRule != null && current.dueDate != null) {
                activeRepo.advanceRepeating(id = reminderId, now = now, zone = zone)?.reminders
                    ?: activeRepo.loadCachedReminders()
            } else {
                activeRepo.deleteReminder(reminderId)?.reminders
                    ?: activeRepo.loadCachedReminders()
            }
        }
        activeScheduler.clearNotifiedForReminder(reminderId)
        activeScheduler.reconcile(reminders = updated, now = now, reportMissed = false)
        return updated
    }

    fun snooze(
        context: Context,
        reminderId: String,
        dueRaw: String,
        profile: AlertProfile,
        now: Instant = Instant.now()
    ) {
        val appContext = context.applicationContext
        val settingsRepository = DataStoreSettingsRepository(appContext)
        val scheduler = AndroidAlertScheduler(appContext, settingsRepository)
        scheduler.scheduleSnooze(
            reminderId = reminderId,
            dueRaw = dueRaw,
            profile = profile,
            now = now
        )
    }

    suspend fun handleAlarmFire(
        context: Context,
        reminderId: String,
        dueRaw: String,
        isSnooze: Boolean,
        now: Instant = Instant.now(),
        zone: ZoneId = ZoneId.systemDefault()
    ) {
        val appContext = context.applicationContext
        val graph = AppGraph.get(appContext)
        graph.ensureBackendInitialized()
        val settingsRepository = graph.settingsRepository
        val stateStore = LocalAlertStateStore(appContext)
        val scheduler = AndroidAlertScheduler(appContext, settingsRepository, stateStore)

        if (isSnooze) {
            stateStore.removeSnoozeForReminder(reminderId)
        }

        // Alerts always operate from the local cache so they fire reliably offline.
        val reminders = graph.repository.loadCachedReminders()
        val match = reminders.firstOrNull { it.id == reminderId && it.dueRaw == dueRaw } ?: return

        if (!isSnooze && stateStore.isNotified(match.id, match.dueRaw)) {
            return
        }

        val profile = settingsRepository.settings.first().alertProfile
        stateStore.recordNotified(match.id, match.dueRaw)

        if (profile.ringWhenSilent) {
            val dueClock = match.dueDate?.let { ReminderFormat.clock(it, zone) } ?: match.dueRaw
            val session = ActiveAlarmSession(
                reminderId = match.id,
                dueRaw = match.dueRaw,
                title = match.title,
                dueTimeText = dueClock,
                notesPreview = AlertPlanner.firstNoteLine(match.notes),
                isTest = false
            )
            AlarmRingingService.start(appContext, session, profile)
        } else {
            ReminderNotifier.postReminderNotification(
                context = appContext,
                reminder = match,
                profile = profile,
                zone = zone
            )
        }

        scheduler.reconcile(reminders = reminders, now = now, reportMissed = false)
    }

    suspend fun handleTestAlarmFire(
        context: Context,
        now: Instant = Instant.now(),
        zone: ZoneId = ZoneId.systemDefault()
    ) {
        val appContext = context.applicationContext
        val settingsRepository = DataStoreSettingsRepository(appContext)
        val profile = settingsRepository.settings.first().alertProfile
        if (profile.ringWhenSilent) {
            val session = ActiveAlarmSession(
                reminderId = "test-alert",
                dueRaw = "",
                title = "Test alert",
                dueTimeText = ReminderFormat.clock(now, zone),
                notesPreview = "Alerts are configured with your current settings.",
                isTest = true
            )
            AlarmRingingService.start(appContext, session, profile)
        } else {
            ReminderNotifier.postTestNotification(appContext, profile)
        }
    }

    suspend fun rescheduleAll(
        context: Context,
        reportMissed: Boolean,
        now: Instant = Instant.now()
    ) {
        val appContext = context.applicationContext
        val graph = AppGraph.get(appContext)
        graph.ensureBackendInitialized()
        val reminders = graph.repository.loadCachedReminders()
        graph.alertScheduler.reconcile(reminders = reminders, now = now, reportMissed = reportMissed)
    }
}
