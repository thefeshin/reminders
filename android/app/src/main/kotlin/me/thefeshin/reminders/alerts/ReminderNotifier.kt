package me.thefeshin.reminders.alerts

import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import me.thefeshin.reminders.R
import me.thefeshin.reminders.core.Reminder
import me.thefeshin.reminders.model.ReminderFormat
import java.time.ZoneId

object ReminderNotifier {

    private fun canPostNotifications(context: Context): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(
                    context,
                    android.Manifest.permission.POST_NOTIFICATIONS
                ) != PackageManager.PERMISSION_GRANTED
            ) {
                return false
            }
        }
        return true
    }

    fun postReminderNotification(
        context: Context,
        reminder: Reminder,
        profile: AlertProfile,
        zone: ZoneId = ZoneId.systemDefault()
    ) {
        if (!canPostNotifications(context)) return
        val channelId = NotificationChannelManager.ensureChannels(context, profile)
        val notificationId = AlertPlanner.requestCodeFor(reminder.id, reminder.dueRaw)
        val dueClock = reminder.dueDate?.let { ReminderFormat.clock(it, zone) } ?: reminder.dueRaw
        val firstLine = AlertPlanner.firstNoteLine(reminder.notes)

        val contentText = firstLine ?: "Due at $dueClock"

        val tapIntent = AlertIntents.openAppPendingIntent(
            context = context,
            focusReminderId = reminder.id,
            requestCode = notificationId
        )
        val markDoneIntent = AlertIntents.markDoneActionPendingIntent(
            context = context,
            reminderId = reminder.id,
            dueRaw = reminder.dueRaw,
            notificationId = notificationId
        )
        val snoozeIntent = AlertIntents.snoozeActionPendingIntent(
            context = context,
            reminderId = reminder.id,
            dueRaw = reminder.dueRaw,
            notificationId = notificationId
        )

        val builder = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(reminder.title)
            .setContentText(contentText)
            .setSubText(dueClock)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setPriority(
                if (profile.style == AlertStyle.SILENT) {
                    NotificationCompat.PRIORITY_DEFAULT
                } else {
                    NotificationCompat.PRIORITY_HIGH
                }
            )
            .setAutoCancel(true)
            .setContentIntent(tapIntent)
            .addAction(0, "Mark Done", markDoneIntent)
            .addAction(0, "Snooze 10 min", snoozeIntent)

        if (firstLine != null) {
            builder.setStyle(
                NotificationCompat.BigTextStyle()
                    .bigText(firstLine)
            )
        }

        val manager = context.getSystemService(NotificationManager::class.java)
        manager.notify(notificationId, builder.build())
    }

    fun postMissedNotification(
        context: Context,
        missed: List<Reminder>,
        profile: AlertProfile
    ) {
        val summary = AlertPlanner.buildMissedAlertSummary(missed) ?: return
        if (!canPostNotifications(context)) return
        val channelId = NotificationChannelManager.ensureChannels(context, profile)

        val tapIntent = AlertIntents.openAppPendingIntent(
            context = context,
            focusReminderId = summary.singleReminderId,
            requestCode = AlertPlanner.MISSED_ALERT_NOTIFICATION_ID
        )

        val builder = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(summary.title)
            .setContentText(summary.body)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setPriority(
                if (profile.style == AlertStyle.SILENT) {
                    NotificationCompat.PRIORITY_DEFAULT
                } else {
                    NotificationCompat.PRIORITY_HIGH
                }
            )
            .setAutoCancel(true)
            .setContentIntent(tapIntent)

        if (summary.lines.size > 1) {
            val inbox = NotificationCompat.InboxStyle().setBigContentTitle(summary.title)
            summary.lines.forEach { inbox.addLine(it) }
            if (summary.count > summary.lines.size) {
                inbox.setSummaryText("+${summary.count - summary.lines.size} more")
            }
            builder.setStyle(inbox)
        }

        val manager = context.getSystemService(NotificationManager::class.java)
        manager.notify(AlertPlanner.MISSED_ALERT_NOTIFICATION_ID, builder.build())
    }

    fun postTestNotification(
        context: Context,
        profile: AlertProfile
    ) {
        if (!canPostNotifications(context)) return
        val channelId = NotificationChannelManager.ensureChannels(context, profile)
        val tapIntent = AlertIntents.openAppPendingIntent(
            context = context,
            focusReminderId = null,
            requestCode = AlertPlanner.TEST_ALERT_NOTIFICATION_ID
        )

        val notification = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle("Test alert")
            .setContentText("Alerts are configured with your current settings.")
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setPriority(
                if (profile.style == AlertStyle.SILENT) {
                    NotificationCompat.PRIORITY_DEFAULT
                } else {
                    NotificationCompat.PRIORITY_HIGH
                }
            )
            .setAutoCancel(true)
            .setContentIntent(tapIntent)
            .build()

        val manager = context.getSystemService(NotificationManager::class.java)
        manager.notify(AlertPlanner.TEST_ALERT_NOTIFICATION_ID, notification)
    }

    fun buildAlarmForegroundNotification(
        context: Context,
        session: ActiveAlarmSession
    ): Notification {
        NotificationChannelManager.ensureChannels(context, AlertProfile.DEFAULT)
        val fullScreenIntent = AlertIntents.alarmActivityPendingIntent(context, session)
        val contentText = when {
            session.isTest -> "Ring-when-silent test alarm"
            !session.notesPreview.isNullOrBlank() -> "${session.dueTimeText} · ${session.notesPreview}"
            else -> "Due at ${session.dueTimeText}"
        }

        val builder = NotificationCompat.Builder(context, AlertChannelSpec.ALARM_FULLSCREEN_CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(session.title)
            .setContentText(contentText)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setOngoing(true)
            .setAutoCancel(false)
            .setContentIntent(fullScreenIntent)
            .setFullScreenIntent(fullScreenIntent, true)

        if (session.isTest) {
            builder.addAction(
                0,
                "Stop",
                AlertIntents.dismissAlarmActionPendingIntent(
                    context = context,
                    notificationId = AlertPlanner.ALARM_FOREGROUND_NOTIFICATION_ID
                )
            )
        } else {
            builder.addAction(
                0,
                "Mark Done",
                AlertIntents.markDoneActionPendingIntent(
                    context = context,
                    reminderId = session.reminderId,
                    dueRaw = session.dueRaw,
                    notificationId = AlertPlanner.ALARM_FOREGROUND_NOTIFICATION_ID
                )
            )
            builder.addAction(
                0,
                "Snooze 10 min",
                AlertIntents.snoozeActionPendingIntent(
                    context = context,
                    reminderId = session.reminderId,
                    dueRaw = session.dueRaw,
                    notificationId = AlertPlanner.ALARM_FOREGROUND_NOTIFICATION_ID
                )
            )
        }
        return builder.build()
    }

    fun cancelNotification(context: Context, notificationId: Int) {
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.cancel(notificationId)
    }
}
