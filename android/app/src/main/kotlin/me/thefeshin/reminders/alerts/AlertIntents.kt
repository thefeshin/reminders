package me.thefeshin.reminders.alerts

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import me.thefeshin.reminders.MainActivity

object AlertIntents {
    const val ACTION_FIRE_REMINDER = "me.thefeshin.reminders.action.FIRE_REMINDER"
    const val ACTION_FIRE_SNOOZE = "me.thefeshin.reminders.action.FIRE_SNOOZE"
    const val ACTION_FIRE_TEST_ALERT = "me.thefeshin.reminders.action.FIRE_TEST_ALERT"

    const val ACTION_MARK_DONE = "me.thefeshin.reminders.action.MARK_DONE"
    const val ACTION_SNOOZE = "me.thefeshin.reminders.action.SNOOZE"
    const val ACTION_DISMISS_ALARM = "me.thefeshin.reminders.action.DISMISS_ALARM"

    const val EXTRA_REMINDER_ID = "extra_reminder_id"
    const val EXTRA_DUE_RAW = "extra_due_raw"
    const val EXTRA_TITLE = "extra_title"
    const val EXTRA_DUE_TIME_TEXT = "extra_due_time_text"
    const val EXTRA_NOTES_PREVIEW = "extra_notes_preview"
    const val EXTRA_NOTIFICATION_ID = "extra_notification_id"
    const val EXTRA_IS_TEST = "extra_is_test"
    const val EXTRA_FOCUS_REMINDER_ID = "extra_focus_reminder_id"

    fun reminderAlarmPendingIntent(
        context: Context,
        requestCode: Int,
        reminderId: String,
        dueRaw: String,
        flags: Int = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    ): PendingIntent? {
        val intent = Intent(context, AlarmReceiver::class.java).apply {
            action = ACTION_FIRE_REMINDER
            putExtra(EXTRA_REMINDER_ID, reminderId)
            putExtra(EXTRA_DUE_RAW, dueRaw)
        }
        return PendingIntent.getBroadcast(context, requestCode, intent, flags)
    }

    fun reminderAlarmLookupIntent(context: Context, requestCode: Int): PendingIntent? {
        val intent = Intent(context, AlarmReceiver::class.java).apply {
            action = ACTION_FIRE_REMINDER
        }
        return PendingIntent.getBroadcast(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
        )
    }

    fun snoozeAlarmPendingIntent(
        context: Context,
        requestCode: Int,
        reminderId: String,
        dueRaw: String,
        flags: Int = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    ): PendingIntent? {
        val intent = Intent(context, AlarmReceiver::class.java).apply {
            action = ACTION_FIRE_SNOOZE
            putExtra(EXTRA_REMINDER_ID, reminderId)
            putExtra(EXTRA_DUE_RAW, dueRaw)
        }
        return PendingIntent.getBroadcast(context, requestCode, intent, flags)
    }

    fun snoozeAlarmLookupIntent(context: Context, requestCode: Int): PendingIntent? {
        val intent = Intent(context, AlarmReceiver::class.java).apply {
            action = ACTION_FIRE_SNOOZE
        }
        return PendingIntent.getBroadcast(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
        )
    }

    fun testAlarmPendingIntent(
        context: Context,
        flags: Int = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    ): PendingIntent? {
        val intent = Intent(context, AlarmReceiver::class.java).apply {
            action = ACTION_FIRE_TEST_ALERT
        }
        return PendingIntent.getBroadcast(
            context,
            AlertPlanner.TEST_ALERT_REQUEST_CODE,
            intent,
            flags
        )
    }

    fun openAppPendingIntent(
        context: Context,
        focusReminderId: String?,
        requestCode: Int
    ): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            if (!focusReminderId.isNullOrEmpty()) {
                putExtra(EXTRA_FOCUS_REMINDER_ID, focusReminderId)
            }
        }
        return PendingIntent.getActivity(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    fun markDoneActionPendingIntent(
        context: Context,
        reminderId: String,
        dueRaw: String,
        notificationId: Int
    ): PendingIntent {
        val intent = Intent(context, NotificationActionReceiver::class.java).apply {
            action = ACTION_MARK_DONE
            putExtra(EXTRA_REMINDER_ID, reminderId)
            putExtra(EXTRA_DUE_RAW, dueRaw)
            putExtra(EXTRA_NOTIFICATION_ID, notificationId)
        }
        val requestCode = AlertPlanner.actionRequestCodeFor(ACTION_MARK_DONE, reminderId, dueRaw)
        return PendingIntent.getBroadcast(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    fun snoozeActionPendingIntent(
        context: Context,
        reminderId: String,
        dueRaw: String,
        notificationId: Int
    ): PendingIntent {
        val intent = Intent(context, NotificationActionReceiver::class.java).apply {
            action = ACTION_SNOOZE
            putExtra(EXTRA_REMINDER_ID, reminderId)
            putExtra(EXTRA_DUE_RAW, dueRaw)
            putExtra(EXTRA_NOTIFICATION_ID, notificationId)
        }
        val requestCode = AlertPlanner.actionRequestCodeFor(ACTION_SNOOZE, reminderId, dueRaw)
        return PendingIntent.getBroadcast(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    fun dismissAlarmActionPendingIntent(
        context: Context,
        notificationId: Int
    ): PendingIntent {
        val intent = Intent(context, NotificationActionReceiver::class.java).apply {
            action = ACTION_DISMISS_ALARM
            putExtra(EXTRA_NOTIFICATION_ID, notificationId)
        }
        return PendingIntent.getBroadcast(
            context,
            AlertPlanner.ALARM_FOREGROUND_NOTIFICATION_ID,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    fun alarmActivityIntent(
        context: Context,
        session: ActiveAlarmSession
    ): Intent = Intent(context, AlarmActivity::class.java).apply {
        flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        putExtra(EXTRA_REMINDER_ID, session.reminderId)
        putExtra(EXTRA_DUE_RAW, session.dueRaw)
        putExtra(EXTRA_TITLE, session.title)
        putExtra(EXTRA_DUE_TIME_TEXT, session.dueTimeText)
        putExtra(EXTRA_NOTES_PREVIEW, session.notesPreview)
        putExtra(EXTRA_IS_TEST, session.isTest)
    }

    fun alarmActivityPendingIntent(
        context: Context,
        session: ActiveAlarmSession
    ): PendingIntent = PendingIntent.getActivity(
        context,
        AlertPlanner.ALARM_FOREGROUND_NOTIFICATION_ID,
        alarmActivityIntent(context, session),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    )
}
