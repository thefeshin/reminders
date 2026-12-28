package me.thefeshin.reminders.alerts

enum class AlertStyle(val wireValue: String, val label: String) {
    SOUND_AND_VIBRATION("soundAndVibration", "Sound & vibration"),
    SOUND_ONLY("soundOnly", "Sound only"),
    VIBRATE_ONLY("vibrateOnly", "Vibrate only"),
    SILENT("silent", "Silent");

    val playsSound: Boolean
        get() = this == SOUND_AND_VIBRATION || this == SOUND_ONLY

    val vibrates: Boolean
        get() = this == SOUND_AND_VIBRATION || this == VIBRATE_ONLY

    companion object {
        fun fromWireValue(raw: String?): AlertStyle? =
            entries.firstOrNull { it.wireValue == raw }
    }
}

enum class AlertSound(
    val wireValue: String,
    val label: String,
    val rawResourceName: String?
) {
    SYSTEM_DEFAULT("default", "System default", null),
    CHIME("chime", "Chime", "wr_chime"),
    BELL("bell", "Bell", "wr_bell"),
    PULSE("pulse", "Pulse", "wr_pulse"),
    RISE("rise", "Rise", "wr_rise"),
    SOFT("soft", "Soft", "wr_soft"),
    ALARM("alarm", "Alarm", "wr_alarm");

    companion object {
        fun fromWireValue(raw: String?): AlertSound? =
            entries.firstOrNull { it.wireValue == raw }
    }
}

data class AlertProfile(
    val style: AlertStyle = AlertStyle.SOUND_AND_VIBRATION,
    val sound: AlertSound = AlertSound.SYSTEM_DEFAULT,
    val ringWhenSilent: Boolean = false
) {
    val signature: String
        get() = "${style.wireValue}|${sound.wireValue}|${if (ringWhenSilent) "ring" else "notify"}"

    val channelSpec: AlertChannelSpec
        get() = AlertChannelSpec.from(this)

    companion object {
        val DEFAULT = AlertProfile()
    }
}
