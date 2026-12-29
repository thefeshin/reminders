package me.thefeshin.reminders.model

import android.content.Intent
import me.thefeshin.reminders.BuildConfig
import me.thefeshin.reminders.alerts.AlertIntents
import me.thefeshin.reminders.alerts.AlertSound
import me.thefeshin.reminders.alerts.AlertStyle
import me.thefeshin.reminders.core.ReminderTSVLine
import me.thefeshin.reminders.data.AppAppearance
import java.time.Instant
import java.time.ZoneId

/**
 * Debug-only launch extras for automated screenshot capture, mirroring the iPhone's
 * `DebugLaunchOptions`. Always returns [EMPTY] in release builds.
 */
data class DebugLaunchConfig(
    val seedTsvPath: String? = null,
    val seedCompletedTsvPath: String? = null,
    val openSettings: Boolean = false,
    val composerReminderId: String? = null,
    val notesPreview: Boolean = false,
    val expandAll: Boolean = false,
    val expandFirst: Boolean = false,
    val expandId: String? = null,
    val focusReminderId: String? = null,
    val appearanceOverride: AppAppearance? = null,
    val forceKeepCompleted: Boolean = false,
    val showCompleted: Boolean = false,
    val swipeDemo: SwipeDemoSpec? = null,
    val nowOverride: Instant? = null,
    val skipNotificationPrompt: Boolean = false,
    val alertStyleOverride: AlertStyle? = null,
    val alertSoundOverride: AlertSound? = null,
    val ringWhenSilentOverride: Boolean? = null,
    val connectFolderPath: String? = null,
    val forgetSyncFolder: Boolean = false,
    val simulateSyncFooter: String? = null
) {
    companion object {
        val EMPTY = DebugLaunchConfig()

        fun fromIntent(intent: Intent?, zone: ZoneId = ZoneId.systemDefault()): DebugLaunchConfig {
            val focusId = intent?.getStringExtra(AlertIntents.EXTRA_FOCUS_REMINDER_ID)
                ?.takeIf { it.isNotBlank() }
            if (!BuildConfig.DEBUG || intent == null) {
                return if (focusId != null) DebugLaunchConfig(focusReminderId = focusId) else EMPTY
            }
            val extras = intent.extras ?: return EMPTY
            val nowRaw = extras.getString("now")?.takeIf { it.isNotBlank() }
            val ringOverride = if (extras.containsKey("ring_when_silent")) {
                extras.getBoolean("ring_when_silent", false)
            } else {
                null
            }
            return DebugLaunchConfig(
                seedTsvPath = extras.getString("seed_tsv")?.takeIf { it.isNotBlank() },
                seedCompletedTsvPath = extras.getString("seed_completed_tsv")?.takeIf { it.isNotBlank() },
                openSettings = extras.getBoolean("open_settings", false),
                composerReminderId = extras.getString("composer_id")?.takeIf { it.isNotBlank() },
                notesPreview = extras.getBoolean("notes_preview", false),
                expandAll = extras.getBoolean("expand_all", false),
                expandFirst = extras.getBoolean("expand_first", false),
                expandId = extras.getString("expand_id")?.takeIf { it.isNotBlank() },
                focusReminderId = focusId,
                appearanceOverride = AppAppearance.fromWireValue(extras.getString("appearance")),
                forceKeepCompleted = extras.getBoolean("keep_completed", false),
                showCompleted = extras.getBoolean("show_completed", false),
                swipeDemo = SwipeDemoSpec.parse(extras.getString("swipe_demo")),
                nowOverride = nowRaw?.let { ReminderTSVLine.parseDue(it, zone = zone) },
                skipNotificationPrompt = extras.getBoolean("skip_notification_prompt", false),
                alertStyleOverride = AlertStyle.fromWireValue(extras.getString("alert_style")),
                alertSoundOverride = AlertSound.fromWireValue(extras.getString("alert_sound")),
                ringWhenSilentOverride = ringOverride,
                connectFolderPath = extras.getString("connect_folder")?.takeIf { it.isNotBlank() },
                forgetSyncFolder = extras.getBoolean("forget_sync_folder", false),
                simulateSyncFooter = extras.getString("simulate_sync_footer")?.takeIf { it.isNotBlank() }
            )
        }
    }
}
