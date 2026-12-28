package me.thefeshin.reminders.alerts

import android.app.KeyguardManager
import android.graphics.Color
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.NotificationsActive
import androidx.compose.material.icons.outlined.Snooze
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import me.thefeshin.reminders.data.AppAppearance
import me.thefeshin.reminders.data.DataStoreSettingsRepository
import me.thefeshin.reminders.ui.theme.RemindersTheme
import me.thefeshin.reminders.ui.theme.WrCard
import me.thefeshin.reminders.ui.theme.WrTheme

/**
 * Lock-screen-capable full-screen alarm UI shown for "Ring even when Silent" reminders.
 * Uses the Indigo Focus palette exclusively.
 */
class AlarmActivity : ComponentActivity() {

    private var sessionState by mutableStateOf<ActiveAlarmSession?>(null)
    private val settingsRepository by lazy { DataStoreSettingsRepository(applicationContext) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableLockScreenPresentation()
        enableEdgeToEdge()

        sessionState = extractSessionFromIntent(intent) ?: AlarmRingingService.activeSession.value
        if (sessionState == null) {
            finish()
            return
        }

        setContent {
            val settings by settingsRepository.settings.collectAsStateWithLifecycle(initialValue = null)
            val serviceSession by AlarmRingingService.activeSession.collectAsStateWithLifecycle()
            val appearance = settings?.appearance ?: AppAppearance.SYSTEM
            val systemDark = isSystemInDarkTheme()
            val isDark = when (appearance) {
                AppAppearance.SYSTEM -> systemDark
                AppAppearance.LIGHT -> false
                AppAppearance.DARK -> true
            }

            SideEffect {
                enableEdgeToEdge(
                    statusBarStyle = if (isDark) {
                        SystemBarStyle.dark(Color.TRANSPARENT)
                    } else {
                        SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT)
                    },
                    navigationBarStyle = if (isDark) {
                        SystemBarStyle.dark(Color.TRANSPARENT)
                    } else {
                        SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT)
                    }
                )
            }

            // Close automatically when AlarmRingingService auto-stops after 1 minute or is dismissed
            // from the notification shade.
            var sawServiceRunning by rememberFlag()
            LaunchedEffect(serviceSession) {
                if (serviceSession != null) {
                    sawServiceRunning = true
                    sessionState = serviceSession
                } else if (sawServiceRunning) {
                    finish()
                }
            }

            val current = sessionState
            if (current != null) {
                RemindersTheme(appearance = appearance) {
                    AlarmScreen(
                        session = current,
                        onMarkDone = { handleMarkDone(current) },
                        onSnooze = { handleSnooze(current) },
                        onStopTest = { handleStopOnly() }
                    )
                }
            }
        }
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        extractSessionFromIntent(intent)?.let { sessionState = it }
    }

    private fun enableLockScreenPresentation() {
        setShowWhenLocked(true)
        setTurnScreenOn(true)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val keyguard = getSystemService(KeyguardManager::class.java)
        if (keyguard?.isKeyguardLocked == true) {
            keyguard.requestDismissKeyguard(this, null)
        }
    }

    private fun extractSessionFromIntent(intent: android.content.Intent?): ActiveAlarmSession? {
        if (intent == null) return null
        val title = intent.getStringExtra(AlertIntents.EXTRA_TITLE) ?: return null
        return ActiveAlarmSession(
            reminderId = intent.getStringExtra(AlertIntents.EXTRA_REMINDER_ID).orEmpty(),
            dueRaw = intent.getStringExtra(AlertIntents.EXTRA_DUE_RAW).orEmpty(),
            title = title,
            dueTimeText = intent.getStringExtra(AlertIntents.EXTRA_DUE_TIME_TEXT).orEmpty(),
            notesPreview = intent.getStringExtra(AlertIntents.EXTRA_NOTES_PREVIEW),
            isTest = intent.getBooleanExtra(AlertIntents.EXTRA_IS_TEST, false)
        )
    }

    private fun handleMarkDone(session: ActiveAlarmSession) {
        AlarmRingingService.stop(this)
        lifecycleScope.launch {
            try {
                ReminderAlertActions.markDone(applicationContext, session.reminderId)
            } finally {
                finish()
            }
        }
    }

    private fun handleSnooze(session: ActiveAlarmSession) {
        AlarmRingingService.stop(this)
        lifecycleScope.launch {
            try {
                val profile = settingsRepository.settings.first().alertProfile
                ReminderAlertActions.snooze(
                    context = applicationContext,
                    reminderId = session.reminderId,
                    dueRaw = session.dueRaw,
                    profile = profile
                )
            } finally {
                finish()
            }
        }
    }

    private fun handleStopOnly() {
        AlarmRingingService.stop(this)
        finish()
    }
}

@Composable
private fun rememberFlag() = androidx.compose.runtime.remember { mutableStateOf(false) }

@Composable
private fun AlarmScreen(
    session: ActiveAlarmSession,
    onMarkDone: () -> Unit,
    onSnooze: () -> Unit,
    onStopTest: () -> Unit
) {
    val colors = WrTheme.colors

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(colors.canvas)
            .safeDrawingPadding()
            .padding(horizontal = 24.dp, vertical = 28.dp)
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize(),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.SpaceBetween
        ) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                modifier = Modifier.padding(top = 28.dp)
            ) {
                Box(
                    modifier = Modifier
                        .size(72.dp)
                        .clip(CircleShape)
                        .background(colors.raised)
                        .border(1.5.dp, colors.accent, CircleShape),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Outlined.NotificationsActive,
                        contentDescription = null,
                        tint = colors.accent,
                        modifier = Modifier.size(34.dp)
                    )
                }

                Spacer(modifier = Modifier.height(20.dp))

                Text(
                    text = if (session.isTest) "TEST ALARM" else "REMINDER ALARM",
                    fontSize = 12.sp,
                    fontWeight = FontWeight.SemiBold,
                    letterSpacing = 1.8.sp,
                    color = colors.accent
                )

                if (session.dueTimeText.isNotBlank()) {
                    Spacer(modifier = Modifier.height(10.dp))
                    Text(
                        text = session.dueTimeText,
                        fontFamily = FontFamily.Serif,
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 44.sp,
                        color = colors.ink
                    )
                }
            }

            WrCard(
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(24.dp)
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 22.dp, vertical = 22.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(
                        text = session.title,
                        fontFamily = FontFamily.Serif,
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 24.sp,
                        lineHeight = 30.sp,
                        color = colors.ink,
                        textAlign = TextAlign.Center,
                        maxLines = 4,
                        overflow = TextOverflow.Ellipsis
                    )

                    if (!session.notesPreview.isNullOrBlank()) {
                        Text(
                            text = session.notesPreview,
                            fontSize = 15.sp,
                            lineHeight = 21.sp,
                            color = colors.muted,
                            textAlign = TextAlign.Center,
                            maxLines = 3,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
            }

            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(bottom = 12.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                if (session.isTest) {
                    Button(
                        onClick = onStopTest,
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(56.dp),
                        shape = RoundedCornerShape(18.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = colors.accent,
                            contentColor = colors.onAccent
                        )
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Close,
                            contentDescription = null,
                            modifier = Modifier.size(20.dp)
                        )
                        Spacer(modifier = Modifier.size(8.dp))
                        Text(
                            text = "Stop Alarm",
                            fontSize = 16.sp,
                            fontWeight = FontWeight.SemiBold
                        )
                    }
                } else {
                    Button(
                        onClick = onMarkDone,
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(56.dp),
                        shape = RoundedCornerShape(18.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = colors.success,
                            contentColor = colors.onAccent
                        )
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Check,
                            contentDescription = null,
                            modifier = Modifier.size(20.dp)
                        )
                        Spacer(modifier = Modifier.size(8.dp))
                        Text(
                            text = "Done",
                            fontSize = 16.sp,
                            fontWeight = FontWeight.SemiBold
                        )
                    }

                    OutlinedButton(
                        onClick = onSnooze,
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(54.dp),
                        shape = RoundedCornerShape(18.dp),
                        border = androidx.compose.foundation.BorderStroke(1.dp, colors.hairline),
                        colors = ButtonDefaults.outlinedButtonColors(
                            containerColor = colors.card,
                            contentColor = colors.ink
                        )
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Snooze,
                            contentDescription = null,
                            tint = colors.accent,
                            modifier = Modifier.size(20.dp)
                        )
                        Spacer(modifier = Modifier.size(8.dp))
                        Text(
                            text = "Snooze 10 min",
                            fontSize = 16.sp,
                            fontWeight = FontWeight.SemiBold
                        )
                    }
                }
            }
        }
    }
}
