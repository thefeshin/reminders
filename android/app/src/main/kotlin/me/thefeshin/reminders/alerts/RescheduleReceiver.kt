package me.thefeshin.reminders.alerts

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * Re-plans and reschedules all alarms from scratch after reboot, time/time-zone changes,
 * app updates, or exact-alarm permission changes.
 *
 * Note on Direct Boot (`LOCKED_BOOT_COMPLETED`): `reminders.tsv`, `completed.tsv`, DataStore
 * settings, and the local notified ledger live in credential-encrypted app storage (`filesDir`),
 * which is unavailable before first unlock. Moving user reminder data into device-encrypted
 * storage would expose it before unlock, so we skip `LOCKED_BOOT_COMPLETED` and reschedule on
 * `BOOT_COMPLETED` (once unlocked), reporting any reminders missed while powered off in one
 * combined notification.
 */
class RescheduleReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        if (action !in HANDLED_ACTIONS) return

        val pendingResult = goAsync()
        val appContext = context.applicationContext
        val reportMissed = action == Intent.ACTION_BOOT_COMPLETED

        CoroutineScope(SupervisorJob() + Dispatchers.IO).launch {
            try {
                ReminderAlertActions.rescheduleAll(
                    context = appContext,
                    reportMissed = reportMissed
                )
            } finally {
                pendingResult.finish()
            }
        }
    }

    companion object {
        private const val ACTION_EXACT_ALARM_STATE_CHANGED =
            "android.app.action.SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED"

        private val HANDLED_ACTIONS = setOf(
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
            ACTION_EXACT_ALARM_STATE_CHANGED
        )
    }
}
