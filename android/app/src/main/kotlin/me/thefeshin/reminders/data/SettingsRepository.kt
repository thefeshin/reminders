package me.thefeshin.reminders.data

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import me.thefeshin.reminders.alerts.AlertSound
import me.thefeshin.reminders.alerts.AlertStyle
import me.thefeshin.reminders.core.RepeatRule
import me.thefeshin.reminders.sync.SyncFolderConfig
import me.thefeshin.reminders.sync.SyncProviderKind

interface SettingsRepository {
    val settings: Flow<AppSettings>

    suspend fun setAppearance(appearance: AppAppearance)
    suspend fun setWeekendDays(days: List<Int>)
    suspend fun setSwipeEnabled(enabled: Boolean)
    suspend fun setSwipeLeftAction(action: SwipeAction)
    suspend fun setSwipeRightAction(action: SwipeAction)
    suspend fun setKeepCompleted(keep: Boolean)
    suspend fun setAlertStyle(style: AlertStyle)
    suspend fun setAlertSound(sound: AlertSound)
    suspend fun setRingWhenSilent(enabled: Boolean)
    suspend fun setNotificationsPrompted(prompted: Boolean)
    suspend fun setSyncFolder(config: SyncFolderConfig)
}

private val Context.settingsDataStore: DataStore<Preferences> by preferencesDataStore(name = "reminders_settings")

class DataStoreSettingsRepository(
    private val dataStore: DataStore<Preferences>,
    private val defaultWeekendProvider: () -> List<Int> = { WeekendLocaleHelper.systemDefault() }
) : SettingsRepository {

    constructor(context: Context) : this(context.applicationContext.settingsDataStore)

    private object Keys {
        val APPEARANCE = stringPreferencesKey("settings.appearance")
        val WEEKEND_DAYS = stringPreferencesKey("settings.weekendDays")
        val SWIPE_ENABLED = booleanPreferencesKey("settings.swipeEnabled")
        val SWIPE_LEFT = stringPreferencesKey("settings.swipeLeftAction")
        val SWIPE_RIGHT = stringPreferencesKey("settings.swipeRightAction")
        val KEEP_COMPLETED = booleanPreferencesKey("settings.keepCompleted")
        val ALERT_STYLE = stringPreferencesKey("settings.alertStyle")
        val ALERT_SOUND = stringPreferencesKey("settings.alertSound")
        val RING_WHEN_SILENT = booleanPreferencesKey("settings.ringWhenSilent")
        val NOTIFICATIONS_PROMPTED = booleanPreferencesKey("settings.notificationsPrompted")
        val SYNC_PROVIDER = stringPreferencesKey("settings.syncProvider")
        val SYNC_TREE_URI = stringPreferencesKey("settings.syncTreeUri")
        val SYNC_FOLDER_NAME = stringPreferencesKey("settings.syncFolderName")
    }

    private val initialWeekend: List<Int> by lazy {
        sanitizeWeekendOrDefault(defaultWeekendProvider())
    }

    override val settings: Flow<AppSettings> = dataStore.data.map { prefs ->
        val appearance = AppAppearance.fromWireValue(prefs[Keys.APPEARANCE]) ?: AppAppearance.SYSTEM
        val weekendDays = parseStoredWeekend(prefs[Keys.WEEKEND_DAYS]) ?: initialWeekend
        val swipeEnabled = prefs[Keys.SWIPE_ENABLED] ?: true
        val swipeLeft = SwipeAction.fromWireValue(prefs[Keys.SWIPE_LEFT]) ?: SwipeAction.DELETE
        val swipeRight = SwipeAction.fromWireValue(prefs[Keys.SWIPE_RIGHT]) ?: SwipeAction.MARK_DONE
        val keepCompleted = prefs[Keys.KEEP_COMPLETED] ?: false
        val alertStyle = AlertStyle.fromWireValue(prefs[Keys.ALERT_STYLE]) ?: AlertStyle.SOUND_AND_VIBRATION
        val alertSound = AlertSound.fromWireValue(prefs[Keys.ALERT_SOUND]) ?: AlertSound.SYSTEM_DEFAULT
        val ringWhenSilent = prefs[Keys.RING_WHEN_SILENT] ?: false
        val notificationsPrompted = prefs[Keys.NOTIFICATIONS_PROMPTED] ?: false
        val syncProvider = SyncProviderKind.fromWireValue(prefs[Keys.SYNC_PROVIDER]) ?: SyncProviderKind.LOCAL
        val syncTreeUri = prefs[Keys.SYNC_TREE_URI]?.takeIf { it.isNotBlank() }
        val syncFolderName = prefs[Keys.SYNC_FOLDER_NAME]?.takeIf { it.isNotBlank() }
        val syncFolder = if (syncProvider == SyncProviderKind.LOCAL || syncTreeUri == null) {
            SyncFolderConfig()
        } else {
            SyncFolderConfig(
                providerKind = syncProvider,
                treeUri = syncTreeUri,
                folderName = syncFolderName
            )
        }
        AppSettings(
            appearance = appearance,
            weekendDays = weekendDays,
            swipeEnabled = swipeEnabled,
            swipeLeftAction = swipeLeft,
            swipeRightAction = swipeRight,
            keepCompleted = keepCompleted,
            alertStyle = alertStyle,
            alertSound = alertSound,
            ringWhenSilent = ringWhenSilent,
            notificationsPrompted = notificationsPrompted,
            syncFolder = syncFolder
        )
    }

    override suspend fun setAppearance(appearance: AppAppearance) {
        dataStore.edit { it[Keys.APPEARANCE] = appearance.wireValue }
    }

    override suspend fun setWeekendDays(days: List<Int>) {
        val clean = sanitizeWeekendOrDefault(days)
        dataStore.edit { it[Keys.WEEKEND_DAYS] = clean.joinToString(",") }
    }

    override suspend fun setSwipeEnabled(enabled: Boolean) {
        dataStore.edit { it[Keys.SWIPE_ENABLED] = enabled }
    }

    override suspend fun setSwipeLeftAction(action: SwipeAction) {
        dataStore.edit { it[Keys.SWIPE_LEFT] = action.wireValue }
    }

    override suspend fun setSwipeRightAction(action: SwipeAction) {
        dataStore.edit { it[Keys.SWIPE_RIGHT] = action.wireValue }
    }

    override suspend fun setKeepCompleted(keep: Boolean) {
        dataStore.edit { it[Keys.KEEP_COMPLETED] = keep }
    }

    override suspend fun setAlertStyle(style: AlertStyle) {
        dataStore.edit { it[Keys.ALERT_STYLE] = style.wireValue }
    }

    override suspend fun setAlertSound(sound: AlertSound) {
        dataStore.edit { it[Keys.ALERT_SOUND] = sound.wireValue }
    }

    override suspend fun setRingWhenSilent(enabled: Boolean) {
        dataStore.edit { it[Keys.RING_WHEN_SILENT] = enabled }
    }

    override suspend fun setNotificationsPrompted(prompted: Boolean) {
        dataStore.edit { it[Keys.NOTIFICATIONS_PROMPTED] = prompted }
    }

    override suspend fun setSyncFolder(config: SyncFolderConfig) {
        dataStore.edit { prefs ->
            if (config.isLocal) {
                prefs.remove(Keys.SYNC_PROVIDER)
                prefs.remove(Keys.SYNC_TREE_URI)
                prefs.remove(Keys.SYNC_FOLDER_NAME)
            } else {
                prefs[Keys.SYNC_PROVIDER] = config.providerKind.wireValue
                config.treeUri?.let { prefs[Keys.SYNC_TREE_URI] = it } ?: prefs.remove(Keys.SYNC_TREE_URI)
                config.folderName?.let { prefs[Keys.SYNC_FOLDER_NAME] = it } ?: prefs.remove(Keys.SYNC_FOLDER_NAME)
            }
        }
    }

    private fun parseStoredWeekend(raw: String?): List<Int>? {
        if (raw.isNullOrBlank()) return null
        val parsed = raw.split(',').mapNotNull { it.trim().toIntOrNull() }
            .filter { it in 1..7 }
            .distinct()
            .sorted()
        return if (parsed.size in 1..6) parsed else null
    }

    private fun sanitizeWeekendOrDefault(days: List<Int>): List<Int> {
        val clean = days.filter { it in 1..7 }.distinct().sorted()
        return if (clean.size in 1..6) clean else RepeatRule.DEFAULT_WEEKEND
    }
}
