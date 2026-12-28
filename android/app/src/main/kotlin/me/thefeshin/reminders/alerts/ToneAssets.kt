package me.thefeshin.reminders.alerts

import android.content.ContentResolver
import android.content.Context
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.Ringtone
import android.media.RingtoneManager
import android.net.Uri
import android.provider.Settings
import me.thefeshin.reminders.R

object ToneAssets {

    fun rawResId(sound: AlertSound): Int? = when (sound) {
        AlertSound.SYSTEM_DEFAULT -> null
        AlertSound.CHIME -> R.raw.wr_chime
        AlertSound.BELL -> R.raw.wr_bell
        AlertSound.PULSE -> R.raw.wr_pulse
        AlertSound.RISE -> R.raw.wr_rise
        AlertSound.SOFT -> R.raw.wr_soft
        AlertSound.ALARM -> R.raw.wr_alarm
    }

    fun notificationSoundUri(context: Context, sound: AlertSound): Uri {
        val rawId = rawResId(sound)
        if (rawId != null) {
            return Uri.parse("${ContentResolver.SCHEME_ANDROID_RESOURCE}://${context.packageName}/$rawId")
        }
        return RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
            ?: Settings.System.DEFAULT_NOTIFICATION_URI
    }

    fun alarmSoundUri(context: Context, sound: AlertSound): Uri {
        val rawId = rawResId(sound)
        if (rawId != null) {
            return Uri.parse("${ContentResolver.SCHEME_ANDROID_RESOURCE}://${context.packageName}/$rawId")
        }
        return RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
            ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
            ?: Settings.System.DEFAULT_ALARM_ALERT_URI
    }
}

object TonePreviewPlayer {
    private val lock = Any()
    private var mediaPlayer: MediaPlayer? = null
    private var ringtone: Ringtone? = null

    fun preview(context: Context, sound: AlertSound) {
        stop()
        val appContext = context.applicationContext
        val rawId = ToneAssets.rawResId(sound)
        if (rawId == null) {
            playSystemDefault(appContext)
            return
        }
        try {
            val uri = ToneAssets.notificationSoundUri(appContext, sound)
            val player = MediaPlayer().apply {
                setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_NOTIFICATION_EVENT)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                )
                setDataSource(appContext, uri)
                setOnCompletionListener { mp ->
                    synchronized(lock) {
                        if (mediaPlayer === mp) {
                            mediaPlayer = null
                        }
                    }
                    try {
                        mp.release()
                    } catch (_: Throwable) {
                    }
                }
                setOnErrorListener { mp, _, _ ->
                    synchronized(lock) {
                        if (mediaPlayer === mp) {
                            mediaPlayer = null
                        }
                    }
                    try {
                        mp.release()
                    } catch (_: Throwable) {
                    }
                    true
                }
                prepare()
                start()
            }
            synchronized(lock) {
                mediaPlayer = player
            }
        } catch (_: Throwable) {
            stop()
        }
    }

    private fun playSystemDefault(context: Context) {
        try {
            val uri = ToneAssets.notificationSoundUri(context, AlertSound.SYSTEM_DEFAULT)
            val rt = RingtoneManager.getRingtone(context, uri) ?: return
            rt.audioAttributes = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_NOTIFICATION_EVENT)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()
            rt.play()
            synchronized(lock) {
                ringtone = rt
            }
        } catch (_: Throwable) {
            stop()
        }
    }

    fun stop() {
        val playerToStop: MediaPlayer?
        val ringtoneToStop: Ringtone?
        synchronized(lock) {
            playerToStop = mediaPlayer
            mediaPlayer = null
            ringtoneToStop = ringtone
            ringtone = null
        }
        try {
            playerToStop?.stop()
        } catch (_: Throwable) {
        }
        try {
            playerToStop?.release()
        } catch (_: Throwable) {
        }
        try {
            ringtoneToStop?.stop()
        } catch (_: Throwable) {
        }
    }
}
