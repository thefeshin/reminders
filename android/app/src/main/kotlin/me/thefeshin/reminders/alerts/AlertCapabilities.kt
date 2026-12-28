package me.thefeshin.reminders.alerts

import android.Manifest
import android.app.AlarmManager
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat

data class AlertCapabilities(
    val notificationsGranted: Boolean,
    val exactAlarmsAvailable: Boolean,
    val fullScreenIntentAllowed: Boolean
) {
    companion object {
        val ALL_GRANTED = AlertCapabilities(
            notificationsGranted = true,
            exactAlarmsAvailable = true,
            fullScreenIntentAllowed = true
        )
    }
}

object AlertPermissionChecker {

    fun check(context: Context): AlertCapabilities {
        val appContext = context.applicationContext
        val notificationManager = appContext.getSystemService(NotificationManager::class.java)
        val alarmManager = appContext.getSystemService(AlarmManager::class.java)

        val notificationsGranted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(
                appContext,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED &&
                NotificationManagerCompat.from(appContext).areNotificationsEnabled()
        } else {
            NotificationManagerCompat.from(appContext).areNotificationsEnabled()
        }

        val exactAlarmsAvailable = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            try {
                alarmManager.canScheduleExactAlarms()
            } catch (_: Throwable) {
                false
            }
        } else {
            true
        }

        val fullScreenIntentAllowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            try {
                notificationManager.canUseFullScreenIntent()
            } catch (_: Throwable) {
                false
            }
        } else {
            true
        }

        return AlertCapabilities(
            notificationsGranted = notificationsGranted,
            exactAlarmsAvailable = exactAlarmsAvailable,
            fullScreenIntentAllowed = fullScreenIntentAllowed
        )
    }

    fun appNotificationSettingsIntent(context: Context): Intent =
        Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
            putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }

    fun fullScreenIntentSettingsIntent(context: Context): Intent =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT).apply {
                data = Uri.parse("package:${context.packageName}")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        } else {
            appNotificationSettingsIntent(context)
        }

    fun exactAlarmSettingsIntent(context: Context): Intent =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM).apply {
                data = Uri.parse("package:${context.packageName}")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        } else {
            appNotificationSettingsIntent(context)
        }
}
