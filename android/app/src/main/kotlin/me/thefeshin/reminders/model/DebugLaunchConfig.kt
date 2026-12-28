package me.thefeshin.reminders.model

import android.content.Intent
import me.thefeshin.reminders.BuildConfig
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
    val appearanceOverride: AppAppearance? = null,
    val forceKeepCompleted: Boolean = false,
    val showCompleted: Boolean = false,
    val swipeDemo: SwipeDemoSpec? = null,
    val nowOverride: Instant? = null
) {
    companion object {
        val EMPTY = DebugLaunchConfig()

        fun fromIntent(intent: Intent?, zone: ZoneId = ZoneId.systemDefault()): DebugLaunchConfig {
            if (!BuildConfig.DEBUG || intent == null) return EMPTY
            val extras = intent.extras ?: return EMPTY
            val nowRaw = extras.getString("now")?.takeIf { it.isNotBlank() }
            return DebugLaunchConfig(
                seedTsvPath = extras.getString("seed_tsv")?.takeIf { it.isNotBlank() },
                seedCompletedTsvPath = extras.getString("seed_completed_tsv")?.takeIf { it.isNotBlank() },
                openSettings = extras.getBoolean("open_settings", false),
                composerReminderId = extras.getString("composer_id")?.takeIf { it.isNotBlank() },
                notesPreview = extras.getBoolean("notes_preview", false),
                expandAll = extras.getBoolean("expand_all", false),
                expandFirst = extras.getBoolean("expand_first", false),
                expandId = extras.getString("expand_id")?.takeIf { it.isNotBlank() },
                appearanceOverride = AppAppearance.fromWireValue(extras.getString("appearance")),
                forceKeepCompleted = extras.getBoolean("keep_completed", false),
                showCompleted = extras.getBoolean("show_completed", false),
                swipeDemo = SwipeDemoSpec.parse(extras.getString("swipe_demo")),
                nowOverride = nowRaw?.let { ReminderTSVLine.parseDue(it, zone = zone) }
            )
        }
    }
}
