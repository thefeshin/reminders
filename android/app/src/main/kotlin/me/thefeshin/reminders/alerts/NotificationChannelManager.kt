package me.thefeshin.reminders.alerts

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.media.AudioAttributes

object NotificationChannelManager {

    fun ensureChannels(context: Context, profile: AlertProfile): String {
        val appContext = context.applicationContext
        val manager = appContext.getSystemService(NotificationManager::class.java)
        val spec = AlertChannelSpec.from(profile)

        val importance = if (spec.isHighPriority) {
            NotificationManager.IMPORTANCE_HIGH
        } else {
            NotificationManager.IMPORTANCE_DEFAULT
        }

        val reminderChannel = NotificationChannel(
            spec.channelId,
            "Reminders",
            importance
        ).apply {
            description = "Due reminder alerts (${profile.style.label})"
            setShowBadge(true)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            if (spec.enableSound && spec.sound != null) {
                val audioAttributes = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION_EVENT)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
                setSound(ToneAssets.notificationSoundUri(appContext, spec.sound), audioAttributes)
            } else {
                setSound(null, null)
            }
            if (spec.enableVibration) {
                enableVibration(true)
            } else {
                enableVibration(false)
                vibrationPattern = null
            }
        }
        manager.createNotificationChannel(reminderChannel)

        val existingIds = manager.notificationChannels.map { it.id }
        for (obsoleteId in AlertChannelSpec.obsoleteChannelIds(existingIds, spec.channelId)) {
            manager.deleteNotificationChannel(obsoleteId)
        }

        // Dedicated full-screen alarm channel: sound & vibration are driven directly by
        // AlarmRingingService with USAGE_ALARM so playback loops and honors silent/DND.
        val alarmChannel = NotificationChannel(
            AlertChannelSpec.ALARM_FULLSCREEN_CHANNEL_ID,
            "Reminder Alarms",
            NotificationManager.IMPORTANCE_HIGH
        ).apply {
            description = "Full-screen alarms when Ring even when Silent is enabled"
            setSound(null, null)
            enableVibration(false)
            vibrationPattern = null
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            setBypassDnd(true)
        }
        manager.createNotificationChannel(alarmChannel)

        return spec.channelId
    }
}
