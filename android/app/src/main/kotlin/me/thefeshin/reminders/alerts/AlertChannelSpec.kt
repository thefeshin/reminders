package me.thefeshin.reminders.alerts

/**
 * Pure specification for Android notification channels derived from an [AlertProfile].
 *
 * Notification channels are immutable once created on Android, so each distinct
 * `(style, effectiveSound)` combination gets its own deterministic channel ID; when
 * the user changes their alert profile, the new channel is created and obsolete
 * `wr_reminders_*` channels are deleted.
 */
data class AlertChannelSpec(
    val channelId: String,
    val enableSound: Boolean,
    val sound: AlertSound?,
    val enableVibration: Boolean,
    val isHighPriority: Boolean
) {
    companion object {
        const val REMINDER_CHANNEL_PREFIX = "wr_reminders_"
        const val ALARM_FULLSCREEN_CHANNEL_ID = "wr_alarm_fullscreen"

        fun channelIdFor(profile: AlertProfile): String {
            val soundKey = if (profile.style.playsSound) profile.sound.wireValue else "none"
            return "${REMINDER_CHANNEL_PREFIX}${profile.style.wireValue}_${soundKey}"
        }

        fun from(profile: AlertProfile): AlertChannelSpec = AlertChannelSpec(
            channelId = channelIdFor(profile),
            enableSound = profile.style.playsSound,
            sound = if (profile.style.playsSound) profile.sound else null,
            enableVibration = profile.style.vibrates,
            isHighPriority = profile.style != AlertStyle.SILENT
        )

        fun obsoleteChannelIds(
            existingChannelIds: Iterable<String>,
            activeChannelId: String
        ): List<String> = existingChannelIds.filter { id ->
            id.startsWith(REMINDER_CHANNEL_PREFIX) && id != activeChannelId
        }
    }
}
