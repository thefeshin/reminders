package me.thefeshin.reminders.sync

import java.time.Instant

/**
 * Persisted configuration describing the active sync folder backend.
 */
data class SyncFolderConfig(
    val providerKind: SyncProviderKind = SyncProviderKind.LOCAL,
    val treeUri: String? = null,
    val folderName: String? = null
) {
    val isLocal: Boolean get() = providerKind == SyncProviderKind.LOCAL || treeUri.isNullOrBlank()
}

/**
 * Live sync status displayed in the list footer and Settings › SYNC.
 */
sealed interface SyncStatus {
    data object LocalOnly : SyncStatus

    data class Synced(val lastSyncedAt: Instant) : SyncStatus

    data class Syncing(
        val lastSyncedAt: Instant?,
        val pendingCount: Int = 0
    ) : SyncStatus

    data class PendingOffline(
        val pendingCount: Int,
        val lastSyncedAt: Instant?,
        val message: String? = null
    ) : SyncStatus

    data class Offline(
        val lastSyncedAt: Instant?,
        val message: String? = null
    ) : SyncStatus

    data class Error(
        val message: String,
        val pendingCount: Int = 0,
        val isPermissionRevoked: Boolean = false
    ) : SyncStatus
}

data class IncompleteRemoteCopy(
    val folderName: String,
    val remoteText: String,
    val remoteVersion: String?,
    val remoteCount: Int,
    val localCount: Int,
    val reason: String
)

data class SyncState(
    val providerKind: SyncProviderKind = SyncProviderKind.LOCAL,
    val folderName: String? = null,
    val status: SyncStatus = SyncStatus.LocalOnly,
    val conflictCopies: List<ConflictCopy> = emptyList(),
    val incompleteRemoteCopy: IncompleteRemoteCopy? = null
) {
    val isLocal: Boolean get() = providerKind == SyncProviderKind.LOCAL
}

enum class FolderMergeChoice {
    MERGE,
    USE_FOLDER,
    USE_DEVICE
}

data class PendingFolderMerge(
    val folderName: String,
    val providerKind: SyncProviderKind,
    val folderText: String,
    val folderVersion: String?,
    val deviceText: String,
    val folderCount: Int,
    val deviceCount: Int,
    val mergedText: String,
    val mergedCount: Int,
    val folderCompletedText: String,
    val folderCompletedVersion: String?,
    val deviceCompletedText: String,
    val mergedCompletedText: String
) {
    val message: String
        get() {
            val folderPart = if (folderCount == 1) "1 reminder" else "$folderCount reminders"
            return "The folder has $folderPart and this phone has $deviceCount. How should they be combined?"
        }
}

sealed interface ConnectInspection {
    data class ConnectedDirectly(
        val remindersCount: Int,
        val copiedFromDevice: Boolean
    ) : ConnectInspection

    data class NeedsMergeDecision(
        val pending: PendingFolderMerge
    ) : ConnectInspection
}

data class ConflictMergeResult(
    val mergedFiles: List<String>,
    val addedReminders: Int
)
