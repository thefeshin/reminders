package me.thefeshin.reminders.alerts

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import me.thefeshin.reminders.data.DataStoreSettingsRepository

/**
 * Handles notification action buttons: **Mark Done**, **Snooze 10 min**, and alarm dismiss.
 */
class NotificationActionReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        val pendingResult = goAsync()
        val appContext = context.applicationContext
        val notificationId = intent.getIntExtra(AlertIntents.EXTRA_NOTIFICATION_ID, -1)
        val reminderId = intent.getStringExtra(AlertIntents.EXTRA_REMINDER_ID)
        val dueRaw = intent.getStringExtra(AlertIntents.EXTRA_DUE_RAW)

        CoroutineScope(SupervisorJob() + Dispatchers.IO).launch {
            try {
                when (action) {
                    AlertIntents.ACTION_MARK_DONE -> {
                        if (!reminderId.isNullOrEmpty()) {
                            AlarmRingingService.stop(appContext)
                            if (notificationId >= 0) {
                                ReminderNotifier.cancelNotification(appContext, notificationId)
                            }
                            if (!dueRaw.isNullOrEmpty()) {
                                ReminderNotifier.cancelNotification(
                                    appContext,
                                    AlertPlanner.requestCodeFor(reminderId, dueRaw)
                                )
                            }
                            ReminderAlertActions.markDone(appContext, reminderId)
                        }
                    }

                    AlertIntents.ACTION_SNOOZE -> {
                        if (!reminderId.isNullOrEmpty() && !dueRaw.isNullOrEmpty()) {
                            AlarmRingingService.stop(appContext)
                            if (notificationId >= 0) {
                                ReminderNotifier.cancelNotification(appContext, notificationId)
                            }
                            val profile = DataStoreSettingsRepository(appContext).settings.first().alertProfile
                            ReminderAlertActions.snooze(
                                context = appContext,
                                reminderId = reminderId,
                                dueRaw = dueRaw,
                                profile = profile
                            )
                        }
                    }

                    AlertIntents.ACTION_DISMISS_ALARM -> {
                        AlarmRingingService.stop(appContext)
                        if (notificationId >= 0) {
                            ReminderNotifier.cancelNotification(appContext, notificationId)
                        }
                    }
                }
            } finally {
                pendingResult.finish()
            }
        }
    }
}
