package me.thefeshin.reminders

import android.content.Context
import android.content.Intent
import android.net.Uri
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import me.thefeshin.reminders.alerts.AndroidAlertScheduler
import me.thefeshin.reminders.data.DataStoreSettingsRepository
import me.thefeshin.reminders.sync.AndroidSyncWorkScheduler
import me.thefeshin.reminders.sync.BackupManager
import me.thefeshin.reminders.sync.FolderBackend
import me.thefeshin.reminders.sync.LocalAppBackend
import me.thefeshin.reminders.sync.SafTreeBackend
import me.thefeshin.reminders.sync.SyncFolderConfig
import me.thefeshin.reminders.sync.SyncProviderKind
import me.thefeshin.reminders.sync.SyncWorkScheduler
import me.thefeshin.reminders.sync.SyncingReminderRepository
import java.io.File

/**
 * Process-wide dependency graph shared by [MainActivity], [me.thefeshin.reminders.sync.SyncWorker],
 * and background alert receivers/services so UI, sync, and alerts always observe one repository
 * and local cache.
 */
class AppGraph private constructor(private val appContext: Context) {

    val settingsRepository: DataStoreSettingsRepository = DataStoreSettingsRepository(appContext)
    val backupManager: BackupManager = BackupManager(File(appContext.filesDir, BackupManager.DEFAULT_DIR_NAME))
    val repository: SyncingReminderRepository = SyncingReminderRepository(
        localDirectory = appContext.filesDir,
        cacheDirectory = File(appContext.filesDir, "sync-cache"),
        backupManager = backupManager
    )
    val alertScheduler: AndroidAlertScheduler = AndroidAlertScheduler(
        context = appContext,
        settingsRepository = settingsRepository
    )
    val syncWorkScheduler: SyncWorkScheduler = AndroidSyncWorkScheduler(appContext)

    private val initMutex = Mutex()
    @Volatile
    private var initialized = false

    suspend fun ensureBackendInitialized() {
        if (initialized) return
        initMutex.withLock {
            if (initialized) return
            val config = settingsRepository.settings.first().syncFolder
            val backend = buildBackendForConfig(config)
            repository.configureBackend(backend)
            syncWorkScheduler.updateSchedule(backend.providerKind)
            initialized = true
        }
    }

    fun buildBackendForConfig(config: SyncFolderConfig): FolderBackend {
        if (config.isLocal) {
            return LocalAppBackend(directory = appContext.filesDir)
        }
        return when (config.providerKind) {
            SyncProviderKind.DEVICE_FOLDER -> {
                val raw = config.treeUri
                if (raw.isNullOrBlank()) {
                    LocalAppBackend(directory = appContext.filesDir)
                } else if (BuildConfig.DEBUG && raw.startsWith("file://")) {
                    // Debug-only direct folder path support for automated tests/screenshots.
                    val dir = File(Uri.parse(raw).path ?: "")
                    LocalAppBackend(
                        directory = dir,
                        displayName = config.folderName ?: dir.name.ifEmpty { "Selected Folder" },
                        providerKind = SyncProviderKind.DEVICE_FOLDER
                    )
                } else {
                    val uri = Uri.parse(raw)
                    SafTreeBackend(
                        context = appContext,
                        treeUri = uri,
                        displayName = config.folderName ?: SafTreeBackend.resolveDisplayName(appContext, uri),
                        providerKind = SyncProviderKind.DEVICE_FOLDER,
                        backupManager = backupManager
                    )
                }
            }
            SyncProviderKind.LOCAL,
            SyncProviderKind.ONEDRIVE,
            SyncProviderKind.GOOGLE_DRIVE -> LocalAppBackend(directory = appContext.filesDir)
        }
    }

    fun buildSafBackend(treeUri: Uri): Pair<FolderBackend, SyncFolderConfig> {
        val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        try {
            appContext.contentResolver.takePersistableUriPermission(treeUri, flags)
        } catch (_: SecurityException) {
            // Some virtual/test providers do not support persistable permissions.
        }
        val displayName = SafTreeBackend.resolveDisplayName(appContext, treeUri)
        val backend = SafTreeBackend(
            context = appContext,
            treeUri = treeUri,
            displayName = displayName,
            providerKind = SyncProviderKind.DEVICE_FOLDER,
            backupManager = backupManager
        )
        val config = SyncFolderConfig(
            providerKind = SyncProviderKind.DEVICE_FOLDER,
            treeUri = treeUri.toString(),
            folderName = displayName
        )
        return backend to config
    }

    fun buildDirectFolderBackend(directory: File): Pair<FolderBackend, SyncFolderConfig> {
        val displayName = directory.name.ifEmpty { "Selected Folder" }
        val backend = LocalAppBackend(
            directory = directory,
            displayName = displayName,
            providerKind = SyncProviderKind.DEVICE_FOLDER
        )
        val config = SyncFolderConfig(
            providerKind = SyncProviderKind.DEVICE_FOLDER,
            treeUri = Uri.fromFile(directory).toString(),
            folderName = displayName
        )
        return backend to config
    }

    companion object {
        @Volatile
        private var instance: AppGraph? = null

        fun get(context: Context): AppGraph =
            instance ?: synchronized(this) {
                instance ?: AppGraph(context.applicationContext).also { instance = it }
            }
    }
}
