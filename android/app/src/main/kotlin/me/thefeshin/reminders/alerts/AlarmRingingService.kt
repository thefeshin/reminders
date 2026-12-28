package me.thefeshin.reminders.alerts

import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import androidx.core.content.ContextCompat
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

data class ActiveAlarmSession(
    val reminderId: String,
    val dueRaw: String,
    val title: String,
    val dueTimeText: String,
    val notesPreview: String?,
    val isTest: Boolean
)

/**
 * Foreground service that owns looping `USAGE_ALARM` playback and vibration for
 * "Ring even when Silent" alerts, launches the lock-screen [AlarmActivity] via full-screen
 * intent notification, and auto-stops after 1 minute.
 */
class AlarmRingingService : Service() {

    private var mediaPlayer: MediaPlayer? = null
    private var vibrator: Vibrator? = null
    private var audioManager: AudioManager? = null
    private var audioFocusRequest: AudioFocusRequest? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val autoStopRunnable = Runnable {
        stopSelf()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }

        val reminderId = intent?.getStringExtra(AlertIntents.EXTRA_REMINDER_ID).orEmpty()
        val dueRaw = intent?.getStringExtra(AlertIntents.EXTRA_DUE_RAW).orEmpty()
        val title = intent?.getStringExtra(AlertIntents.EXTRA_TITLE).orEmpty().ifBlank { "Reminder" }
        val dueTimeText = intent?.getStringExtra(AlertIntents.EXTRA_DUE_TIME_TEXT).orEmpty()
        val notesPreview = intent?.getStringExtra(AlertIntents.EXTRA_NOTES_PREVIEW)
        val isTest = intent?.getBooleanExtra(AlertIntents.EXTRA_IS_TEST, false) ?: false
        val style = AlertStyle.fromWireValue(intent?.getStringExtra(EXTRA_STYLE))
            ?: AlertStyle.SOUND_AND_VIBRATION
        val sound = AlertSound.fromWireValue(intent?.getStringExtra(EXTRA_SOUND))
            ?: AlertSound.SYSTEM_DEFAULT

        val session = ActiveAlarmSession(
            reminderId = reminderId,
            dueRaw = dueRaw,
            title = title,
            dueTimeText = dueTimeText,
            notesPreview = notesPreview,
            isTest = isTest
        )
        _activeSession.value = session

        val notification = ReminderNotifier.buildAlarmForegroundNotification(this, session)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                AlertPlanner.ALARM_FOREGROUND_NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
            )
        } else {
            startForeground(AlertPlanner.ALARM_FOREGROUND_NOTIFICATION_ID, notification)
        }

        stopPlaybackAndVibration()
        if (style.playsSound) {
            startAlarmSound(sound)
        }
        if (style.vibrates) {
            startAlarmVibration()
        }

        mainHandler.removeCallbacks(autoStopRunnable)
        mainHandler.postDelayed(autoStopRunnable, AUTO_STOP_MILLIS)

        return START_NOT_STICKY
    }

    override fun onDestroy() {
        mainHandler.removeCallbacks(autoStopRunnable)
        stopPlaybackAndVibration()
        _activeSession.value = null
        ReminderNotifier.cancelNotification(this, AlertPlanner.ALARM_FOREGROUND_NOTIFICATION_ID)
        super.onDestroy()
    }

    private fun startAlarmSound(sound: AlertSound) {
        try {
            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ALARM)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()
            val am = getSystemService(AudioManager::class.java)
            if (am != null) {
                val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                    .setAudioAttributes(attrs)
                    .build()
                am.requestAudioFocus(req)
                audioManager = am
                audioFocusRequest = req
            }
            val uri = ToneAssets.alarmSoundUri(this, sound)
            val player = MediaPlayer().apply {
                setAudioAttributes(attrs)
                setDataSource(this@AlarmRingingService, uri)
                isLooping = true
                prepare()
                start()
            }
            mediaPlayer = player
        } catch (_: Throwable) {
            // Audio unavailable (e.g. headless emulator with -no-audio) — keep screen & vibration alive.
        }
    }

    private fun startAlarmVibration() {
        try {
            val vib = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                getSystemService(VibratorManager::class.java)?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                getSystemService(Vibrator::class.java)
            } ?: return
            if (!vib.hasVibrator()) return

            val effect = VibrationEffect.createWaveform(
                longArrayOf(0L, 450L, 350L, 450L, 900L),
                0
            )
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val attrs = VibrationAttributes.Builder()
                    .setUsage(VibrationAttributes.USAGE_ALARM)
                    .build()
                vib.vibrate(effect, attrs)
            } else {
                @Suppress("DEPRECATION")
                val attrs = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ALARM)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
                @Suppress("DEPRECATION")
                vib.vibrate(effect, attrs)
            }
            vibrator = vib
        } catch (_: Throwable) {
        }
    }

    private fun stopPlaybackAndVibration() {
        try {
            mediaPlayer?.stop()
        } catch (_: Throwable) {
        }
        try {
            mediaPlayer?.release()
        } catch (_: Throwable) {
        }
        mediaPlayer = null

        try {
            vibrator?.cancel()
        } catch (_: Throwable) {
        }
        vibrator = null

        try {
            val req = audioFocusRequest
            if (req != null) {
                audioManager?.abandonAudioFocusRequest(req)
            }
        } catch (_: Throwable) {
        }
        audioFocusRequest = null
    }

    companion object {
        const val AUTO_STOP_MILLIS: Long = 60_000L
        private const val ACTION_START = "me.thefeshin.reminders.alarm.START"
        private const val ACTION_STOP = "me.thefeshin.reminders.alarm.STOP"
        private const val EXTRA_STYLE = "extra_alert_style"
        private const val EXTRA_SOUND = "extra_alert_sound"

        private val _activeSession = MutableStateFlow<ActiveAlarmSession?>(null)
        val activeSession: StateFlow<ActiveAlarmSession?> = _activeSession.asStateFlow()

        fun start(
            context: Context,
            session: ActiveAlarmSession,
            profile: AlertProfile
        ) {
            val intent = Intent(context, AlarmRingingService::class.java).apply {
                action = ACTION_START
                putExtra(AlertIntents.EXTRA_REMINDER_ID, session.reminderId)
                putExtra(AlertIntents.EXTRA_DUE_RAW, session.dueRaw)
                putExtra(AlertIntents.EXTRA_TITLE, session.title)
                putExtra(AlertIntents.EXTRA_DUE_TIME_TEXT, session.dueTimeText)
                putExtra(AlertIntents.EXTRA_NOTES_PREVIEW, session.notesPreview)
                putExtra(AlertIntents.EXTRA_IS_TEST, session.isTest)
                putExtra(EXTRA_STYLE, profile.style.wireValue)
                putExtra(EXTRA_SOUND, profile.sound.wireValue)
            }
            ContextCompat.startForegroundService(context.applicationContext, intent)
        }

        fun stop(context: Context) {
            val appContext = context.applicationContext
            appContext.stopService(Intent(appContext, AlarmRingingService::class.java))
            ReminderNotifier.cancelNotification(appContext, AlertPlanner.ALARM_FOREGROUND_NOTIFICATION_ID)
        }
    }
}
