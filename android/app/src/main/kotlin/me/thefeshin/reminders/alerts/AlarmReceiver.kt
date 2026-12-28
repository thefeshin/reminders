package me.thefeshin.reminders.alerts

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * Receives scheduled alarm broadcasts for reminders, snoozes, and test alerts.
 *
 * Uses [goAsync] so file I/O, DataStore settings lookup, and alarm reconciliation complete safely
 * off the main thread.
 */
class AlarmReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        val pendingResult = goAsync()
        val appContext = context.applicationContext

        CoroutineScope(SupervisorJob() + Dispatchers.IO).launch {
            try {
                when (action) {
                    AlertIntents.ACTION_FIRE_REMINDER -> {
                        val id = intent.getStringExtra(AlertIntents.EXTRA_REMINDER_ID)
                        val dueRaw = intent.getStringExtra(AlertIntents.EXTRA_DUE_RAW)
                        if (!id.isNullOrEmpty() && !dueRaw.isNullOrEmpty()) {
                            ReminderAlertActions.handleAlarmFire(
                                context = appContext,
                                reminderId = id,
                                dueRaw = dueRaw,
                                isSnooze = false
                            )
                        }
                    }

                    AlertIntents.ACTION_FIRE_SNOOZE -> {
                        val id = intent.getStringExtra(AlertIntents.EXTRA_REMINDER_ID)
                        val dueRaw = intent.getStringExtra(AlertIntents.EXTRA_DUE_RAW)
                        if (!id.isNullOrEmpty() && !dueRaw.isNullOrEmpty()) {
                            ReminderAlertActions.handleAlarmFire(
                                context = appContext,
                                reminderId = id,
                                dueRaw = dueRaw,
                                isSnooze = true
                            )
                        }
                    }

                    AlertIntents.ACTION_FIRE_TEST_ALERT -> {
                        ReminderAlertActions.handleTestAlarmFire(appContext)
                    }
                }
            } finally {
                pendingResult.finish()
            }
        }
    }
}
